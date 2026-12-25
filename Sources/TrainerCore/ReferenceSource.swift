#if os(macOS)
import CSQLite
import Foundation

/// A local collection created by Blunderstudy. Never trust the identity
/// claimed by a user-selected SQLite file.
public struct ReferenceSource: Codable, Identifiable, Hashable, Sendable {
    public let file: URL
    public let id: String
    public let count: Int
    public let maximumID: Int
    let size: Int
    let modified: Date
    var title: String?
    var excluded: Int?
    var packID: String?
    // Replay-only archives keep their original IDs for saved exercises and reviews.
    var retained: Bool?
    public var skipped: Int { excluded ?? 0 }
    public var name: String { title ?? file.deletingPathExtension().lastPathComponent }
    public var pack: ReferencePack? { ReferencePack.all.first { $0.id == packID } }
    public var isArchive: Bool { retained == true }

    public func checkFile() throws {
        guard file.isFileURL, file.pathExtension == "stgames",
              let info = try? FileManager.default.attributesOfItem(atPath: file.path),
              info[.type] as? FileAttributeType == .typeRegular,
              (info[.size] as? NSNumber)?.intValue == size, info[.modificationDate] as? Date == modified else {
            if isArchive {
                throw StorageError("This saved game archive moved or changed. Restore it from your reference backup.")
            }
            throw StorageError("This collection moved or changed. Add the original PGN or download it again.")
        }
    }

    private func read<T>(_ body: (Connection) throws -> T) throws -> T {
        try Task.checkCancellation()
        try checkFile()
        return try Connection.open(path: file.path, flags: SQLITE_OPEN_READONLY) { db in
            sqlite3_progress_handler(db.handle, 10_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
            try db.run("PRAGMA trusted_schema=OFF")
            guard try db.number("PRAGMA application_id") == 1398032199,
                  try db.number("PRAGMA user_version") == 1 else {
                throw StorageError("Unsupported reference collection.")
            }
            let result = try body(db)
            try Task.checkCancellation()
            try checkFile()
            return result
        }
    }

    private func rows(_ condition: String, limit: Int, filter: ReferenceFilter? = nil,
                      includeMoves: Bool = true) throws -> [ReferenceRecord] {
        try read { db in
            let detail = includeMoves ? "fen,plies,moves" : "NULL,0,NULL"
            let sql = """
                SELECT id,white,black,event,year,result,lichess,\(detail)
                FROM games g WHERE \(condition) ORDER BY id LIMIT \(limit)
                """
            if let filter { try filter.register(in: db) }
            return try db.statement(sql) { stmt in
                if let filter { try filter.bind(to: stmt, in: db) }
                var rows = [ReferenceRecord]()
                func text(_ index: Int32) -> String? {
                    sqlite3_column_text(stmt, index).map { String(cString: $0) }
                }
                while true {
                    try Task.checkCancellation()
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { return rows }
                    guard status == SQLITE_ROW else { throw db.failure }
                    let year = sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 4))
                    let length = Int(sqlite3_column_bytes(stmt, 9))
                    guard length <= 8192 else { throw StorageError("Invalid reference move data.") }
                    let data = sqlite3_column_blob(stmt, 9).map { Data(bytes: $0, count: length) }
                    rows.append(ReferenceRecord(id: Int(sqlite3_column_int64(stmt, 0)), fen: text(7),
                        result: text(5) ?? "", plies: Int(sqlite3_column_int(stmt, 8)), data: data,
                        white: text(1), black: text(2), event: text(3), year: year, lichessID: text(6)))
                }
            }
        }
    }

    func chunk(after cursor: Int, limit: Int, filter: ReferenceFilter? = nil) async throws -> [ReferenceRecord] {
        guard !isArchive, (1...4096).contains(limit) else { throw LabError.unavailable }
        if let filter, filter != ReferenceFilter() {
            try filter.validate()
            return try rows("id > \(cursor) AND " + ReferenceFilter.condition, limit: limit, filter: filter)
        }
        return try rows("id > \(cursor)", limit: limit)
    }

    func records(_ ids: [Int]) async throws -> [ReferenceRecord] {
        guard !ids.isEmpty else { return [] }
        let keys = ids.prefix(50).map(String.init).joined(separator: ",")
        return try rows("id IN (\(keys))", limit: 50)
    }

    public func browse(_ filter: ReferenceFilter, after: Int = -1) async throws -> [ReferenceSummary] {
        guard !isArchive else { throw LabError.unavailable }
        try filter.validate()
        return try rows("id > \(after) AND " + ReferenceFilter.condition, limit: 51, filter: filter, includeMoves: false).map(\.summary)
    }

    public func replay(_ summary: ReferenceSummary, matching position: Position? = nil) async throws -> ReferenceGame {
        guard let row = try await records([summary.id]).first else { throw StorageError("Game unavailable.") }
        let game = try ReferenceGame(row)
        guard game.positions.indices.contains(summary.ply),
              position == nil || game.positions[summary.ply].referenceKey == position?.referenceKey else {
            throw StorageError("The game no longer matches this position. Rebuild the index.")
        }
        return game
    }
}

extension ReferenceFilter {
    public func validate() throws {
        guard year.isEmpty || (1...9999).contains(Int(year) ?? 0) else {
            throw StorageError("Enter a year between 1 and 9999.")
        }
        guard player.utf8.count <= 128, event.utf8.count <= 128,
              !player.utf8.contains(0), !event.utf8.contains(0),
              ["", "1-0", "0-1", "1/2-1/2"].contains(result) else {
            throw StorageError("Check the search filters. Use up to 128 bytes per name.")
        }
    }

    // The index binds its position at ?1. Browsing leaves that slot unused.
    static let condition = """
        (?2='' OR instr(foldcase(g.white),foldcase(?2)) OR instr(foldcase(g.black),foldcase(?2)))
        AND (?3='' OR instr(foldcase(g.event),foldcase(?3))) AND (?4='' OR g.year=?4) AND (?5='' OR g.result=?5)
        """

    func register(in db: Connection) throws {
        let rc = sqlite3_create_function_v2(db.handle, "foldcase", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC,
            nil, { context, _, args in
                guard let value = args?[0], let bytes = sqlite3_value_text(value) else {
                    sqlite3_result_null(context)
                    return
                }
                sqlite3_result_text(context, String(cString: bytes).precomposedStringWithCanonicalMapping.lowercased(),
                                    -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }, nil, nil, nil)
        guard rc == SQLITE_OK else { throw db.failure }
    }

    func bind(to stmt: OpaquePointer, in db: Connection) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in [player, event, year, result].enumerated() {
            guard sqlite3_bind_text(stmt, Int32(index + 2), value, -1, transient) == SQLITE_OK else { throw db.failure }
        }
    }
}
#endif
