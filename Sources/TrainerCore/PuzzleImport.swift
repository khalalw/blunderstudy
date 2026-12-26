import CSQLite
import Foundation

public enum ExampleSkill: String, CaseIterable, Codable, Sendable, Identifiable {
    case defense = "Attacked pieces", fork = "Fork", pin = "Pin", skewer = "Skewer", mate = "Checkmate"
    case hanging = "Hanging pieces", endgame = "Endgame"
    public var id: String { rawValue }

    var motif: Skill? { Skill(rawValue: rawValue) }

    static func nominations(_ themes: String) -> [Self] {
        let tags = Set(themes.split(separator: " "))
        return allCases.filter {
            switch $0 {
            case .defense: tags.contains("defensiveMove")
            case .fork: tags.contains("fork")
            case .pin: tags.contains("pin")
            case .skewer: tags.contains("skewer")
            case .mate: !tags.isDisjoint(with: ["mate", "mateIn1", "mateIn2", "mateIn3", "mateIn4", "mateIn5"])
            case .hanging: tags.contains("hangingPiece")
            case .endgame: tags.contains("endgame")
            }
        }
    }
}

public struct PuzzleImportReport: Sendable, Codable, Equatable {
    public private(set) var rows = 0
    public fileprivate(set) var rejected = 0
    public fileprivate(set) var filtered = 0
    public fileprivate(set) var missingHistory = 0
    public fileprivate(set) var missingDefenseHistory = 0
    public fileprivate(set) var duplicates = 0
    public fileprivate(set) var eligible = [ExampleSkill: Int]()
    public fileprivate(set) var complete = false
    fileprivate var offset: UInt64 = 0
    public var accepted: Int { rows - rejected - filtered - missingHistory - duplicates }

    fileprivate mutating func advance(to offset: UInt64) {
        rows += 1
        self.offset = offset
    }
}

struct PuzzleRow: Codable, Sendable {
    let id: String
    let fen: String
    let moves: [String]
    let rating: Int
    let themes: String
    let url: String
    let digest: String
    let row: Int

    // Require the public puzzle export's game link and ply marker. This is
    // a format check only. Never follow the URL or transmit the source ID.
    var hasPuzzleGameLink: Bool {
        guard let match = url.wholeMatch(of: #/https://lichess\.org/(?:game/)?([A-Za-z0-9]{8})(?:/(?:white|black))?#[0-9]{1,4}/#)
        else { return false }
        return match.1 != "analysis" && match.1 != "training"
    }

    var game: String? {
        guard let parsed = URL(string: url), parsed.host == "lichess.org" else { return nil }
        var path = parsed.path.split(separator: "/")[...]
        if path.first == "game" { path = path.dropFirst() }
        guard let token = path.first, [8, 12].contains(token.count),
              token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return "lichess/" + token.prefix(8)
    }

    // The file's first ply belongs to the opponent. Never pass the remaining
    // moves to the opportunity detector, including an apparent forced mate.
    func root() throws -> LabLine {
        let start = try Position(fen: fen)
        guard let setup = moves.first, let step = try start.native.replay([setup], uci: true).first,
              Move(step.move).uci == setup else { throw LabError.invalid }
        var line = try LabLine(start: start)
        guard line.ended == nil, !line.claimable else { throw LabError.invalid }
        line.append(Move(step.move))
        guard line.ended == nil, !line.claimable, line.board.legalMoves.count > 1 else { throw LabError.invalid }
        // At eight reversible plies the setup itself might already have
        // a threefold claim. A reset cannot recover that missing history.
        guard start.reversibleCount < 8, line.supportsEstimate else { throw ImportIssue.history }
        return line
    }

    func solution(for puzzle: ReferencePuzzle) -> [String]? {
        guard let origin = puzzle.origins.first, origin.digest == digest, origin.row == row,
              origin.label == "Lichess · \(id)", moves.count.isMultiple(of: 2),
              moves.dropFirst().first == puzzle.proof.best, let setup = try? root(),
              setup.boards == puzzle.line.boards, setup.moves == puzzle.line.moves else { return nil }
        return Array(moves.dropFirst())
    }

    func validateContinuation(from root: LabLine) throws {
        let tokens = Array(moves.dropFirst())
        guard !tokens.count.isMultiple(of: 2),
              let frames = try? root.board.native.replay(tokens, uci: true) else { throw LabError.invalid }
        var trace = root
        for (step, token) in zip(frames, tokens) {
            let move = Move(step.move)
            guard move.uci == token, trace.ended == nil, !trace.claimable else { throw LabError.invalid }
            trace.append(move)
        }
    }
}

enum ImportIssue: Error { case history }

#if os(macOS)
import CBlunderstudy

// Lichess uses one physical line per puzzle. Reject multiline fields and
// malformed quoting rather than allowing them to swallow the next puzzle.
private struct PuzzleCSV {
    let fields: [String: Int]
    let count: Int

    init(header: Data) throws {
        var names = try Self.split(header)
        if names.first?.first == "\u{feff}" { names[0].removeFirst() }
        let required = ["PuzzleId", "FEN", "Moves", "Rating", "Themes"]
        guard Set(names).count == names.count, Set(names).isSuperset(of: required) else {
            throw StorageError("Select a Lichess puzzle CSV with its header.")
        }
        fields = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })
        count = names.count
    }

    static func split(_ data: Data) throws -> [String] {
        guard !data.isEmpty, !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw LabError.invalid
        }
        if !text.contains("\"") { return text.components(separatedBy: ",") }
        var result = [String](), field = ""
        var quoted = false, closed = false
        for ch in text {
            if quoted {
                if ch == "\"" { closed = true; quoted = false } else { field.append(ch) }
            } else if ch == "," {
                result.append(field)
                field = ""
                closed = false
            } else if ch == "\"" && (closed || field.isEmpty) {
                if closed { field.append(ch) }
                quoted = true
                closed = false
            } else {
                guard !closed, ch != "\"" else { throw LabError.invalid }
                field.append(ch)
            }
        }
        guard !quoted else { throw LabError.invalid }
        return result + [field]
    }

    func parse(_ data: Data, digest: String, row: Int, range: ClosedRange<Int>) throws -> PuzzleRow? {
        try data.withUnsafeBytes { buffer in
            let bytes = buffer.bindMemory(to: UInt8.self)
            // Fast path for plain ASCII. Leave quoting and full UTF-8 validation
            // to the original parser, including for fields we never store.
            if bytes.contains(where: { $0 == 34 || $0 >= 128 }) {
                let values = try Self.split(data)
                guard values.count == count else { throw LabError.invalid }
                return try parse(digest: digest, row: row, range: range) { values[$0].utf8 }
            }
            guard !bytes.contains(0) else { throw LabError.invalid }
            let values = bytes.split(separator: 44, maxSplits: count, omittingEmptySubsequences: false)
            guard values.count == count else { throw LabError.invalid }
            return try parse(digest: digest, row: row, range: range) { values[$0] }
        }
    }

    private func parse<Field: Collection<UInt8>>(digest: String, row: Int, range: ClosedRange<Int>,
                                                 value: (Int) -> Field) throws -> PuzzleRow? {
        func field(_ name: String) -> String { fields[name].map { String(decoding: value($0), as: UTF8.self) } ?? "" }
        let id = field("PuzzleId")
        guard (1...64).contains(id.utf8.count), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              let rating = Int(field("Rating")), (1...9999).contains(rating),
              let theme = fields["Themes"], !value(theme).isEmpty else { throw LabError.invalid }
        guard range.contains(rating) else { return nil }
        let themes = field("Themes")
        guard !ExampleSkill.nominations(themes).isEmpty else { return nil }
        let moves = field("Moves").split(separator: " ").map(String.init)
        guard (2...256).contains(moves.count), moves.allSatisfy({ (4...5).contains($0.utf8.count) }) else {
            throw LabError.invalid
        }
        return PuzzleRow(id: id, fen: field("FEN"), moves: moves, rating: rating, themes: themes,
                         url: field("GameUrl"), digest: digest, row: row)
    }
}

private struct PuzzleReader {
    let file: FileHandle
    var offset: UInt64 = 0
    private var chunk = Data()
    private var index = 0

    init(file: FileHandle) { self.file = file }

    mutating func seek(_ value: UInt64) throws {
        try file.seek(toOffset: value)
        offset = value
        chunk = Data()
        index = 0
    }

    mutating func next() throws -> Data? {
        var line = Data()
        while true {
            if index == chunk.count {
                chunk = try file.readImportChunk() ?? Data()
                index = 0
                if chunk.isEmpty { return line.isEmpty ? nil : line }
            }
            let end = chunk[index...].firstIndex(of: 10) ?? chunk.count
            guard line.count + end - index <= 65536 else { throw StorageError("CSV record exceeds 64 KB. Check the file format.") }
            line.append(chunk[index..<end])
            offset += UInt64(end - index)
            index = end
            if index < chunk.count {
                index += 1
                offset += 1
                if line.last == 13 { line.removeLast() }
                return line
            }
        }
    }
}

/// A staging database, independent of both Library.sqlite and reference review
/// cards. Partial dumps have a resumable cursor but cannot supply practice.
public actor PuzzleImport {
    public static let shared = PuzzleImport(file: AppPaths.references.appendingPathComponent("lichess-v1.sqlite"))
    private let file: URL
    public init(file: URL) { self.file = file }

    private func access<T>(_ body: (Connection) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try Connection.transaction(path: file.path) { db in
            try db.run("CREATE TABLE IF NOT EXISTS dumps (id TEXT PRIMARY KEY, report BLOB NOT NULL, done INTEGER DEFAULT 0)")
            try db.run("""
                CREATE TABLE IF NOT EXISTS candidates (
                    id TEXT NOT NULL, board TEXT NOT NULL, dump TEXT REFERENCES dumps(id) ON DELETE CASCADE,
                    rating INTEGER, tags TEXT, record BLOB, checked INTEGER DEFAULT 0,
                    PRIMARY KEY(dump,id), UNIQUE(dump,board))
                """)
            let value = try body(db)
            try Task.checkCancellation()
            return value
        }
    }

    private func report(_ db: Connection, _ key: String) throws -> PuzzleImportReport? {
        try db.statement("SELECT report FROM dumps WHERE id=?") { stmt in
            guard sqlite3_bind_text(stmt, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { throw db.failure }
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return nil
            case SQLITE_ROW:
                guard let bytes = sqlite3_column_blob(stmt, 0) else { throw db.failure }
                return try JSONDecoder().decode(PuzzleImportReport.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0))))
            default: throw db.failure
            }
        }
    }

    public func read(_ url: URL, range: ClosedRange<Int> = 1000...1600, batch: Int = 2000,
                     progress: @Sendable (PuzzleImportReport) -> Void = { _ in }) throws -> PuzzleImportReport {
        try Task.checkCancellation()
        guard url.isFileURL, (1...10000).contains(batch),
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw LabError.invalid }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        if url.pathExtension.lowercased() == "zst" {
            // Use an anonymous, seekable file so both formats share the same
            // CSV digest and byte offsets. Never checkpoint an incomplete frame.
            guard let scratch = tmpfile() else { throw StorageError("Could not create a temporary puzzle CSV.") }
            defer { fclose(scratch) }
            let csv = FileHandle(fileDescriptor: fileno(scratch), closeOnDealloc: false)
            let status = st_zstd(input.fileDescriptor, csv.fileDescriptor, 4 << 30) { Task.isCancelled ? 1 : 0 }
            try Task.checkCancellation()
            guard status == 1 else {
                throw StorageError("Could not expand the puzzle archive. Check the download and free disk space. The CSV limit is 4 GiB.")
            }
            return try readCSV(csv, range: range, batch: batch, progress: progress)
        }
        return try readCSV(input, range: range, batch: batch, progress: progress)
    }

    private func readCSV(_ input: FileHandle, range: ClosedRange<Int>, batch: Int,
                         progress: @Sendable (PuzzleImportReport) -> Void) throws -> PuzzleImportReport {
        let digest = try input.importSHA256()
        let key = "\(digest)/\(range.lowerBound)/\(range.upperBound)"
        var reader = PuzzleReader(file: input)
        guard let header = try reader.next() else { throw StorageError("The puzzle CSV is empty.") }
        let csv = try PuzzleCSV(header: header)
        var stats = try access { db in
            if let saved = try report(db, key) { return saved }
            let empty = PuzzleImportReport()
            try db.run("INSERT INTO dumps(id,report) VALUES (?,?)", key: key, data: JSONEncoder().encode(empty))
            return empty
        }
        if stats.complete { return stats }
        if stats.offset > 0 { try reader.seek(stats.offset) }
        while true {
            try Task.checkCancellation()
            let cursor = stats.rows
            var candidates = [(PuzzleRow, String)]()
            var done = false
            for _ in 0..<batch {
                try Task.checkCancellation()
                guard let data = try reader.next() else { done = true; break }
                stats.advance(to: reader.offset)
                do {
                    guard let row = try csv.parse(data, digest: digest, row: stats.rows, range: range) else {
                        stats.filtered += 1
                        continue
                    }
                    let line: LabLine
                    do { line = try row.root() }
                    catch ImportIssue.history {
                        stats.missingHistory += 1
                        if ExampleSkill.nominations(row.themes).contains(.defense) { stats.missingDefenseHistory += 1 }
                        continue
                    }
                    try row.validateContinuation(from: line)
                    candidates.append((row, line.key))
                } catch { stats.rejected += 1 }
            }
            if done, try input.importSHA256() != digest {
                try access { try $0.run("DELETE FROM dumps WHERE id=? AND done=0", key: key) }
                throw LabError.changed
            }
            try access { db in
                guard try report(db, key)?.rows == cursor else { throw LabError.changed }
                try db.statement("INSERT OR IGNORE INTO candidates(id,board,dump,rating,tags,record) VALUES(?,?,?,?,?,?)") { stmt in
                    for (row, board) in candidates {
                        try Task.checkCancellation()
                        sqlite3_reset(stmt)
                        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                        let skills = ExampleSkill.nominations(row.themes)
                        let tags = skills.map { "|" + $0.rawValue + "|" }.joined()
                        let record = try JSONEncoder().encode(row)
                        guard sqlite3_bind_text(stmt, 1, row.id, -1, copy) == SQLITE_OK,
                              sqlite3_bind_text(stmt, 2, board, -1, copy) == SQLITE_OK,
                              sqlite3_bind_text(stmt, 3, key, -1, copy) == SQLITE_OK,
                              sqlite3_bind_int(stmt, 4, Int32(row.rating)) == SQLITE_OK,
                              sqlite3_bind_text(stmt, 5, tags, -1, copy) == SQLITE_OK,
                              record.withUnsafeBytes({ sqlite3_bind_blob(stmt, 6, $0.baseAddress, Int32($0.count), copy) }) == SQLITE_OK,
                              sqlite3_step(stmt) == SQLITE_DONE else { throw db.failure }
                        if sqlite3_changes(db.handle) == 0 { stats.duplicates += 1 }
                        else { for skill in skills { stats.eligible[skill, default: 0] += 1 } }
                    }
                }
                if done { try deduplicate(db, key: key, stats: &stats) }
                stats.complete = done
                try db.run("UPDATE dumps SET report=?2, done=\(done ? 1 : 0) WHERE id=?1",
                           key: key, data: JSONEncoder().encode(stats))
            }
            progress(stats)
            if done { return stats }
        }
    }

    // Partial imports only reserve their own rows. First complete export wins,
    // even if another file was paused halfway through the same positions.
    private func deduplicate(_ db: Connection, key: String, stats: inout PuzzleImportReport) throws {
        guard try db.number("SELECT EXISTS(SELECT 1 FROM dumps WHERE done=1)") == 1 else { return }
        try db.run("""
            UPDATE candidates AS c SET checked=-1 WHERE c.dump=? AND EXISTS (
              SELECT 1 FROM dumps d WHERE d.done=1 AND (
                EXISTS (SELECT 1 FROM candidates x WHERE x.dump=d.id AND x.id=c.id) OR
                EXISTS (SELECT 1 FROM candidates x WHERE x.dump=d.id AND x.board=c.board)))
            """, key: key)
        try db.query("SELECT tags FROM candidates WHERE checked=-1") { data in
            try Task.checkCancellation()
            stats.duplicates += 1
            for tag in String(decoding: data, as: UTF8.self).split(separator: "|") {
                guard let skill = ExampleSkill(rawValue: String(tag)) else { throw LabError.invalid }
                if stats.eligible[skill] == 1 { stats.eligible[skill] = nil }
                else { stats.eligible[skill, default: 0] -= 1 }
            }
        }
        try db.run("DELETE FROM candidates WHERE checked=-1")
    }

    // Use the unique (dump, board) index. A scan per old proof would read the
    // entire import each time. Never match a transposition from another dump.
    func recover(_ examples: [UnfamiliarExample]) throws -> [UnfamiliarExample] {
        try access { db in
            var recovered = [UnfamiliarExample]()
            try db.statement("""
                SELECT c.record FROM dumps d CROSS JOIN candidates c
                WHERE d.done=1 AND c.dump=d.id AND c.board=?1
                """) { stmt in
                for var example in examples {
                    try Task.checkCancellation()
                    sqlite3_reset(stmt)
                    guard sqlite3_bind_text(stmt, 1, example.id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
                    else { throw db.failure }
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { continue }
                    guard status == SQLITE_ROW else { throw db.failure }
                    guard let bytes = sqlite3_column_blob(stmt, 0),
                          let row = try? JSONDecoder().decode(PuzzleRow.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))),
                          row.rating == example.rating, row.game == example.game,
                          let moves = row.solution(for: example.puzzle) else { continue }
                    example.solution = moves
                    if example.valid { recovered.append(example) }
                }
            }
            return recovered
        }
    }

    func pending(_ skill: ExampleSkill, range: ClosedRange<Int>, limit: Int, combinationsOnly: Bool = false) throws -> [PuzzleRow] {
        try Task.checkCancellation()
        guard limit > 0, FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try access { db in
            guard try db.number("SELECT EXISTS(SELECT 1 FROM dumps WHERE done=1)") == 1 else { return [] }
            // A missing skill or narrow rating range can require scanning the entire dump.
            sqlite3_progress_handler(db.handle, 10000, { _ in Task.isCancelled ? 1 : 0 }, nil)
            defer { sqlite3_progress_handler(db.handle, 0, nil, nil) }
            var rows = [PuzzleRow]()
            do {
                try db.query("""
                    SELECT record FROM candidates c NOT INDEXED JOIN dumps d ON c.dump=d.id
                    WHERE d.done=1 AND checked=0 AND rating BETWEEN \(range.lowerBound) AND \(range.upperBound)
                    AND tags LIKE '%|\(skill.rawValue)|%'
                    \(combinationsOnly ? "AND json_array_length(CAST(c.record AS TEXT), '$.moves') >= 4" : "")
                    ORDER BY c.rowid LIMIT \(limit)
                    """) { rows.append(try JSONDecoder().decode(PuzzleRow.self, from: $0)) }
            } catch {
                try Task.checkCancellation()
                throw error
            }
            return rows
        }
    }

    func finish(_ row: PuzzleRow) throws {
        guard row.digest.utf8.count == 64, row.digest.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw LabError.invalid }
        try access { try $0.run("UPDATE candidates SET checked=1 WHERE id=?1 AND dump IN (SELECT id FROM dumps WHERE done=1) AND dump LIKE '\(row.digest)/%'", key: row.id) }
    }

    public func inventory() throws -> (imported: Int, partial: Bool, hasFiles: Bool) {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: file.path) else { return (0, false, false) }
        return try access { db in
            var count = 0, partial = false
            try db.query("SELECT report FROM dumps") { data in
                let report = try JSONDecoder().decode(PuzzleImportReport.self, from: data)
                if report.complete { count += report.accepted }
                else { partial = true }
            }
            return (count, partial, try db.number("SELECT COUNT(*) FROM dumps") > 0)
        }
    }

    public func remove() throws {
        try access { try $0.run("DELETE FROM dumps") }
        // This file holds only CSV staging. Return its pages after an explicit
        // removal, outside the write transaction and without unlinking a live DB.
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let database = handle,
              sqlite3_exec(database, "VACUUM", nil, nil, nil) == SQLITE_OK else {
            throw StorageError("Removed the puzzles. SQLite couldn’t release the unused disk space.")
        }
    }
}
#endif
