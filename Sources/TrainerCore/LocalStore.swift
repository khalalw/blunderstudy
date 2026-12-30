import CSQLite
import Foundation

/// Preserve the exact PGN independently of replay caches and practice state.
public struct StoredGame: Codable, Sendable, Equatable {
    public let id: String
    public let raw: Data
    public let imported: Date
    public var side: BoardPerspective
    var archive: ChessArchiveRecord?
    var sync: SyncLink?

    public init(id: String, raw: Data, imported: Date, side: BoardPerspective) {
        self.id = id
        self.raw = raw
        self.imported = imported
        self.side = side
    }
}

public struct StorageError: LocalizedError {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Keep connections scoped to a transaction. A failed decode must never replace stored data.
public struct LocalStore: Sendable {
    private let path: String
    var file: URL { URL(fileURLWithPath: path) }
    static let schemaVersion = 30

    public init(file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        path = file.path
        try transaction { db in
            let version = try db.number("PRAGMA user_version")
            guard version <= Self.schemaVersion else {
                throw StorageError("This library requires a newer version of Blunderstudy.")
            }
            guard try Self.recognizes(db, version: version) else {
                throw StorageError("This file is not a recognized Blunderstudy library. The original was left unchanged.")
            }
            var legacyPractice: Practice?
            var previous = Practice()
            if version > 0 && version < Self.schemaVersion {
                if let bytes = try db.practiceData() {
                    legacyPractice = try? JSONDecoder().decode(Practice.self, from: bytes)
                    // Leave unreadable journal stores on their original schema.
                    // Recovery can still replay games, and writes require the current schema.
                    // Earlier stores support opaque practice bytes for export.
                    if version >= 15 && legacyPractice == nil { return }
                }
                // Validate existing split rows before creating tables or a backup. A damaged
                // original can still supply verified games in a temporary session.
                if version >= 27 {
                    if version < 29 {
                        // An unexpected second schedule must never be merged with the inline one.
                        guard try db.number("SELECT count(*) FROM sqlite_schema WHERE name = 'reminders' COLLATE NOCASE") == 0
                        else { return }
                    }
                    if let head = legacyPractice {
                        previous = head
                        if version < 29 { previous.reminders = nil }
                        if version == 27 {
                            previous.mixedViews = nil
                            previous.measurements = nil
                        }
                        guard head.historyLengths?.count == 4, head.notebook == nil,
                              (try? PracticeParts.restore(db, into: &previous, recover: true, version: version)) != nil
                        else { return }
                    } else if (try? Self.hasHistory(db, version: version)) != false { return }
                }
                // Keep a consistent rollback copy for older builds.
                try db.backup(to: file.deletingLastPathComponent()
                    .appendingPathComponent("Before-v\(max(3, version + 1))-\(UUID().uuidString).sqlite"))
            }
            if version == 0 {
                try db.run("CREATE TABLE games (id TEXT PRIMARY KEY NOT NULL, record BLOB NOT NULL)")
                try db.run("CREATE TABLE practice (id INTEGER PRIMARY KEY CHECK (id = 1), record BLOB NOT NULL)")
            }
            if version < 2 {
                try db.run("CREATE TABLE changes (revision INTEGER NOT NULL)")
                try db.run("INSERT INTO changes VALUES (0)")
            }
            if version < 3 {
                try db.run("""
                    CREATE TABLE game_analysis (
                        id TEXT PRIMARY KEY NOT NULL REFERENCES games(id) ON DELETE CASCADE,
                        record BLOB NOT NULL
                    )
                    """)
            }
            if version < 4 {
                try db.run("CREATE TABLE sync_state (id INTEGER PRIMARY KEY CHECK (id = 1), record BLOB NOT NULL)")
            }
            if version < 29 {
                try PracticeHistory.migrate(db, from: version, practice: legacyPractice, previous: previous)
            }
            // v15 could isolate v12 material evidence. v16 would drop study
            // metadata on the next write. v17 would drop a mixed daily session.
            // v18 could isolate valid primary detector-v15 results as damaged.
            // v19 would discard the new skill baselines on its next practice save.
            // v20 could isolate a first-turn Sparring flag as a damaged, empty PGN.
            // v21 would reject standalone notebook entries and drop input observations.
            // v22 would lose chapter annotations, training cards and daily study turns.
            // v23 could reject five-ply lines and drop peek information.
            // v24 would drop first decisions beyond preparation on its next
            // practice save. The optional field needs no journal rewrite.
            // v29 could isolate a paused or queued game as damaged when
            // only opponent replies remain. No tables need rewriting.
            if version < Self.schemaVersion {
                // Older apps check the schema only on open. Invalidate their
                // outstanding revisions even if no game needs reanalysis.
                if version >= 2 { try db.run("UPDATE changes SET revision = revision + 1") }
                try db.run("PRAGMA user_version = \(Self.schemaVersion)")
            }
        }
    }

    // SQLite's user_version is application-defined. Validate the original pair
    // of tables under the write lock before any backup, migration or insert.
    private static func recognizes(_ db: Connection, version: Int) throws -> Bool {
        guard version >= 0, try db.number("PRAGMA application_id") == 0 else { return false }
        if version == 0 { return try db.number("SELECT count(*) FROM sqlite_master") == 0 }
        return try db.number("""
            SELECT count(*) FROM sqlite_master AS t
            WHERE t.type = 'table' AND t.name IN ('games', 'practice')
              AND (SELECT count(*) FROM pragma_table_info(t.name)) = 2
              AND EXISTS (SELECT 1 FROM pragma_table_info(t.name) WHERE name = 'id' AND pk = 1
                          AND type = CASE t.name WHEN 'games' THEN 'TEXT' ELSE 'INTEGER' END)
              AND EXISTS (SELECT 1 FROM pragma_table_info(t.name) WHERE name = 'record' AND type = 'BLOB')
            """) == 2
    }

    public func read() throws -> (games: [StoredGame], practice: Data?, revision: Int, analyses: [GameAnalysis], sync: Data?) {
        let data = try snapshot()
        guard data.damagedGames.isEmpty && data.damagedAnalyses.isEmpty else {
            throw StorageError("A saved record could not be decoded.")
        }
        return (data.games, data.rawPractice, data.revision, data.analyses, data.sync)
    }

    struct Snapshot {
        var games = [StoredGame]()
        var analyses = [GameAnalysis]()
        var practice: Practice?
        var rawPractice: Data?
        var protected = [String]()
        var sync: Data?
        var revision: Int
        var damagedGames = Set<String>()
        var damagedAnalyses = Set<String>()
        var skipped = [String: Int]()

        // A widespread replay or decoding regression must not prune the live
        // library. Count failures across categories, before any cascading deletes.
        var failureCount: Int {
            damagedGames.count + damagedAnalyses.count + skipped.values.reduce(0, +)
        }

        var permitsIsolation: Bool {
            protected.isEmpty && failureCount <= 5 &&
                (damagedGames.isEmpty || games.contains { !damagedGames.contains($0.id) })
        }
    }

    func snapshot(recover: Bool = false) throws -> Snapshot {
        try transaction { try Self.snapshot($0, recover: recover) }
    }

    private static func hasHistory(_ db: Connection, version: Int = schemaVersion) throws -> Bool {
        try db.number("""
            SELECT EXISTS(SELECT 1 FROM attempts UNION ALL SELECT 1 FROM observations
                UNION ALL SELECT 1 FROM thinking_history UNION ALL SELECT 1 FROM studies)
            """) != 0 || PracticeParts.present(db, version: version)
    }

    static func snapshot(_ db: Connection, recover: Bool) throws -> Snapshot {
        var result = Snapshot(revision: try db.number("SELECT revision FROM changes"))
        let decoder = JSONDecoder()
        try db.records("SELECT id, record FROM games ORDER BY rowid DESC") { id, data in
            guard let game = try? decoder.decode(StoredGame.self, from: data), game.id == id else {
                result.damagedGames.insert(id)
                return
            }
            result.games.append(game)
        }

        // Only the caller steps SQLite. Limit the number of blobs retained
        // while workers decode independent slices in query order.
        let workers = Library.validationWorkers
        let chunkSize = 8
        var rows = [(id: String, data: Data)]()
        var analyses = [GameAnalysis]()
        var damaged = Set<String>()
        func decodeBatch() throws {
            guard !rows.isEmpty else { return }
            let chunks = stride(from: 0, to: rows.count, by: chunkSize).map {
                rows[$0..<min($0 + chunkSize, rows.count)]
            }
            let decoded = try Library.validationMap(chunks, workers: workers) { chunk in
                let decoder = JSONDecoder()
                return chunk.map { try? decoder.decode(GameAnalysis.self, from: $0.data) }
            }
            for (row, job) in zip(rows, decoded.joined()) {
                if let job, job.gameID == row.id { analyses.append(job) }
                else { damaged.insert(row.id) }
            }
            rows.removeAll(keepingCapacity: true)
        }
        try db.records("SELECT id, record FROM game_analysis") { id, data in
            rows.append((id, data))
            if rows.count == workers * chunkSize { try decodeBatch() }
        }
        try decodeBatch()
        result.analyses = analyses
        result.damagedAnalyses = damaged

        do {
            // A skipped migration can still look like a valid empty schedule.
            // Protect recovery sessions while allowing read-only inspection of backups.
            if recover, try db.number("PRAGMA user_version") != schemaVersion { throw PracticeParts.failure }
            if let data = try db.practiceData() {
                if let head = try? decoder.decode(Practice.self, from: data) {
                    if !recover { result.rawPractice = data }
                    result.practice = try PracticeHistory.restore(head, db: db, recover: recover,
                        skipped: &result.skipped, export: &result.rawPractice)
                } else {
                    guard !recover, try db.number("SELECT EXISTS(SELECT 1 FROM studies)") == 0,
                          try !PracticeParts.present(db) else {
                        throw StorageError("The practice record is unreadable. It has not been reset.")
                    }
                    result.rawPractice = data
                }
            } else if try hasHistory(db) {
                throw StorageError("The practice record is missing. History has not been reset.")
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch where recover {
            result.protected.append("practice history")
        }
        do {
            try db.query("SELECT record FROM sync_state WHERE id = 1") { result.sync = $0 }
        } catch where recover {
            result.protected.append("sync settings")
        }
        return result
    }

    /// Preserve the entire original library before detaching failed records.
    /// The writer lock and revision check also cover the rollback snapshot.
    func isolate(_ data: Snapshot, keeping practice: Practice) throws -> URL {
        guard data.permitsIsolation else {
            throw StorageError("Automatic recovery stopped. No records were isolated.")
        }
        let backup = URL(fileURLWithPath: path).deletingLastPathComponent()
            .appendingPathComponent("Before-recovery-\(UUID().uuidString).sqlite")
        try write([], revision: data.revision) { db in
            try Task.checkCancellation()
            try db.backup(to: backup)
            for id in data.damagedAnalyses { try db.run("DELETE FROM game_analysis WHERE id = ?", key: id) }
            for id in data.damagedGames { try db.run("DELETE FROM games WHERE id = ?", key: id) }
            if data.practice != nil && (!data.skipped.isEmpty || !data.damagedGames.isEmpty) {
                try PracticeHistory.replace(practice, in: db)
            }
            try Task.checkCancellation()
        }
        return backup
    }

    /// Reject duplicate imports at the database boundary. Deletion and dependent history
    /// are written together, so an interrupted operation cannot leave a stale session.
    public func save(adding games: [StoredGame] = [], removing ids: [String] = [], practice: Data, revision: Int,
                     analyses: [GameAnalysis] = [], updating: [StoredGame] = [], sync: Data? = nil) throws {
        try save(adding: games, removing: ids, revision: revision, analyses: analyses, updating: updating, sync: sync) { db in
            if let value = try? JSONDecoder().decode(Practice.self, from: practice), value.historyLengths == nil {
                try PracticeHistory.replace(value, in: db)
            } else {
                guard try db.number("SELECT EXISTS(SELECT 1 FROM studies)") == 0,
                      try !PracticeParts.present(db) else {
                    throw StorageError("An unreadable practice record cannot replace saved practice data.")
                }
                try db.run("INSERT OR REPLACE INTO practice (id, record) VALUES (1, ?)", data: practice)
            }
        }
    }

    func save(adding games: [StoredGame], removing ids: [String], revision: Int,
              analyses: [GameAnalysis], updating: [StoredGame], sync: Data?,
              history: (Connection) throws -> Void) throws {
        try write(analyses, revision: revision) { db in
            if let sync {
                try db.run("INSERT OR REPLACE INTO sync_state (id, record) VALUES (1, ?)", data: sync)
            }
            for game in updating {
                try db.run("UPDATE games SET record = ?2 WHERE id = ?1", key: game.id, data: JSONEncoder().encode(game))
            }
            for id in ids { try db.run("DELETE FROM games WHERE id = ?", key: id) }
            for game in games {
                try db.run("INSERT INTO games (id, record) VALUES (?, ?)", key: game.id,
                           data: JSONEncoder().encode(game))
            }
            try history(db)
        }
    }

    func checkpoint(_ analyses: [GameAnalysis], revision: Int) throws {
        try write(analyses, revision: revision) { _ in }
    }

    private func write(_ analyses: [GameAnalysis], revision: Int, change: (Connection) throws -> Void) throws {
        try transaction { db in
            guard try db.number("PRAGMA user_version") == Self.schemaVersion,
                  try db.number("SELECT revision FROM changes") == revision else {
                throw StorageError("Another window changed this library. Quit and reopen the app before continuing.")
            }
            try db.run("UPDATE changes SET revision = revision + 1")
            try change(db)
            for analysis in analyses {
                try db.run("INSERT OR REPLACE INTO game_analysis (id, record) VALUES (?, ?)",
                           key: analysis.gameID, data: JSONEncoder().encode(analysis))
            }
        }
    }

    private func transaction<T>(_ body: (Connection) throws -> T) throws -> T {
        try Connection.transaction(path: path, body)
    }
}

struct Connection {
    let handle: OpaquePointer

    static func transaction<T>(path: String, _ body: (Connection) throws -> T) throws -> T {
        try open(path: path, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) { db in
            try db.transaction(body)
        }
    }

    static func open<T>(path: String, flags: Int32, _ body: (Connection) throws -> T) throws -> T {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK,
              let db = handle else {
            sqlite3_close(handle)
            throw StorageError("Cannot open the local library. Check your disk and permissions.")
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)
        let connection = Connection(handle: db)
        try connection.run("PRAGMA foreign_keys = ON")
        return try body(connection)
    }

    func transaction<T>(readOnly: Bool = false, _ body: (Connection) throws -> T) throws -> T {
        try run(readOnly ? "BEGIN" : "BEGIN IMMEDIATE")
        do {
            let value = try body(self)
            try run("COMMIT")
            return value
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    var failure: StorageError { StorageError(String(cString: sqlite3_errmsg(handle))) }

    // The migration holds a reserved writer lock. Read through a second connection so
    // sqlite3_backup can take a read snapshot without running inside a write transaction.
    func backup(to url: URL, database: String = "main") throws {
        var source: OpaquePointer?
        var copy: OpaquePointer?
        defer { sqlite3_close(source); sqlite3_close(copy) }
        guard let path = sqlite3_db_filename(handle, database),
              sqlite3_open_v2(path, &source, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_open_v2(url.path, &copy, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let backup = sqlite3_backup_init(copy, "main", source, "main") else {
            throw StorageError("Could not create the library backup.")
        }
        let status = sqlite3_backup_step(backup, -1)
        guard sqlite3_backup_finish(backup) == SQLITE_OK, status == SQLITE_DONE else {
            throw StorageError("Could not complete the library backup. Check available disk space.")
        }
    }

    func statement<T>(_ sql: String, use: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw failure }
        defer { sqlite3_finalize(statement) }
        return try use(statement)
    }

    func number(_ sql: String) throws -> Int {
        try statement(sql) { stmt in
            guard sqlite3_step(stmt) == SQLITE_ROW else { throw failure }
            return Int(sqlite3_column_int64(stmt, 0))
        }
    }

    func records(_ sql: String, row: (String, Data) throws -> Void) throws {
        try statement(sql) { stmt in
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_DONE { return }
                guard status == SQLITE_ROW, let key = sqlite3_column_text(stmt, 0) else { throw failure }
                let id = String(cString: key)
                guard id.utf8.count == sqlite3_column_bytes(stmt, 0) else {
                    throw StorageError("A database key cannot be read safely.")
                }
                let count = Int(sqlite3_column_bytes(stmt, 1))
                let bytes = sqlite3_column_blob(stmt, 1)
                if count == 0 && sqlite3_errcode(handle) == SQLITE_NOMEM { throw failure }
                try row(id, bytes.map { Data(bytes: $0, count: count) } ?? Data())
            }
        }
    }

    func query(_ sql: String, row: (Data) throws -> Void) throws {
        try statement(sql) { stmt in
            while true {
                switch sqlite3_step(stmt) {
                case SQLITE_ROW:
                    let count = Int(sqlite3_column_bytes(stmt, 0))
                    guard let blob = sqlite3_column_blob(stmt, 0), count > 0 else {
                        throw StorageError("Unreadable library record. The library was left intact.")
                    }
                    try row(Data(bytes: blob, count: count))
                case SQLITE_DONE: return
                default: throw failure
                }
            }
        }
    }

    func run(_ sql: String, key: String? = nil, data: Data? = nil) throws {
        try statement(sql) { stmt in
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            if let key {
                guard sqlite3_bind_text(stmt, 1, key, -1, transient) == SQLITE_OK else { throw failure }
            }
            if let data {
                let result = data.withUnsafeBytes { bytes in
                    sqlite3_bind_blob64(stmt, key == nil ? 1 : 2, bytes.baseAddress, UInt64(bytes.count), transient)
                }
                guard result == SQLITE_OK else { throw failure }
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure }
        }
    }
}
