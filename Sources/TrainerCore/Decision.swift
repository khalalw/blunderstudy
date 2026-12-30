import Foundation

public struct LibraryGame: Identifiable, Sendable {
    public var id: String { game.legacyKey ?? game.id }
    public let game: Game
    public let side: BoardPerspective
    public let imported: Date

    public init(game: Game, side: BoardPerspective, imported: Date) {
        self.game = game
        self.side = side
        self.imported = imported
    }

    public var record: StoredGame {
        var record = StoredGame(id: id, raw: game.raw, imported: imported, side: side)
        record.archive = game.archive
        record.sync = game.sync
        return record
    }

    public func name(_ color: BoardPerspective) -> String {
        game.tags[color == .white ? "White" : "Black"] ?? color.rawValue.capitalized
    }

    public var opponent: String { name(side == .white ? .black : .white) }

    public var timeControl: String {
        if isSparring, (game.tags["TimeControl"] ?? "-") == "-" { return "Untimed" }
        guard let raw = game.tags["TimeControl"] else { return "Unknown time" }
        return Self.clockLabel(raw, source: sourceCategory)
    }

    /// PGN bases are in seconds. Keep pool keys raw, but show the same clock in Games and filters.
    static func clockLabel(_ raw: String, source: String) -> String {
        let parts = raw.split(separator: "+", omittingEmptySubsequences: false)
        guard let first = parts.first, let seconds = Int(first), parts.count <= 2 else { return raw }
        if source == "Lichess", parts.count == 2, let increment = Int(parts[1]),
           let rapid = LichessRapid(baseSeconds: seconds, increment: increment) {
            return rapid.label
        }
        if source == "Sparring", parts.count == 2, seconds > 0, seconds % 60 != 0 {
            return "\(seconds / 60):\(String(format: "%02d", seconds % 60))+\(parts[1])"
        }
        guard seconds >= 60, seconds % 60 == 0 else { return raw }
        return "\(seconds / 60)+\(parts.count == 2 ? String(parts[1]) : "0")"
    }
}

public enum Exercise: Codable, Hashable, Sendable {
    case sample(String)
    case game(String, Int)
    case punish(String, Int)

    public var gameID: String? {
        switch self {
        case let .game(id, _), let .punish(id, _): id
        case .sample: nil
        }
    }

    public var isPunishment: Bool {
        if case .punish = self { return true }
        return false
    }

    /// Break equal-date, equal-priority ties before shuffling the selected subset.
    private var order: (String, Int, Int) {
        switch self {
        case let .sample(id): (id, -1, 0)
        case let .game(id, ply): (id, ply, 0)
        case let .punish(id, ply): (id, ply, 1)
        }
    }

    func precedes(_ other: Exercise) -> Bool { order < other.order }

    public var sourcePly: Int? {
        switch self {
        case let .game(_, ply), let .punish(_, ply): ply
        case .sample: nil
        }
    }

    func practiceKey(in games: some GameLookup) -> String? {
        practicePosition(in: games)?.practiceKey
    }

    func practicePosition(in games: some GameLookup) -> Position? {
        guard let id = gameID, let ply = sourcePly, let game = games.game(withID: id)?.game,
              game.moves.indices.contains(ply) else { return nil }
        return game.positions[ply + (isPunishment ? 1 : 0)]
    }

    var sibling: Exercise? {
        switch self {
        case let .game(id, ply): .punish(id, ply)
        case let .punish(id, ply): .game(id, ply)
        case .sample: nil
        }
    }
}

/// Interactive actions use the library's index. Ordered subsets and single-game
/// fixtures can provide the same lookup without constructing a second library.
public protocol GameLookup: Sendable {
    func game(withID id: String) -> LibraryGame?
}

extension Dictionary: GameLookup where Key == String, Value == LibraryGame {
    public func game(withID id: String) -> LibraryGame? { self[id] }
}

extension Array: GameLookup where Element == LibraryGame {
    public func game(withID id: String) -> LibraryGame? { first { $0.id == id } }
    var indexed: [String: LibraryGame] {
        Dictionary(lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

public struct Decision: Sendable {
    public let exercise: Exercise
    public let position: Position
    public let previous: Position?
    public let previousMove: Move?
    private let start: Position
    private let history: ArraySlice<Move>
    /// Recorded half-moves before the prompt, including the mistake for a punishment.
    public var ply: Int { history.count }
    public var initialFEN: String { start.fen }
    public var prefix: [String] { history.map(\.uci) }
    public let example: Move
    public let note: String
    public let source: String

    public init?(_ exercise: Exercise, library: some GameLookup) {
        self.exercise = exercise
        switch exercise {
        case .sample(let id):
            guard let sample = Sample.all.first(where: { $0.id == id }),
                  let board = try? Position(fen: sample.fen),
                  let move = board.parse(sample.example) else { return nil }
            position = board
            example = move
            previous = nil
            previousMove = nil
            start = board
            history = []
            note = sample.note
            source = "Sample position"
        case let .punish(id, ply):
            guard let item = library.game(withID: id),
                  item.game.moves.indices.contains(ply), item.game.positions[ply].turn == item.side else { return nil }
            let game = item.game
            previous = game.positions[ply]
            previousMove = game.moves[ply]
            position = game.positions[ply + 1]
            start = game.positions[0]
            history = game.moves.prefix(ply + 1)
            // The source move is the player's mistake. An actual reply is optional.
            example = game.moves[ply]
            source = "Opponent’s side · \(item.timeControl)"
            note = game.san.indices.contains(ply + 1) ? "In the game the reply was \(game.san[ply + 1])." : "No reply recorded."
        case let .game(id, ply):
            guard let item = library.game(withID: id),
                  item.game.moves.indices.contains(ply),
                  item.game.positions[ply].turn == item.side else { return nil }
            let game = item.game
            position = game.positions[ply]
            previous = ply > 0 ? game.positions[ply - 1] : nil
            previousMove = ply > 0 ? game.moves[ply - 1] : nil
            start = game.positions[0]
            history = game.moves.prefix(ply)
            example = game.moves[ply]
            source = "vs. \(item.opponent)  ·  \(item.timeControl)"
            if ply + 1 < game.moves.count {
                note = "In the game, your opponent replied \(game.san[ply + 1])."
            } else {
                note = "That was the final move in the game."
            }
        }
    }

    /// Recheck every returned continuation before showing any engine claim.
    public func validate(_ assessment: Assessment, for move: Move) -> Bool {
        Self.validate(assessment, on: position, for: move)
    }

    static func validate(_ assessment: Assessment, on position: Position, for move: Move) -> Bool {
        let best = assessment.bestLine, played = assessment.playedLine
        guard best.first == assessment.best, played.first == move.uci,
              assessment.scores?.valid ?? true, assessment.reviewEvidence?.valid ?? true,
              assessment.comparison?.valid(for: assessment, at: position) ?? true,
              assessment.mateOpportunity.map(position.isMatingLine) ?? true,
              position.hasLegalLine(best), played == best || position.hasLegalLine(played) else { return false }

        // Only legality carries over, for the full sequence at this exact root.
        func legal(_ line: [String]) -> Bool {
            line == best || line == played || position.hasLegalLine(line)
        }
        if let earlier = assessment.replyLine {
            guard assessment.stable, assessment.grade == .miss, earlier.count >= 2,
                  played.starts(with: earlier.prefix(2)), legal(earlier) else { return false }
        }
        if let trace = assessment.tacticalTrace, trace.count > 7 || !legal(trace) { return false }
        return assessment.witness?.valid(move: move, best: assessment.best, legal: legal) ?? true
    }
}

extension Position {
    // Validation needs the same native UCI checks, without converting every
    // returned step into a second array of positions, moves and SAN strings.
    func hasLegalLine(_ line: [String]) -> Bool {
        (try? native.replay(line, uci: true)) != nil
    }
}

public extension Position {
    func isMatingLine(_ line: [String]) -> Bool {
        guard line.count % 2 == 1, let last = replay(line)?.last?.position else { return false }
        return last.inCheck && last.legalMoves.isEmpty
    }

    func replay(_ line: [String]) -> [(position: Position, move: Move, san: String)]? {
        try? native.replay(line, uci: true).map { (Position($0.board), Move($0.move), $0.notation) }
    }

    /// Engine principal variations can contain extra legal moves after a dead
    /// position. Stop the viewer at the first terminal board, retaining the
    /// original evidence and the actual played history for audit.
    func replayForDisplay(_ line: [String]) -> [(position: Position, move: Move, san: String)] {
        guard var history = try? LabLine(start: self), history.ended == nil,
              let steps = replay(line) else { return [] }
        for (index, step) in steps.enumerated() {
            history.append(step.move)
            if history.ended != nil { return Array(steps.prefix(index + 1)) }
        }
        return steps
    }

    /// Used to diversify practice only. This is not a claim about material loss.
    func newlyAttacked(after previous: Position) -> Bool {
        !newTargets(after: previous).isEmpty
    }

    func newTargets(after previous: Position) -> [Int] {
        native.newTargets(after: previous.native)
    }
}
