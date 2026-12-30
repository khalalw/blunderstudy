#if os(macOS)
import CSQLite
import Foundation

/// Copy logical rows in insertion order. The order of invitations drives the
/// difficulty window and repeated visits to one position are distinct events.
struct PuzzleArchive: Codable, Sendable, Equatable {
    private struct Record: Codable, Sendable, Equatable {
        let id: String
        let data: Data
    }

    private struct Example: Codable, Sendable, Equatable {
        let id: String
        let csv: Int
        let data: Data
    }

    private struct Link: Codable, Sendable, Hashable {
        let id: String
        let game: String
    }

    private struct Rotation: Codable, Sendable, Equatable {
        let id: String
        let cursor: Int
    }

    private struct Feedback: Codable, Sendable, Equatable {
        let id: String
        let example: String
        let shown: Double
    }

    private var puzzles = [Record]()
    private var visits = [Record]()
    private var checked = [String]()
    private var seen = [String]()
    private var related = [String]()
    private var examples = [Example]()
    private var links = [Link]()
    private var classified = [String]()
    private var invitations = [Record]()
    private var turns = [Record]()
    private var rotation = [Rotation]()
    private var pending = [Feedback]()

    var count: Int { visits.count + invitations.count }

    private static let invalid = StorageError("The saved puzzle history is incomplete or unreadable.")

    /// Never execute a schema from a backup. Check the attached local file
    /// before reading it or replacing anything in it.
    private static func schema(_ db: Connection) throws -> Set<PuzzleTable> {
        var tables = Set<PuzzleTable>()
        guard try db.number("PRAGMA puzzleStore.user_version") == 0,
              try db.number("PRAGMA puzzleStore.application_id") == 0 else { throw invalid }
        try db.records("SELECT name, sql FROM puzzleStore.sqlite_schema WHERE sql IS NOT NULL") { name, bytes in
            guard let table = PuzzleTable(rawValue: name),
                  let sql = String(data: bytes, encoding: .utf8),
                  sql.filter({ !$0.isWhitespace }) == "CREATE TABLE \(name) (\(table.definition))".filter({ !$0.isWhitespace }),
                  tables.insert(table).inserted else { throw invalid }
        }
        let required = Set(PuzzleTable.allCases).subtracting([.pendingExampleFeedback])
        guard tables.isEmpty || required.isSubset(of: tables) else { throw invalid }
        return tables
    }

    static func read(_ db: Connection) throws -> Self {
        let tables = try schema(db)
        var copy = Self()
        for table in PuzzleTable.allCases where tables.contains(table) {
            try db.statement("SELECT * FROM puzzleStore.\(table.rawValue) ORDER BY rowid") { stmt in
                func text(_ index: Int32) throws -> String {
                    guard sqlite3_column_type(stmt, index) == SQLITE_TEXT,
                          let bytes = sqlite3_column_text(stmt, index),
                          let value = String(bytes: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(stmt, index))),
                                             encoding: .utf8), !value.isEmpty, !value.utf8.contains(0) else { throw invalid }
                    return value
                }
                func data(_ index: Int32) throws -> Data {
                    guard sqlite3_column_type(stmt, index) == SQLITE_BLOB,
                          let bytes = sqlite3_column_blob(stmt, index) else { throw invalid }
                    return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, index)))
                }
                func number() throws -> Int {
                    guard sqlite3_column_type(stmt, 1) == SQLITE_INTEGER else { throw invalid }
                    return Int(sqlite3_column_int64(stmt, 1))
                }
                while true {
                    try Task.checkCancellation()
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw db.failure }
                    let id = try text(0)
                    switch table {
                    case .puzzles: copy.puzzles.append(try Record(id: id, data: data(1)))
                    case .visits: copy.visits.append(try Record(id: id, data: data(1)))
                    case .checked: copy.checked.append(id)
                    case .seen: copy.seen.append(id)
                    case .related: copy.related.append(id)
                    case .examples: copy.examples.append(try Example(id: id, csv: number(), data: data(2)))
                    case .exampleLinks: copy.links.append(try Link(id: id, game: text(1)))
                    case .classified: copy.classified.append(id)
                    case .invitations: copy.invitations.append(try Record(id: id, data: data(1)))
                    case .dailyTurns: copy.turns.append(try Record(id: id, data: data(1)))
                    case .rotation: copy.rotation.append(try Rotation(id: id, cursor: number()))
                    case .pendingExampleFeedback:
                        guard sqlite3_column_type(stmt, 2) == SQLITE_FLOAT else { throw invalid }
                        copy.pending.append(try Feedback(id: id, example: text(1), shown: sqlite3_column_double(stmt, 2)))
                    }
                }
            }
        }
        return copy
    }

    /// The caller holds a single transaction across the personal and puzzle stores.
    func replace(in db: Connection) throws {
        let tables = try Self.schema(db)
        for table in PuzzleTable.allCases {
            if tables.contains(table) {
                try db.run("DELETE FROM puzzleStore.\(table.rawValue)")
            } else if table != .pendingExampleFeedback || !pending.isEmpty {
                try db.run(table.create(attached: true))
            }
        }
        for (table, entries) in [(PuzzleTable.puzzles, puzzles), (.visits, visits), (.invitations, invitations), (.dailyTurns, turns)] {
            for row in entries {
                try Task.checkCancellation()
                try db.run("INSERT INTO puzzleStore.\(table.rawValue) VALUES (?,?)", key: row.id, data: row.data)
            }
        }
        for (table, ids) in [(PuzzleTable.checked, checked), (.seen, seen), (.related, related), (.classified, classified)] {
            for id in ids {
                try Task.checkCancellation()
                try db.run("INSERT INTO puzzleStore.\(table.rawValue) VALUES (?)", key: id)
            }
        }
        for row in examples {
            try Task.checkCancellation()
            try db.run("INSERT INTO puzzleStore.examples VALUES (?,\(row.csv),?)", key: row.id, data: row.data)
        }
        for link in links {
            try Task.checkCancellation()
            try db.run("INSERT INTO puzzleStore.exampleLinks VALUES (?,CAST(? AS TEXT))", key: link.id, data: Data(link.game.utf8))
        }
        for row in rotation {
            try Task.checkCancellation()
            try db.run("INSERT INTO puzzleStore.rotation VALUES (?,\(row.cursor))", key: row.id)
        }
        for row in pending {
            try Task.checkCancellation()
            try db.statement("INSERT INTO puzzleStore.pendingExampleFeedback VALUES (?,?,?)") { stmt in
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                guard sqlite3_bind_text(stmt, 1, row.id, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(stmt, 2, row.example, -1, transient) == SQLITE_OK,
                      sqlite3_bind_double(stmt, 3, row.shown) == SQLITE_OK,
                      sqlite3_step(stmt) == SQLITE_DONE else { throw db.failure }
            }
        }
    }

    func validate(for practice: Practice) throws {
        try Task.checkCancellation()
        let decoder = JSONDecoder()
        let exposed = Set(seen)
        guard exposed.count == seen.count, seen.allSatisfy(Self.boardKey),
              Set(checked).count == checked.count, checked.allSatisfy(Self.originKey),
              Set(related).count == related.count, related.allSatisfy(Self.relatedKey),
              Set(rotation.map(\.id)).count == rotation.count,
              rotation.allSatisfy({ ReferenceSource.isDigest($0.id) && (-1...Int(Int32.max)).contains($0.cursor) })
        else { throw Self.invalid }

        var roots = [String: ReferencePuzzle]()
        for row in puzzles {
            try Task.checkCancellation()
            let puzzle = try decoder.decode(ReferencePuzzle.self, from: row.data)
            guard puzzle.id == row.id, puzzle.valid, roots[row.id] == nil else { throw Self.invalid }
            roots[row.id] = puzzle
        }
        var last = [String: ReferenceAttempt]()
        for row in visits {
            try Task.checkCancellation()
            let attempt = try decoder.decode(ReferenceAttempt.self, from: row.data)
            guard let puzzle = roots[row.id], last[row.id] != nil || puzzle.first == attempt,
                  Self.legal(attempt, on: puzzle.board) else { throw Self.invalid }
            last[row.id] = attempt
        }
        guard roots.allSatisfy({ last[$0.key] == $0.value.latest }),
              Set(classified).count == classified.count, classified.allSatisfy({ roots[$0] != nil }) else { throw Self.invalid }

        var issued = [String: ExampleVisit]()
        var ids = Set<UUID>()
        for row in invitations {
            try Task.checkCancellation()
            let visit = try decoder.decode(ExampleVisit.self, from: row.data)
            guard issued[row.id] == nil, ids.insert(visit.id).inserted, exposed.contains(row.id),
                  Self.valid(visit) else { throw Self.invalid }
            if let event = visit.feedback {
                guard let first = visit.attempt, first.blind, event.id == visit.id, event.skill == visit.skill,
                      event.exampleID == row.id, event.submitted == first.date, first.date <= event.feedback,
                      event.grade == first.grade, event.hint == first.hint else { throw Self.invalid }
            }
            issued[row.id] = visit
        }
        guard Set(pending.map(\.id)).count == pending.count else { throw Self.invalid }
        for item in pending {
            guard let event = issued[item.example]?.feedback, event.qualifies,
                  event.id.uuidString == item.id, event.feedback.timeIntervalSinceReferenceDate == item.shown else { throw Self.invalid }
        }

        // Only invited rows need to remain decoded while we check the turn
        // cursors. An imported catalog can be much larger than its history.
        var keys = Set<String>(), reserved = [String: UnfamiliarExample]()
        for row in examples {
            try Task.checkCancellation()
            let example = try decoder.decode(UnfamiliarExample.self, from: row.data)
            guard (0...2).contains(row.csv), example.fromCSV == (row.csv != 0), row.csv != 0 || roots[row.id] != nil,
                  example.id == row.id, keys.insert(row.id).inserted, example.valid else { throw Self.invalid }
            if let visit = issued[row.id] {
                // CSV removal preserves first attempts. A later import can
                // supply a different line or skill for the same position.
                // Only a live invitation needs to resume that exact line.
                if example.fromCSV && practice.daily?.nextID != visit.id { continue }
                guard example.skills.contains(visit.skill) else { throw Self.invalid }
                if let attempt = visit.attempt {
                    let ply = visit.firstAttemptPly ?? 0
                    guard ply >= 0, ply.isMultiple(of: 2), ply < (example.solution?.count ?? 1),
                          let board = example.puzzle.board.replay(Array((example.solution ?? []).prefix(ply))),
                          Self.legal(attempt, on: board.last?.position ?? example.puzzle.board) else { throw Self.invalid }
                }
                reserved[row.id] = example
            }
        }
        guard Set(links).count == links.count, links.allSatisfy({
            (keys.contains($0.id) || roots[$0.id] != nil) && Self.lichess($0.game)
        }) else { throw Self.invalid }
        try validateTurns(practice, roots: roots, issued: issued, reserved: reserved, decoder: decoder)
    }

    private func validateTurns(_ practice: Practice, roots: [String: ReferencePuzzle], issued: [String: ExampleVisit],
                               reserved: [String: UnfamiliarExample], decoder: JSONDecoder) throws {
        let daily = practice.daily
        let slot = daily?.slot
        var ids = Set<UUID>()
        for row in turns {
            try Task.checkCancellation()
            guard let id = UUID(uuidString: row.id), id.uuidString == row.id, ids.insert(id).inserted else { throw Self.invalid }
            let cursor = try decoder.decode(ReferenceCursor.self, from: row.data)
            let current = daily?.nextID == id
            let puzzle: ReferencePuzzle
            if let skill = cursor.skill {
                guard let visit = issued[cursor.key], visit.id == id, visit.skill == skill,
                      (visit.ply ?? 0) == cursor.ply, visit.ply == nil || (visit.finished == true) == cursor.solved,
                      visit.ply == nil || (cursor.pending == nil && cursor.checked == nil) else { throw Self.invalid }
                // Removing an optional CSV deliberately keeps first attempts
                // and old turn IDs. The active turn still needs its exact line.
                guard let example = reserved[cursor.key] else {
                    if current { throw Self.invalid }
                    continue
                }
                puzzle = example.puzzle
                guard !current || (!visit.retired || cursor.answered) && (!example.fromCSV || example.solution != nil)
                else { throw Self.invalid }
                try cursor.validate(puzzle, solution: example.solution)
            } else {
                // Older daily reviews can legitimately predate later visits to the same puzzle.
                guard let saved = roots[cursor.key], cursor.revision != nil,
                      !current || cursor.revision == saved.revision else { throw Self.invalid }
                puzzle = saved
                try cursor.validate(puzzle)
            }
            if current {
                guard let slot, slot.kind == .reference, slot.skill == cursor.skill,
                      slot.referenceKey == (cursor.skill == nil ? puzzle.id : nil),
                      slot.use.board == puzzle.board.practiceKey || daily?.current == nil else { throw Self.invalid }
            }
        }
        if case .reference(let id) = daily?.current {
            guard id == daily?.nextID, ids.contains(id) else { throw Self.invalid }
        }
        for result in daily?.results ?? [] {
            if case .reference(let id) = result.review {
                guard result.kind == .reference, ids.contains(id) else { throw Self.invalid }
            }
        }
    }

    private static func valid(_ visit: ExampleVisit) -> Bool {
        if let ply = visit.ply {
            guard (0..<255).contains(ply), ply.isMultiple(of: 2) else { return false }
            if let first = visit.firstAttemptPly {
                guard (0...ply).contains(first), first.isMultiple(of: 2), visit.attempt != nil else { return false }
            }
        }
        guard let attempt = visit.attempt else { return visit.finished != true }
        guard attempt.blind else { return false }
        if attempt.hint { return attempt.move == nil && attempt.grade == .miss }
        return attempt.move?.wholeMatch(of: /[a-h][1-8][a-h][1-8][qrbn]?/) != nil
    }

    private static func legal(_ attempt: ReferenceAttempt, on board: Position) -> Bool {
        if attempt.hint { return attempt.move == nil && attempt.grade == .miss }
        guard let move = attempt.move else { return false }
        return board.parse(move)?.uci == move
    }

    private static func boardKey(_ key: String) -> Bool {
        guard let data = Data(base64Encoded: key), (11...26).contains(data.count) else { return false }
        return data.base64EncodedString() == key
    }

    private static func originKey(_ key: String) -> Bool {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, let row = Int(parts[1]), let ply = Int(parts[2]) else { return false }
        return ReferenceOrigin(digest: String(parts[0]), row: row, ply: ply, label: "").valid
    }

    private static func lichess(_ key: String) -> Bool {
        ReferenceOrigin.lichessKey(String(key.dropFirst(8))) == key
    }

    private static func relatedKey(_ key: String) -> Bool {
        if lichess(key) { return true }
        if key.contains("/") { return originKey(key + "/0") }
        return key.wholeMatch(of: /[bw](?:[0-9]{1,2}[KQRBNPkqrbnp]){2,32}/) != nil
    }
}
#endif
