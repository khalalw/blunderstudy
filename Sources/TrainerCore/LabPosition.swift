import Foundation
import CBlunderstudy

public enum LabError: LocalizedError {
    case invalid, unavailable, noGoal, changed
    public var errorDescription: String? {
        switch self {
        case .invalid: "Choose a legal, unfinished position with enough move history."
        case .unavailable: "No reliable result. Check the installed endgame tables and try again."
        case .noGoal: "Choose an earlier position with a win to convert or a draw to defend."
        case .changed: "The source changed. Reconnect the original collection or choose another ending."
        }
    }
}

public enum LabOutcome: String, Codable, Sendable {
    case win = "Win", draw = "Draw", loss = "Loss"
    var opposite: Self { self == .win ? .loss : self == .loss ? .win : .draw }
    var rank: Int { self == .win ? 2 : self == .draw ? 1 : 0 }
    func preserves(_ goal: Self) -> Bool { rank >= goal.rank }
}

public enum LabSource: Codable, Hashable, Sendable {
    case personal(String, Int)
    case study(String)
    case reference(String, Int, Int)

    public var label: String {
        switch self {
        case .personal(_, let ply): "Your game · after \(ply) half-moves"
        case .study(let name): name
        case .reference(_, let row, let ply): "Reference game \(row) · ply \(ply)"
        }
    }

    public var gameID: String? {
        if case .personal(let id, _) = self { return id }
        return nil
    }
    public var pool: String {
        switch self {
        case .personal: "personal"
        case .reference: "reference"
        case .study: "study"
        }
    }
}

/// Encode only the legal source prefix and continuation. Never infer a repetition from a FEN.
public struct LabLine: Codable, Sendable, Equatable {
    public private(set) var boards: [Position]
    public private(set) var moves: [Move]
    public var board: Position { boards[boards.count - 1] }
    var key: String { board.referenceKey.base64EncodedString() }
    var clock: Int { board.reversibleCount }
    private var status: EndgameOutcome? {
        let recent = boards.suffix(clock + 1).map { $0.native.state }
        let code = recent.withUnsafeBufferPointer { st_status($0.baseAddress, $0.count) }
        precondition(code >= 0, "Invalid chess core history")
        return EndgameOutcome(rawValue: code)
    }

    public var claimable: Bool {
        let state = status
        return state == .claimableDraw || state == .automaticDraw
    }
    public var intendedClaims: [Move] {
        guard clock >= 7, status == nil else { return [] }
        return board.legalMoves.filter { move in
            var next = self
            next.append(move)
            return next.status == .claimableDraw
        }
    }
    public var ended: LabOutcome? {
        guard let state = status, state != .claimableDraw else { return nil }
        return state.labOutcome
    }

    public init(start: Position, moves: [Move] = []) throws {
        self.boards = [start]
        self.moves = []
        guard advance(to: moves.count, in: moves) else { throw LabError.invalid }
    }

    // Validate only up to the next candidate. A later automatic draw
    // must not invalidate an earlier exercise from the same game.
    mutating func advance(to ply: Int, in game: [Move]) -> Bool {
        guard moves.count <= ply, ply <= game.count, ply <= 8192 else { return false }
        while moves.count < ply {
            let move = game[moves.count]
            guard ended == nil, board.legalMoves.contains(move) else { return false }
            append(move)
        }
        return true
    }

    mutating func append(_ move: Move) {
        let next = board.playing(move)
        boards.append(next)
        moves.append(move)
    }

    func prefix(_ ply: Int) -> Self {
        var copy = self
        copy.boards.removeLast(moves.count - ply)
        copy.moves.removeLast(moves.count - ply)
        return copy
    }

    public static func reference(_ game: ReferenceGame, at ply: Int) throws -> Self {
        guard game.positions.indices.contains(ply) else { throw LabError.invalid }
        return try Self(start: game.positions[0], moves: Array(game.moves.prefix(ply)))
    }

    public func notation(_ ply: Int) -> String {
        guard moves.indices.contains(ply) else { return "" }
        return boards[ply].san(moves[ply])
    }

    private enum CodingKeys: CodingKey { case fen, moves }
    public init(from decoder: Decoder) throws {
        let input = try decoder.container(keyedBy: CodingKeys.self)
        let start = try Position(fen: input.decode(String.self, forKey: .fen))
        let tokens = try input.decode([String].self, forKey: .moves)
        guard tokens.count <= 8192 else { throw LabError.invalid }
        try self.init(start: start)
        for token in tokens {
            guard ended == nil, let move = board.legalMoves.first(where: { $0.uci == token }) else {
                throw LabError.invalid
            }
            append(move)
        }
    }
    public func encode(to encoder: Encoder) throws {
        var out = encoder.container(keyedBy: CodingKeys.self)
        try out.encode(boards[0].fen, forKey: .fen)
        try out.encode(moves.map(\.uci), forKey: .moves)
    }
}

public struct LabExercise: Codable, Sendable, Equatable {
    public let source: LabSource
    public let line: LabLine
    public let goal: LabOutcome
    public let evidence: String
    var estimate: LabEstimate? = nil
    var savedByPlayer: Bool? = nil
    // Attribution only. FSRS continues to use the original pool, board and goal.
    var studyID: UUID? = nil
    // A secondary exposure key only. Keep the immutable LabSource and FSRS key.
    var referenceLichessID: String? = nil
    public func linked(to game: ReferenceGame) -> Self {
        var copy = self
        if case .reference = source { copy.referenceLichessID = game.lichessID }
        return copy
    }
    public var side: BoardPerspective { line.board.turn }
    /// A saved proof can outlive its table installation. Verify the original
    /// legal prefix before leaving the chooser or closing a daily summary.
    public func checkTables() async throws {
        guard line.board.needsTables else { return }
        try await checkTables(using: .shared)
    }

    func checkTables(using tables: EndgameTables) async throws {
        do {
            let checked = try await tables.exercise(line, source: source)
            guard checked.goal == goal else { throw LabError.changed }
        } catch EndgameTables.Failure.unavailable { throw LabError.unavailable }
    }

    var key: String { source.pool + "/" + line.key + "/" + goal.rawValue }
    var valid: Bool { line.ended == nil && goal != .loss && line.clock <= line.moves.count }

    func eligible(in games: [LibraryGame], practice: Practice, analyses: [String:GameAnalysis]) -> Bool {
        guard case let .personal(id, ply) = source else { return true }
        guard let item = games.first(where: { $0.id == id }),
              item.game.positions.indices.contains(ply), line.moves.count >= ply,
              item.game.positions[0] == line.boards[0],
              item.game.moves.prefix(ply).elementsEqual(line.moves.prefix(ply)),
              analyses[id]?.disputed(ply) != true else { return false }
        return item.side == line.board.turn && (savedByPlayer == true || item.automaticPractice || practice.schedule[.game(id, ply)]?.manual == true)
    }
}

struct LabChoices: Sendable {
    let before: LabOutcome?
    let results: [Move:LabOutcome]
    let principal: Move?
    var best: Move? {
        guard let rank = results.values.map(\.rank).max(), rank == LabOutcome.win.rank ||
                before.map({ rank >= $0.rank }) == true else { return nil }
        if let principal, results[principal]?.rank == rank { return principal }
        return results.filter { $0.value.rank == rank }.keys.min { $0.uci < $1.uci }
    }

    func defense(avoiding: Set<String> = []) -> Move? {
        guard let best, let goal = results[best] else { return nil }
        if goal == .win { return best } // DTZ prevents wandering in winning positions.
        let allowed = results.filter { $0.value == goal }.keys
        return allowed.filter { !avoiding.contains($0.uci) }.randomElement() ?? allowed.randomElement()
    }
}

extension EndgameTables {
    func choices(_ line: LabLine) throws -> LabChoices {
        try Task.checkCancellation()
        guard line.ended == nil, line.board.smallEnding, let path = installed else { throw LabError.unavailable }
        let frames = line.boards.map { $0.native.state }
        var rows = [STOption](repeating: STOption(), count: 256)
        var root: Int32 = 0
        let count = frames.withUnsafeBufferPointer { history in
            path.withCString { st_choices($0, path.utf8.count, history.baseAddress, history.count, &root, &rows, 256) }
        }
        try Task.checkCancellation()
        let legal = Set(line.board.legalMoves)
        guard count > 0, count == legal.count, path == installed else { throw LabError.unavailable }
        var results = [Move:LabOutcome]()
        var principal: Move?
        for row in rows.prefix(Int(count)) {
            let move = Move(row.mv)
            guard legal.contains(move) else { throw LabError.invalid }
            results[move] = EndgameOutcome(rawValue: row.outcome)?.labOutcome.opposite
            if row.principal != 0 { principal = move }
        }
        var before = EndgameOutcome(rawValue: root)?.labOutcome
        if before == .loss && !line.intendedClaims.isEmpty { before = .draw }
        if results.values.contains(.win) { before = .win }
        return LabChoices(before: before, results: results, principal: principal)
    }

    func exercise(_ line: LabLine, source: LabSource) throws -> LabExercise {
        guard line.ended == nil, line.clock <= line.moves.count else { throw LabError.invalid }
        guard let result = try read(line.boards, at: line.moves.count)?.labOutcome,
              result != .loss else { throw LabError.noGoal }
        return LabExercise(source: source, line: line, goal: result, evidence: Self.catalog)
    }

    public func starters(games: [LibraryGame], practice: Practice, analyses: [String:GameAnalysis]) throws -> [LabExercise] {
        guard verified() else { throw LabError.unavailable }
        var result = [LabExercise]()
        let saved = practice.schedule
        for item in games.sorted(by: { ($0.game.playedAt ?? $0.imported) > ($1.game.playedAt ?? $1.imported) }) {
            try Task.checkCancellation()
            let game = item.game
            var line = try LabLine(start: game.positions[0])
            for i in game.moves.indices where game.positions[i].turn == item.side && game.positions[i].smallEnding {
                guard item.automaticPractice || saved[.game(item.id, i)]?.manual == true,
                      analyses[item.id]?.disputed(i) != true, game.positions[i].legalMoves.count > 1,
                      line.advance(to: i, in: game.moves),
                      let exercise = try? exercise(line, source: .personal(item.id,i)) else { continue }
                result.append(exercise)
                break
            }
            if result.count >= 24 { break }
        }
        for (name, fen) in Self.studies {
            try Task.checkCancellation()
            let line = try LabLine(start: Position(fen: fen))
            if let study = try? exercise(line, source: .study(name)) { result.append(study) }
        }
        try Task.checkCancellation()
        return result
    }

    // Original setups. Verify the outcome from the installed tables before offering any board.
    static let studies = [
        ("The last rank", "8/k1P5/2K5/8/8/8/8/8 w - - 0 1"),
        ("Rook pawn defense", "k7/8/PK6/8/8/8/8/8 b - - 0 1"),
        ("Opposition", "8/4k3/8/4K3/4P3/8/8/8 w - - 0 1"),
        ("Rook technique", "5k2/8/8/3K4/8/8/8/R7 w - - 0 1"),
        ("Black to convert", "8/8/8/3k4/3p4/8/8/6K1 b - - 0 1"),
        ("Hold the corner", "8/8/8/8/8/1kp5/8/2K5 w - - 0 1")
    ]
}

extension EndgameOutcome {
    var labOutcome: LabOutcome {
        switch self {
        case .win: .win
        case .loss: .loss
        default: .draw
        }
    }
}
