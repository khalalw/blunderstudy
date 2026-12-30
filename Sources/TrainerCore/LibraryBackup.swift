#if os(macOS)
import CSQLite
import Foundation

/// The preview owns the exact verified records to install, even if the external
/// drive is removed or another file replaces the selection before confirmation.
public struct LibraryBackupPreview: Sendable {
    fileprivate let document: LibraryBackup
    fileprivate let destination: URL
    fileprivate let revision: Int
    fileprivate let previousPuzzles: PuzzleArchive
    fileprivate let catalog: Data?

    public var created: Date { document.created }
    public var games: Int { document.games.count }
    public var studies: Int { document.practice.studies.count }
    public var attempts: Int { document.practice.attempts.count }
    public var reviews: Int { document.practice.schedule.count }
    public var puzzleVisits: Int { document.puzzles.count }
    public var includesReferenceCollections: Bool { document.includesReferenceCollections }
    public var collections: Int { document.collections.count }
}

/// Logical records only. SQLite row numbers, recovery journals, settings,
/// credentials and the device's permission to contact providers stay behind.
struct LibraryBackup: Codable, Sendable {
    let version: Int
    let schemaVersion: Int
    let created: Date
    let games: [StoredGame]
    let analyses: [GameAnalysis]
    let practice: Practice
    let accounts: Data
    let puzzles: PuzzleArchive
    let includesReferenceCollections: Bool
    private(set) var collections: [CollectionBackup] = []

    private static let invalid = StorageError("The backup failed validation. Your current library is unchanged.")
    private static let changed = StorageError("Your library changed. Open the backup again to review it.")
    private static let unavailable = StorageError("Couldn’t access both library databases. Close other copies of Blunderstudy and check disk space and permissions.")

    private static func references(_ file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent("References", isDirectory: true)
    }

    private static func withStores<T>(_ file: URL, writing: Bool = false,
                                      _ body: (Connection) throws -> T) throws -> T {
        let directory = references(file)
        let puzzle = directory.appendingPathComponent("puzzles-v1.sqlite")
        let fs = FileManager.default
        if writing {
            try fs.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let exists = fs.fileExists(atPath: puzzle.path)
        if writing || exists {
            guard try fs.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw unavailable }
        }
        if exists {
            guard try fs.attributesOfItem(atPath: puzzle.path)[.type] as? FileAttributeType == .typeRegular
            else { throw unavailable }
        } else if writing {
            try Data().write(to: puzzle, options: .withoutOverwriting)
            try fs.setAttributes([.posixPermissions: 0o600], ofItemAtPath: puzzle.path)
        }
        return try Connection.open(path: file.path, flags: writing ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) { db in
            try db.run("PRAGMA trusted_schema=OFF")
            try db.run("ATTACH DATABASE ? AS puzzleStore", key: exists || writing ? puzzle.path : ":memory:")
            if writing {
                // A multi-file commit requires on-disk rollback journals for both databases.
                for name in ["main", "puzzleStore"] {
                    try db.statement("PRAGMA \(name).journal_mode") { stmt in
                        guard sqlite3_step(stmt) == SQLITE_ROW, let mode = sqlite3_column_text(stmt, 0),
                              ["delete", "persist", "truncate"].contains(String(cString: mode)) else { throw unavailable }
                    }
                    try db.run("PRAGMA \(name).synchronous=FULL")
                }
            }
            return try db.transaction(readOnly: !writing) { db in
                try Task.checkCancellation()
                guard try db.number("SELECT count(*) FROM pragma_integrity_check(NULL, 'puzzleStore') WHERE integrity_check != 'ok'") == 0
                else { throw unavailable }
                return try body(db)
            }
        }
    }

    @discardableResult
    static func export(_ file: URL, to destination: URL, password: String,
                       includeReferenceCollections: Bool = true) throws -> URL {
        let home = file.deletingLastPathComponent().resolvingSymlinksInPath().path
        let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath().path
        guard destination.pathExtension.lowercased() == "blunderstudy",
              parent != home, !parent.hasPrefix(home + "/") else {
            throw StorageError("Choose a new .blunderstudy file outside your live library folder.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let snapshot = try withStores(file) { db in
            let state = try HistoryCleanup.audit(db)
            let puzzles = try PuzzleArchive.read(db)
            try puzzles.validate(for: state.practice)
            var snapshot = LibraryBackup(version: 1, schemaVersion: LocalStore.schemaVersion,
                                         created: .now, games: state.games.map(\.record),
                                         analyses: Array(state.analyses.values), practice: state.practice,
                                         accounts: try state.accounts.forBackup().encoded(), puzzles: puzzles,
                                         includesReferenceCollections: includeReferenceCollections)
            if includeReferenceCollections {
                snapshot.collections = try CollectionBackup.capture(in: references(file), using: encoder) {
                    PortableFile.maximumBytes - (try encoder.encode(snapshot).count)
                }
            }
            return snapshot
        }
        try Task.checkCancellation()
        let bytes = try encoder.encode(snapshot)
        return try PortableFile.write(bytes, to: destination, password: password)
    }

    static func preview(_ url: URL, password: String, destination: URL, revision: Int) throws -> LibraryBackupPreview {
        let document: Self
        do {
            let bytes = try PortableFile.read(from: url, password: password)
            document = try JSONDecoder().decode(Self.self, from: bytes)
        } catch let error as StorageError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch { throw invalid }
        guard document.practice.historyLengths == nil,
              document.includesReferenceCollections || document.collections.isEmpty,
              Set(document.collections.map(\.id)).count == document.collections.count,
              Set(document.analyses.map(\.gameID)).count == document.analyses.count else { throw invalid }
        var data = LocalStore.Snapshot(games: document.games, analyses: document.analyses, practice: document.practice,
                                       sync: document.accounts, revision: 0)
        let (_, practice, _, _) = try Library.validated(&data)
        guard data.protected.isEmpty, data.failureCount == 0, practice == document.practice else { throw invalid }
        try document.puzzles.validate(for: practice)
        for collection in document.collections { try collection.replay { _, _ in } }
        let previous = try withStores(destination) { try PuzzleArchive.read($0) }
        let catalog = try CollectionBackup.catalogBytes(in: references(destination))
        try Task.checkCancellation()
        return LibraryBackupPreview(document: document, destination: destination, revision: revision,
                                    previousPuzzles: previous, catalog: catalog)
    }

    /// Both databases share the writer lock until their rollback copies have
    /// been read back and the incoming records pass the same strict audit.
    private static func rollback(_ db: Connection, at file: URL, report: HistoryCleanup.Report,
                                 preview: LibraryBackupPreview) throws {
        let folder = file.deletingLastPathComponent().appendingPathComponent("Before-restore-\(UUID().uuidString)")
        let copy = folder.appendingPathComponent("Library.sqlite")
        let directory = references(copy)
        let puzzle = directory.appendingPathComponent("puzzles-v1.sqlite")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        for output in [copy, puzzle] {
            try Data().write(to: output, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
        }
        try db.backup(to: copy)
        try db.backup(to: puzzle, database: "puzzleStore")
        try preview.catalog?.write(to: directory.appendingPathComponent(CollectionBackup.catalog), options: .withoutOverwriting)
        try withStores(copy) { saved in
            guard try HistoryCleanup.audit(saved).report == report,
                  try PuzzleArchive.read(saved) == preview.previousPuzzles else { throw unavailable }
        }
    }

    static func restore(_ preview: LibraryBackupPreview, to file: URL, revision: Int) throws -> HistoryCleanup.CheckedLibrary {
        guard preview.destination == file, preview.revision == revision else { throw changed }
        let document = preview.document
        let directory = references(file)
        let catalog = directory.appendingPathComponent(CollectionBackup.catalog)
        var sources = try ReferenceSource.catalog(preview.catalog)
        var files = [CollectionBackup.Installation]()
        defer { for file in files { try? FileManager.default.removeItem(at: file.stage) } }
        var published: Data?
        do {
            return try withStores(file, writing: true) { db in
                // Release the destination's replay and analysis before reading
                // the rollback copy. Only its audit report and throttles survive.
                let report: HistoryCleanup.Report
                let prior: SyncAccounts
                do {
                    let before = try HistoryCleanup.audit(db)
                    guard before.report.revision == revision, try PuzzleArchive.read(db) == preview.previousPuzzles,
                          try CollectionBackup.catalogBytes(in: directory) == preview.catalog else { throw changed }
                    try preview.previousPuzzles.validate(for: before.practice)
                    report = before.report
                    prior = before.accounts
                }
                try rollback(db, at: file, report: report, preview: preview)
                var accounts = try SyncAccounts.read(document.accounts).forBackup()
                // Rate limits survive account removal and must also survive a restore.
                accounts.chessRetry = [accounts.chessRetryAfter, prior.chessRetryAfter].compactMap { $0 }.max()
                accounts.lichessRetry = [accounts.lichessRetryAfter, prior.lichessRetryAfter].compactMap { $0 }.max()
                for table in ["game_analysis", "games", "practice", "sync_state"] + PracticeHistory.Table.allCases.map(\.rawValue) {
                    try db.run("DELETE FROM \(table)")
                }
                // Snapshot reads games newest first. Insert oldest first to retain that order.
                for game in document.games.reversed() {
                    try Task.checkCancellation()
                    try db.run("INSERT INTO games VALUES (?,?)", key: game.id, data: JSONEncoder().encode(game))
                }
                for var job in document.analyses {
                    try Task.checkCancellation()
                    job.retireSearches()
                    try db.run("INSERT INTO game_analysis VALUES (?,?)", key: job.gameID, data: JSONEncoder().encode(job))
                }
                try db.run("INSERT INTO sync_state VALUES (1,?)", data: accounts.encoded())
                try PracticeHistory.replace(document.practice, in: db)
                try document.puzzles.replace(in: db)
                try db.run("UPDATE changes SET revision=revision+1")
                let reopened = try HistoryCleanup.audit(db)
                guard reopened.games.map(\.record) == document.games, reopened.practice == document.practice,
                      reopened.analyses.count == document.analyses.count, try PuzzleArchive.read(db) == document.puzzles
                else { throw invalid }
                try Task.checkCancellation()
                for collection in document.collections {
                    let installed = try collection.install(in: directory, tracking: &files)
                    if let index = sources.firstIndex(where: { $0.id == installed.id }) {
                        if !sources[index].isArchive && installed.isArchive { continue }
                        sources[index] = installed
                    } else { sources.append(installed) }
                }
                try Task.checkCancellation()
                if !document.collections.isEmpty {
                    guard try CollectionBackup.catalogBytes(in: directory) == preview.catalog else { throw changed }
                    let data = try JSONEncoder().encode(sources)
                    try data.write(to: catalog, options: .atomic)
                    published = data
                }
                return reopened
            }
        } catch {
            if let published, (try? Data(contentsOf: catalog)) == published {
                if let original = preview.catalog { try original.write(to: catalog, options: .atomic) }
                else { try FileManager.default.removeItem(at: catalog) }
            }
            if (try? CollectionBackup.catalogBytes(in: directory)) == preview.catalog {
                for file in files { file.undo() }
            }
            throw error
        }
    }
}

extension LibraryBackup {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try fields.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion <= LocalStore.schemaVersion else {
            throw StorageError("Update Blunderstudy to restore this backup.")
        }
        // Add explicit upgrades here before decoding legacy records,
        // even if the current Codable types would accept them.
        guard schemaVersion == LocalStore.schemaVersion else {
            throw StorageError("This older backup needs a library upgrade that isn’t supported.")
        }
        version = try fields.decode(Int.self, forKey: .version)
        guard version == 1 else { throw Self.invalid }
        created = try fields.decode(Date.self, forKey: .created)
        games = try fields.decode([StoredGame].self, forKey: .games)
        analyses = try fields.decode([GameAnalysis].self, forKey: .analyses)
        practice = try fields.decode(Practice.self, forKey: .practice)
        accounts = try fields.decode(Data.self, forKey: .accounts)
        puzzles = try fields.decode(PuzzleArchive.self, forKey: .puzzles)
        includesReferenceCollections = try fields.decode(Bool.self, forKey: .includesReferenceCollections)
        collections = try fields.decode([CollectionBackup].self, forKey: .collections)
    }
}

private extension SyncAccounts {
    /// Usernames, cursors and deletion keys preserve attribution on a new Mac.
    /// Neither a previous opt-in nor a hand-crafted archive can start networking.
    func forBackup() -> Self {
        var copy = self
        for i in copy.chess.indices { copy.chess[i].setPaused(true, disconnect: true) }
        for i in copy.lichess.indices {
            copy.lichess[i].connected = false
            copy.lichess[i].paused = true
            copy.lichess[i].generation = UUID()
        }
        return copy
    }
}
#endif
