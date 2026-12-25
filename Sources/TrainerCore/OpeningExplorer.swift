import Foundation

/// A link always retains the ply in the original game, including after transpositions.
public struct GameMoment: Identifiable, Sendable {
    public let item: LibraryGame
    public let ply: Int
    public var id: Exercise { .game(item.id, ply) }
    public var san: String { item.game.san[ply] }
    public var position: Position { item.game.positions[ply] }
    public var ours: Bool { position.turn == item.side }

    public func grade(in analyses: [String: GameAnalysis]) -> Assessment.Grade? {
        guard let job = analyses[item.id], job.gameID == item.id, !job.disputed(ply) else { return nil }
        if let ending = job.ending(at: ply), let goal = ending.before?.labOutcome,
           let after = ending.played?.labOutcome {
            guard goal != .loss else { return nil }
            return after.opposite.preserves(goal) ? .sound : .miss
        }
        if let mixed = job.mixed?[ply], mixed.qualified?.exact == true { return mixed.original }
        if job.episode(at: ply)?.exact == true { return .miss }
        return job.results[ply]?.assessment.trainingGrade
    }
}

public struct OpeningBranch: Identifiable, Sendable {
    public let move: Move
    public let games: [GameMoment]
    public let wins: Int
    public let draws: Int
    public let checked: Int
    public let sound: Int
    public let misses: Int
    public var losses: Int { games.count - wins - draws }
    public var id: Move { move }
    public var san: String { games.first?.san ?? move.uci }

    init(move: Move, games: [GameMoment], analyses: [String: GameAnalysis]) {
        self.move = move
        self.games = games
        wins = games.filter { $0.item.game.tags["Result"] == ($0.item.side == .white ? "1-0" : "0-1") }.count
        draws = games.filter { $0.item.game.tags["Result"] == "1/2-1/2" }.count
        checked = games.filter { analyses[$0.item.id]?.results[$0.ply] != nil }.count
        let grades = games.compactMap { $0.grade(in: analyses) }
        sound = grades.filter { $0 == .sound }.count
        misses = grades.filter { $0 == .miss }.count
    }
}

public struct OpeningExplorer: Sendable {
    public let position: Position
    public let notation: [String]
    public let openingName: String?
    public private(set) var includesLocalOnly = false
    public let branches: [OpeningBranch]
    public let reached: Int
    public let ended: Int

    public init(games: [LibraryGame], analyses: [String: GameAnalysis], pool: MaterialPool,
                side: BoardPerspective, days: Int?, path: [Move], now: Date = .now) {
        var board = Position()
        var labels = [String]()
        var name: String?
        for move in path {
            guard board.legalMoves.contains(move) else { break }
            labels.append(board.san(move))
            board = board.playing(move)
            // Only the path on screen, never a continuation from a matching game.
            name = OpeningNames.byPosition[board.referenceKey] ?? name
        }
        openingName = name
        position = board
        notation = labels
        let key = board.practiceKey
        var seen = Set<String>()
        var continuations = [Move: [GameMoment]]()
        var terminal = 0
        for item in games where item.side == side && MaterialPool(item) == pool {
            if Task.isCancelled { break }
            let game = item.game
            guard game.positions.first == Position(), !seen.contains(game.id) else { continue }
            if let end = game.playedAt {
                guard end <= now, days.map({ now.timeIntervalSince(end) <= Double($0) * 86400 }) ?? true else { continue }
            } else if days != nil { continue }
            // Prefer the actual path on a repetition. Otherwise take the first matching board.
            let exact = labels.count == path.count && game.moves.starts(with: path)
            let match = exact ? path.count : game.positions.firstIndex {
                $0.turn == board.turn && $0.pieces == board.pieces && $0.practiceKey == key
            }
            guard let ply = match else { continue }
            seen.insert(game.id)
            if item.requiresLocalAnalysis { includesLocalOnly = true }
            guard ply < game.moves.count else { terminal += 1; continue }
            continuations[game.moves[ply], default: []].append(GameMoment(item: item, ply: ply))
        }
        reached = seen.count
        ended = terminal
        branches = continuations.map { move, rows in
            OpeningBranch(move: move, games: rows.sorted {
                ($0.item.game.playedAt ?? $0.item.imported) > ($1.item.game.playedAt ?? $1.item.imported)
            }, analyses: analyses)
        }.sorted { (-$0.games.count, $0.san) < (-$1.games.count, $1.san) }
    }
}
