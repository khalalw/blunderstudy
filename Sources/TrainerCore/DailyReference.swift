import CSQLite
import Foundation

/// The library stores a turn UUID before drawing. Reservation and each
/// change to this cursor share the transaction that spends novelty or grades
/// the answer. A crash between stores can then only reopen the same turn.
public struct DailyReference: Sendable {
    public let puzzle: ReferencePuzzle
    public let invitation: ExampleInvitation?
    public let cursor: ReferenceCursor
}

public struct ReferenceCursor: Codable, Sendable {
    let key: String
    let skill: ExampleSkill?
    var revision: UUID?
    public internal(set) var displayed = false
    public internal(set) var ply = 0
    public internal(set) var retry = false
    public internal(set) var answered = false
    public internal(set) var solved = false
    public internal(set) var move: String?
    public internal(set) var checked: Assessment?
    public internal(set) var pending: String?
    var pendingContext: TrainingContext?

    /// Advancing to another move on a retry clears the current answer,
    /// but the first miss still counts when the player leaves the turn.
    public var hasFirstAnswer: Bool { answered || retry }

    /// Retry records the first miss. It cannot tell us whether the most
    /// recent alternative was verified, missed or left ungraded.
    public func missedLatest(inCombination: Bool) -> Bool {
        guard answered, !solved, pending == nil else { return false }
        return inCombination || move == nil || checked?.stable == true && checked?.grade == .miss
    }

    func validate(_ puzzle: ReferencePuzzle, solution: [String]? = nil) throws {
        let board: Position
        if let solution {
            guard solution.indices.contains(ply), ply.isMultiple(of: 2), pending == nil, checked == nil,
                  let frames = puzzle.board.replay(solution) else { throw LabError.changed }
            board = ply == 0 ? puzzle.board : frames[ply - 1].position
        } else {
            guard ply == 0 else { throw LabError.changed }
            board = puzzle.board
        }
        guard move.map({ board.parse($0) != nil }) ?? true,
              pending.map({ board.parse($0) != nil }) ?? true,
              !solved || answered && move != nil && pending == nil else { throw LabError.changed }
        if let checked {
            guard let move, let played = board.parse(move), Decision.validate(checked, on: board, for: played)
            else { throw LabError.changed }
        }
    }

    func save(_ id: UUID, in db: Connection) throws {
        try db.run("INSERT OR REPLACE INTO dailyTurns VALUES (?,?)", key: id.uuidString, data: JSONEncoder().encode(self))
    }
}

extension ReferencePuzzleStore {
    private func read<Value: Decodable>(_ type: Value.Type, sql: String, key: String, in db: Connection) throws -> Value? {
        try db.statement(sql) { stmt in
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(stmt, 1, key, -1, transient) == SQLITE_OK else { throw db.failure }
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return nil }
            guard status == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw db.failure }
            return try JSONDecoder().decode(type, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0))))
        }
    }

    func cursor(_ id: UUID, in db: Connection) throws -> ReferenceCursor? {
        try read(ReferenceCursor.self, sql: "SELECT record FROM dailyTurns WHERE id=?", key: id.uuidString, in: db)
    }

    func restoreTurn(_ id: UUID, in db: Connection) throws -> DailyReference? {
        guard let state = try cursor(id, in: db) else { return nil }
        if let skill = state.skill {
            guard let example = try read(UnfamiliarExample.self, sql: "SELECT record FROM examples WHERE id=?",
                                         key: state.key, in: db), example.id == state.key, example.valid,
                  example.skills.contains(skill) else { throw LabError.changed }
            let invitation = ExampleInvitation(id: id, example: example, skill: skill)
            try state.validate(example.puzzle, solution: example.solution)
            try validateInvitation(invitation, state: state, in: db)
            return DailyReference(puzzle: example.puzzle, invitation: invitation, cursor: state)
        }
        guard let puzzle = try current(state.key, in: db), puzzle.revision == state.revision else { throw LabError.changed }
        try state.validate(puzzle)
        return DailyReference(puzzle: puzzle, invitation: nil, cursor: state)
    }

    public func dailyReference(_ id: UUID) throws -> DailyReference? {
        try access { try restoreTurn(id, in: $0) }
    }

    public func beginDue(_ puzzle: ReferencePuzzle, turnID: UUID, now: Date = .now) throws -> DailyReference? {
        try access { db in
            if let existing = try restoreTurn(turnID, in: db) { return existing }
            guard let current = try current(puzzle.id, in: db), current.revision == puzzle.revision,
                  let due = current.due, due <= now else { return nil }
            let state = ReferenceCursor(key: puzzle.id, skill: nil, revision: puzzle.revision)
            try state.save(turnID, in: db)
            try markSeen(puzzle.board, in: db)
            return DailyReference(puzzle: current, invitation: nil, cursor: state)
        }
    }

    public func displayDailyReference(_ id: UUID) throws {
        try access { db in
            guard var state = try cursor(id, in: db) else { throw LabError.changed }
            state.displayed = true
            try state.save(id, in: db)
        }
    }

    /// Save before starting a potentially long offline engine check. The
    /// verified CSV line, in contrast, advances in one synchronous transaction.
    public func submitDailyReference(_ id: UUID, move: Move, context: TrainingContext? = nil) throws {
        try access { db in
            guard let turn = try restoreTurn(id, in: db), turn.invitation?.example.solution == nil,
                  turn.puzzle.board.legalMoves.contains(move) else { throw LabError.invalid }
            var state = turn.cursor
            guard !state.answered || state.retry && !state.solved,
                  state.pending == nil || state.pending == move.uci else { throw LabError.changed }
            // Replaying the pending check after a relaunch must preserve
            // the input at commitment, even if that input is unknown.
            if state.pending == nil { state.pendingContext = context }
            state.pending = move.uci
            try state.save(id, in: db)
        }
    }

    func recordDailyReference(_ id: UUID, in db: Connection, puzzle: ReferencePuzzle, move: Move?,
                              result: Assessment?, retry: Bool) throws {
        guard var state = try cursor(id, in: db), state.key == puzzle.id,
              state.pending == move?.uci, state.retry == retry,
              !state.answered || retry && !state.solved else { throw LabError.changed }
        if state.skill == nil { state.revision = puzzle.revision }
        state.pending = nil
        state.pendingContext = nil
        state.answered = true
        state.move = move?.uci
        state.checked = result
        state.solved = result?.stable == true && result?.grade == .sound
        state.retry = retry || move == nil || result?.stable == true && result?.grade == .miss
        try state.save(id, in: db)
    }
}
