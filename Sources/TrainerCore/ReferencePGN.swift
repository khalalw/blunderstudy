#if os(macOS)
import CBlunderstudy
import CSQLite
import Foundation

extension ReferenceSource {
    static let collectionVersion = 2

    static func version(in db: Connection) throws -> Int {
        let version = try db.number("PRAGMA user_version")
        guard try db.number("PRAGMA application_id") == 1398032199,
              version == 1 || version == collectionVersion else {
            throw StorageError("Unsupported reference collection.")
        }
        return version
    }

    static func convertPGN(_ data: Data, decompress: Bool) throws -> Data {
        try data.withUnsafeBytes { bytes in
            let input = bytes.bindMemory(to: UInt8.self).baseAddress
            let mode: UInt8 = decompress ? 1 : 0
            let capacity = st_pgn_zstd(input, bytes.count, nil, 0, mode)
            guard capacity > 0 else { throw invalidPGN }
            var result = Data(count: capacity)
            let count = result.withUnsafeMutableBytes {
                st_pgn_zstd(input, bytes.count, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, mode)
            }
            guard count > 0 else { throw invalidPGN }
            result.count = count
            return result
        }
    }

    private static let invalidPGN = StorageError("Cannot read or compress this reference PGN record.")

    public func originalPGN(id: Int) throws -> Data {
        try read { db, version in
            sqlite3_limit(db.handle, SQLITE_LIMIT_LENGTH, 18 << 20)
            return try db.statement("SELECT raw FROM games WHERE id=\(id)") { stmt in
                guard sqlite3_step(stmt) == SQLITE_ROW else { throw Self.invalidPGN }
                return try Self.original(stmt, version: version)
            }
        }
    }

    private static func original(_ stmt: OpaquePointer, version: Int) throws -> Data {
        // A final 1 MiB chunk can complete a 16 MiB carry. Allow frame overhead.
        let length = Int(sqlite3_column_bytes(stmt, 0))
        guard (1...(18 << 20)).contains(length), let bytes = sqlite3_column_blob(stmt, 0) else { throw invalidPGN }
        let data = Data(bytes: bytes, count: length)
        return version == 1 ? data : try convertPGN(data, decompress: true)
    }

    // The digest names the source, not a particular SQLite layout or codec.
    // Compare every field before reusing a file whose physical bytes differ.
    static func equivalent(_ target: URL, to stage: URL) throws -> Bool {
        try Connection.open(path: target.path, flags: SQLITE_OPEN_READONLY) { db in
            try db.run("PRAGMA trusted_schema=OFF")
            sqlite3_limit(db.handle, SQLITE_LIMIT_LENGTH, 40 << 20)
            let version = try version(in: db)
            let sql = "SELECT raw,id,white,black,event,year,result,lichess,fen,plies,moves FROM games ORDER BY id"
            return try Connection.open(path: stage.path, flags: SQLITE_OPEN_READONLY) { fresh in
                try db.statement(sql) { a in
                    try fresh.statement(sql) { b in
                        while true {
                            try Task.checkCancellation()
                            let left = sqlite3_step(a), right = sqlite3_step(b)
                            if left == SQLITE_DONE && right == SQLITE_DONE { return true }
                            guard left == SQLITE_ROW, right == SQLITE_ROW else { return false }
                            for i: Int32 in 1...10 {
                                guard sqlite3_column_type(a, i) == sqlite3_column_type(b, i) else { return false }
                                let length = sqlite3_column_bytes(a, i)
                                guard length == sqlite3_column_bytes(b, i) else { return false }
                                if length > 0 {
                                    guard let x = sqlite3_column_blob(a, i), let y = sqlite3_column_blob(b, i),
                                          memcmp(x, y, Int(length)) == 0 else { return false }
                                }
                            }
                            guard try original(a, version: version) == original(b, version: collectionVersion) else { return false }
                        }
                    }
                }
            }
        }
    }
}
#endif
