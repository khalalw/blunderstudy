#if os(macOS)
import Foundation
import CSQLite
import CryptoKit

public struct ReferenceProgress: Sendable, Equatable {
    public let cursor: Int
    public let indexed: Int
    public let skipped: Int
    public let complete: Bool
    public let bytes: Int
    public let batches: Int
}

public struct ReferenceBranch: Identifiable, Sendable {
    public var id: String { move.uci }
    public let move: Move
    public var white = 0
    public var draws = 0
    public var black = 0
    public var total: Int { white + draws + black }
}

public struct ReferenceMatches: Sendable {
    public let position: Position
    public let branches: [ReferenceBranch]
    public let games: [ReferenceSummary]
    public let ended: Int
    public var total: Int { branches.reduce(ended) { $0 + $1.total } }
}

/// A separate, disposable SQLite file per source digest. Leading each page
/// range with its batch number keeps the writer local as the index grows.
public struct ReferenceIndex: Sendable {
    public let source: ReferenceSource
    private let file: URL
    private let legacy: URL
    private let batchSize: Int

    // Truncate SHA-256 of the exact position key, consistently across processes.
    static func key(_ position: Data) -> Int64 {
        SHA256.hash(data: position).withUnsafeBytes { Int64(bigEndian: $0.loadUnaligned(as: Int64.self)) }
    }

    // Zero is the end of a game. Standard moves always change squares.
    static func code(_ move: Move) -> Int {
        let role: Int
        switch move.promotion {
        case "n": role = 1
        case "b": role = 2
        case "r": role = 3
        case "q": role = 4
        default: role = 0
        }
        return move.from | (move.to << 6) | (role << 12)
    }

    public init(source: ReferenceSource, directory: URL, batchSize: Int = 2048) {
        self.source = source
        self.file = directory.appendingPathComponent("positions-v2-\(source.id).sqlite")
        self.legacy = directory.appendingPathComponent("positions-v1-\(source.id).sqlite")
        self.batchSize = max(1, min(4096, batchSize))
    }

    public func remove() throws {
        try discard(file)
        try discard(legacy)
    }

    private func discard(_ url: URL) throws {
        // Never recursively remove a directory at an index path.
        if unlink(url.path) != 0 && errno != ENOENT {
            throw StorageError("Could not remove the old position index.")
        }
    }

    private func access<T>(writing: Bool = false, _ action: (Connection) throws -> T) throws -> T {
        guard !source.isArchive else { throw LabError.unavailable }
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        let flags = writing ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY
        guard sqlite3_open_v2(file.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw StorageError("Cannot open the reference index. Check available disk space.")
        }
        let db = Connection(handle: handle)
        sqlite3_busy_timeout(handle, 4000)
        sqlite3_progress_handler(handle, 10000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        if writing {
            try db.run("PRAGMA cache_size=-32768")
            try db.run("BEGIN IMMEDIATE")
            try db.run("CREATE TABLE IF NOT EXISTS batches (id INTEGER PRIMARY KEY, cursor INTEGER, valid INTEGER, skipped INTEGER, done INTEGER)")
            try db.run("CREATE TABLE IF NOT EXISTS games (id INTEGER PRIMARY KEY, white TEXT, black TEXT, event TEXT, year INTEGER, result TEXT)")
            try db.run("""
                CREATE TABLE IF NOT EXISTS hits (batch INTEGER, pos INTEGER, game INTEGER, packed INTEGER,
                    move INTEGER AS (packed & 32767) VIRTUAL,
                    result INTEGER AS (((packed >> 15) & 3) - 1) VIRTUAL,
                    ply INTEGER AS (packed >> 17) VIRTUAL,
                    PRIMARY KEY(batch,pos,game)) WITHOUT ROWID
                """)
            try db.run("""
                CREATE TABLE IF NOT EXISTS frequent_totals (
                    pos INTEGER, first_batch INTEGER, move INTEGER, white INTEGER, draws INTEGER, black INTEGER,
                    PRIMARY KEY(pos,move)) WITHOUT ROWID
                """)
        } else { try db.run("BEGIN") }
        // Closing the connection rolls back incomplete batches on any error.
        let result = try action(db)
        try Task.checkCancellation()
        try db.run("COMMIT")
        return result
    }

    private func progress(_ db: Connection) throws -> ReferenceProgress {
        // A cancelled first transaction may leave an empty SQLite file.
        guard try db.number("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='batches'") == 1 else {
            return Self.empty
        }
        let bytes = try db.number("PRAGMA page_count") * db.number("PRAGMA page_size")
        return try db.statement("SELECT cursor,valid,skipped,done,id FROM batches ORDER BY id DESC LIMIT 1") { stmt in
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return Self.empty
            case SQLITE_ROW:
                let batches = Int(sqlite3_column_int64(stmt, 4))
                return ReferenceProgress(cursor: Int(sqlite3_column_int64(stmt, 0)), indexed: Int(sqlite3_column_int64(stmt, 1)),
                    skipped: Int(sqlite3_column_int64(stmt, 2)), complete: sqlite3_column_int(stmt, 3) == 1,
                    bytes: bytes, batches: batches)
            default: throw db.failure
            }
        }
    }

    private static let empty = ReferenceProgress(cursor: -1, indexed: 0, skipped: 0, complete: false, bytes: 0, batches: 0)

    public func status() async throws -> ReferenceProgress {
        try source.checkFile()
        guard FileManager.default.fileExists(atPath: file.path) else { return Self.empty }
        return try access { try progress($0) }
    }

    /// Start counting at four visits in one batch or a visit in successive
    /// batches. Include every continuation and ending from then on.
    private func summarize(_ batch: Int, in db: Connection) throws {
        try db.run("""
            WITH frequent AS (
                SELECT pos FROM hits WHERE batch=\(batch) GROUP BY pos
                HAVING count(*) >= 4
                    OR EXISTS (SELECT 1 FROM frequent_totals t WHERE t.pos=hits.pos)
                    OR (\(batch)>1 AND EXISTS (
                        SELECT 1 FROM hits prev WHERE prev.batch=\(batch)-1 AND prev.pos=hits.pos
                    ))
            )
            INSERT INTO frequent_totals(pos,first_batch,move,white,draws,black)
            SELECT h.pos,h.batch,h.move,sum(h.result=1),sum(h.result=0),sum(h.result=-1)
            FROM frequent f CROSS JOIN hits h ON h.batch=\(batch) AND h.pos=f.pos
            GROUP BY h.pos,h.move
            ON CONFLICT(pos,move) DO UPDATE SET
                white=white+excluded.white, draws=draws+excluded.draws, black=black+excluded.black
            """)
    }

    /// The earliest cached move marks the start of full coverage for this
    /// position. Count earlier hits directly. A popular opening usually has
    /// coverage from batch one and needs no hit scan at all.
    private static let compactCounts = """
        SELECT move,sum(white),sum(draws),sum(black) FROM (
            SELECT move,white,draws,black FROM frequent_totals WHERE pos=?1
            UNION ALL
            SELECT h.move,h.result=1,h.result=0,h.result=-1
            FROM batches b CROSS JOIN hits h ON h.batch=b.id AND h.pos=?1
            WHERE b.id <= coalesce((SELECT min(first_batch)-1 FROM frequent_totals WHERE pos=?1),
                                   (SELECT max(id) FROM batches))
        ) GROUP BY move
        """

    public func advance() async throws -> ReferenceProgress {
        let before = try await status()
        if before.complete {
            try discard(legacy)
            return before
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let free = try file.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           free < 2_000_000_000 { throw StorageError("Indexing paused. Make more disk space before resuming.") }
        try Task.checkCancellation()
        let rows = try await source.chunk(after: before.cursor, limit: batchSize)
        try Task.checkCancellation()
        try source.checkFile()
        let result = try access(writing: true) { db in
            let current = try progress(db)
            guard current.cursor == before.cursor, current.batches == before.batches else {
                throw CancellationError()
            }
            let batch = try db.number("SELECT coalesce(max(id),0)+1 FROM batches")
            var valid = before.indexed
            var skipped = before.skipped
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            try db.statement("INSERT INTO games VALUES(?,?,?,?,?,?)") { game in
                try db.statement("INSERT INTO hits VALUES(\(batch),?,?,?) ON CONFLICT(batch,pos,game) DO NOTHING") { hit in
                    for row in rows {
                        try Task.checkCancellation()
                        let entries: [ReferenceRecord.Entry]
                        do { entries = try row.indexEntries() }
                        catch { skipped += 1; continue }
                        let summary = row.summary
                        sqlite3_reset(game)
                        sqlite3_bind_int64(game, 1, Int64(row.id))
                        sqlite3_bind_text(game, 2, summary.white, -1, transient)
                        sqlite3_bind_text(game, 3, summary.black, -1, transient)
                        sqlite3_bind_text(game, 4, summary.event, -1, transient)
                        if let year = summary.year { sqlite3_bind_int64(game, 5, Int64(year)) }
                        else { sqlite3_bind_null(game, 5) }
                        sqlite3_bind_text(game, 6, row.result, -1, transient)
                        guard sqlite3_step(game) == SQLITE_DONE else { throw db.failure }
                        // 15 move bits, 2 result bits and up to 13 ply bits.
                        let score = row.result == "1-0" ? 2 : row.result == "0-1" ? 0 : 1
                        for entry in entries {
                            sqlite3_reset(hit)
                            let packed = (entry.ply << 17) | (score << 15) | (entry.next.map(Self.code) ?? 0)
                            sqlite3_bind_int64(hit, 1, Self.key(entry.key))
                            sqlite3_bind_int64(hit, 2, Int64(row.id))
                            sqlite3_bind_int64(hit, 3, Int64(packed))
                            guard sqlite3_step(hit) == SQLITE_DONE else { throw db.failure }
                        }
                        valid += 1
                    }
                }
            }
            let cursor = rows.last?.id ?? source.maximumID
            let complete = rows.count < batchSize || cursor == source.maximumID
            if complete { skipped = source.count - valid }
            try summarize(batch, in: db)
            try source.checkFile()
            try db.run("INSERT INTO batches VALUES(\(batch),\(cursor),\(valid),\(skipped),\(complete ? 1 : 0))")
            return try progress(db)
        }
        // Only a committed final batch can retire the previous file.
        if result.complete { try discard(legacy) }
        return result
    }

    public func lookup(_ board: Position, filter: ReferenceFilter = .init(), after: Int = -1) async throws -> ReferenceMatches {
        try filter.validate()
        try source.checkFile()
        let key = Self.key(board.referenceKey)
        let legal = Dictionary(uniqueKeysWithValues: board.legalMoves.map { (Self.code($0), $0) })
        return try access { db in
            let filtered = filter != ReferenceFilter()
            if filtered { try filter.register(in: db) }
            let join = " JOIN games g ON g.id=h.game"
            let from = " FROM batches b CROSS JOIN hits h ON h.batch=b.id AND h.pos=?1"
            let conditions = filtered ? " WHERE " + ReferenceFilter.condition : ""
            func each(_ sql: String, read: (OpaquePointer) throws -> Void) throws {
                try db.statement(sql) { stmt in
                    guard sqlite3_bind_int64(stmt, 1, key) == SQLITE_OK else { throw db.failure }
                    if filtered { try filter.bind(to: stmt, in: db) }
                    while true {
                        switch sqlite3_step(stmt) {
                        case SQLITE_ROW: try read(stmt)
                        case SQLITE_DONE: return
                        default: throw db.failure
                        }
                    }
                }
            }
            func text(_ s: OpaquePointer, _ i: Int32) -> String {
                sqlite3_column_text(s, i).map { String(cString: $0) } ?? ""
            }
            var games = [ReferenceSummary]()
            let fields = "SELECT g.id,g.white,g.black,g.event,g.year,g.result,h.ply,h.move"
            let page: String
            if filtered {
                page = fields + from + join + conditions + " AND b.cursor>\(after) AND h.game>\(after) ORDER BY b.id,h.game LIMIT 51"
            } else {
                // Resolve at most 50 IDs and one lookahead before reading game metadata.
                page = "WITH page AS MATERIALIZED (SELECT h.game,h.ply,h.move" + from +
                    " WHERE b.cursor>\(after) AND h.game>\(after) ORDER BY b.id,h.game LIMIT 51) " +
                    fields + " FROM page h" + join + " ORDER BY h.game"
            }
            var moves = [Int]()
            var pageCount = 0
            try each(page) { stmt in
                pageCount += 1
                var row = ReferenceSummary(id: Int(sqlite3_column_int64(stmt, 0)), white: text(stmt, 1),
                    black: text(stmt, 2), event: text(stmt, 3),
                    year: sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 4)),
                    result: text(stmt, 5))
                row.ply = Int(sqlite3_column_int64(stmt, 6))
                let code = Int(sqlite3_column_int64(stmt, 7))
                // A hash match alone cannot establish legality. Replay still
                // compares the full position key before opening a game.
                guard code == 0 || legal[code] != nil else { return }
                games.append(row)
                moves.append(code)
            }
            var branches = [Int: ReferenceBranch]()
            var ended = 0
            func add(_ code: Int, white: Int, draws: Int, black: Int) {
                if code == 0 { ended += white + draws + black; return }
                guard let move = legal[code] else { return }
                var branch = branches[code] ?? ReferenceBranch(move: move)
                branch.white += white
                branch.draws += draws
                branch.black += black
                branches[code] = branch
            }

            if after < 0 && pageCount < 51 {
                // The first page contains every match. Avoid a second seek
                // into each batch for rare and absent positions.
                for (move, game) in zip(moves, games) {
                    add(move, white: game.result == "1-0" ? 1 : 0, draws: game.result == "1/2-1/2" ? 1 : 0,
                            black: game.result == "0-1" ? 1 : 0)
                }
            } else {
                let counts: String
                if !filtered {
                    counts = Self.compactCounts
                } else {
                    // Filters require direct grouping.
                    counts = "SELECT h.move,sum(h.result=1),sum(h.result=0),sum(h.result=-1)" + from +
                        (filtered ? join : "") + conditions + " GROUP BY h.move"
                }
                try each(counts) { stmt in
                    add(Int(sqlite3_column_int64(stmt, 0)), white: Int(sqlite3_column_int64(stmt, 1)),
                            draws: Int(sqlite3_column_int64(stmt, 2)), black: Int(sqlite3_column_int64(stmt, 3)))
                }
            }
            return ReferenceMatches(position: board, branches: branches.values.sorted { (-$0.total, $0.id) < (-$1.total, $1.id) },
                                    games: games, ended: ended)
        }
    }
}
#endif
