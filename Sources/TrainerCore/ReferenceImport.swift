#if os(macOS)
import CSQLite
import CryptoKit
import Foundation

extension ReferenceSource {
    /// Stage a private collection. Failed imports leave the original and any
    /// already-linked copy untouched. The caller owns catalog publication.
    public static func importPGN(_ file: URL, directory: URL,
                                 progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Self {
        try await importPGN(file, directory: directory, pack: nil, progress: progress)
    }

    static func importPGN(_ file: URL, directory: URL, pack: ReferencePack?,
                                 progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Self {
        let fs = FileManager.default
        let input = file.resolvingSymlinksInPath()
        guard input.isFileURL, directory.isFileURL, input.pathExtension.lowercased() == "pgn",
              try input.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw StorageError("Select a local PGN file.")
        }
        try Task.checkCancellation()
        let fileKeys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey]
        let before = try input.resourceValues(forKeys: fileKeys)
        let handle = try FileHandle(forReadingFrom: input)
        defer { try? handle.close() }
        try fs.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stage = directory.appendingPathComponent(".\(UUID().uuidString).stgames")
        defer { try? fs.removeItem(at: stage) }

        var hash = SHA256()
        if let pack { hash.update(data: Data("reference-pack/\(pack.id)\0".utf8)) }
        var number = 0, accepted = 0, maximumID = 0
        try buildCollection(at: stage) { db, insert in
            try PGN.stream {
                let chunk = try handle.readImportChunk()
                if let chunk { hash.update(data: chunk) }
                return chunk
            } visit: { game in
                number += 1
                guard number <= Int(Int32.max) else { throw StorageError("Too many games in one collection.") }
                defer { if number % 256 == 0 { progress(accepted, number - accepted) } }
                guard let game, game.plies > 0, pack?.includes(game) != false else { return }
                try insertGame(game, id: number, using: insert, in: db)
                accepted += 1
                maximumID = number
            }
            try Task.checkCancellation()
            guard accepted > 0 else { throw StorageError("No completed, legal games matched. Skipped \(number).") }
        }
        var current = input
        current.removeAllCachedResourceValues()
        let after = try current.resourceValues(forKeys: fileKeys)
        guard before.fileSize == after.fileSize, before.contentModificationDate == after.contentModificationDate,
              before.fileResourceIdentifier?.isEqual(after.fileResourceIdentifier) == true else {
            throw StorageError("The PGN changed during import. Retry with a complete file.")
        }
        progress(accepted, number - accepted)
        let id = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return try publish(stage, in: directory, id: id, accepted: accepted, maximumID: maximumID,
                           title: pack?.name ?? file.deletingPathExtension().lastPathComponent,
                           excluded: number - accepted, packID: pack?.id)
    }

    static func buildCollection(at stage: URL, add: (Connection, OpaquePointer) throws -> Void) throws {
        try Connection.transaction(path: stage.path) { db in
            try db.run("PRAGMA application_id=1398032199")
            try db.run("PRAGMA user_version=\(collectionVersion)")
            try db.run("""
                CREATE TABLE games(id INTEGER PRIMARY KEY,white TEXT,black TEXT,event TEXT,year INTEGER,
                                   result TEXT,lichess TEXT,fen TEXT,plies INTEGER,moves BLOB,raw BLOB)
                """)
            try db.statement("INSERT INTO games VALUES(?,?,?,?,?,?,?,?,?,?,?)") { insert in
                try add(db, insert)
            }
        }
    }

    static func publish(_ stage: URL, in directory: URL, id: String, accepted: Int, maximumID: Int,
                        title: String?, excluded: Int?, packID: String?, retained: Bool? = nil) throws -> Self {
        let fs = FileManager.default
        let target = directory.appendingPathComponent("\(id).stgames")
        try Task.checkCancellation()
        // A hard link publishes without overwriting another window's import.
        do { try fs.linkItem(at: stage, to: target) }
        catch {
            guard (try? target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({
                $0.isRegularFile == true && $0.isSymbolicLink != true
            }) == true, try fs.contentsEqual(atPath: target.path, andPath: stage.path) || equivalent(target, to: stage) else {
                throw StorageError("Could not publish this collection. Check storage or move the conflicting file aside.")
            }
        }
        try Task.checkCancellation()
        let info = try fs.attributesOfItem(atPath: target.path)
        guard let size = info[.size] as? NSNumber, let modified = info[.modificationDate] as? Date else {
            throw StorageError("The collection was moved during import.")
        }
        return Self(file: target, id: id, count: accepted, maximumID: maximumID, size: size.intValue,
                    modified: modified, title: title,
                    excluded: excluded, packID: packID, retained: retained)
    }

    static func insertGame(_ game: ReferenceReplay, id: Int, using stmt: OpaquePointer, in db: Connection) throws {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        func text(_ column: Int32, _ value: String?) throws {
            if let value {
                guard sqlite3_bind_text(stmt, column, value, -1, transient) == SQLITE_OK else { throw db.failure }
            }
        }
        func blob(_ column: Int32, _ data: Data) throws {
            guard data.withUnsafeBytes({ sqlite3_bind_blob(stmt, column, $0.baseAddress, Int32($0.count), transient) }) == SQLITE_OK
            else { throw db.failure }
        }
        let tags = game.tags
        sqlite3_bind_int64(stmt, 1, Int64(id))
        try text(2, tags["White"] ?? "?")
        try text(3, tags["Black"] ?? "?")
        try text(4, tags["Event"] ?? "?")
        if let date = tags["UTCDate"] ?? tags["Date"], let year = Int32(date.prefix(4)), (1...9999).contains(year) {
            sqlite3_bind_int(stmt, 5, year)
        }
        try text(6, tags["Result"])
        if game.id.hasPrefix("lichess-") {
            let code = String(game.id.dropFirst(8))
            if ReferenceOrigin.lichessKey(code) != nil { try text(7, code) }
        }
        try text(8, tags["FEN"])
        sqlite3_bind_int(stmt, 9, Int32(game.plies))
        try blob(10, game.packed)
        try blob(11, convertPGN(game.raw, decompress: false))
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw db.failure }
    }
}
#endif
