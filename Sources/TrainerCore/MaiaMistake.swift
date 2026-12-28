#if os(macOS)
import Foundation

extension GameAnalysis {
    var maiaSolutions: [Int: String] {
        var solutions = [Int: String]()
        for (ply, review) in results where grade(at: ply) == .miss {
            solutions[ply] = review.assessment.best
        }
        return solutions
    }
}

/// One human-side decision from the completed game, never a practice submission.
struct MaiaMistake: Sendable {
    let moment: GameMoment
    let best: String

    var level: Int { Self.level(for: moment.item) }

    static func level(for item: LibraryGame) -> Int {
        let key = item.side == .white ? "WhiteElo" : "BlackElo"
        guard let raw = item.game.tags[key], let value = Int(raw), value > 0 else { return 1500 }
        return min(2400, max(600, item.game.lichessEquivalent(of: value)))
    }

    // Maia sees eight boards. Never send the played move or continuation.
    func history() throws -> LabLine {
        let start = max(0, moment.ply - 7)
        let game = moment.item.game
        return try LabLine(start: game.positions[start], moves: Array(game.moves[start..<moment.ply]))
    }

    static func confirmed(in games: [LibraryGame], analyses: [String: GameAnalysis]) -> [Self] {
        var result = [Self]()
        for item in games {
            if Task.isCancelled { break }
            guard let job = analyses[item.id], job.gameID == item.id else { continue }
            let solutions = job.maiaSolutions
            for ply in solutions.keys.sorted() {
                let moment = GameMoment(item: item, ply: ply)
                guard item.game.moves.indices.contains(ply), moment.ours,
                      let best = solutions[ply], best != item.game.moves[ply].uci,
                      moment.position.parse(best) != nil else { continue }
                result.append(Self(moment: moment, best: best))
            }
        }
        return result
    }

    func score(using ranker: MaiaRanker) async throws -> MaiaScore {
        let moves = try await ranker.moves(at: history(), level: level)
        guard let first = moves.first else { throw MaiaOpponent.Failure.invalidResponse }
        return MaiaScore(best: best, first: first, rank: moves.firstIndex(of: best).map { $0 + 1 })
    }
}

#endif

struct MaiaScore: Codable, Equatable, Sendable {
    let best: String
    let first: String
    // nil means the solution fell outside the returned top 20. An unscored
    // position has no MaiaScore at all.
    let rank: Int?

    func alternative(to solution: Move, in decision: Decision, excluding submitted: [String?]) -> Move? {
        guard solution.uci == best, first != best, first != decision.example.uci,
              !submitted.contains(first) else { return nil }
        return decision.position.parse(first)
    }

    var priority: Int {
        switch rank ?? 21 {
        case 1...3: 0
        case 4...8: 1
        default: 2
        }
    }
}

extension Library {
    var availableMaiaScores: [Exercise: MaiaScore] {
        #if os(macOS)
        if !maiaScores.isEmpty, MaiaOpponent.installed { return maiaScores }
        #endif
        return [:]
    }

    /// Called only on opening a revealed comparison. A later step in a
    /// combination does not inherit the prediction at the root.
    public func commonChoice(for exercise: Exercise, at line: LabLine, best: Move,
                             excluding submitted: [String?]) -> Move? {
        guard case let .game(id, ply) = exercise, line.moves.count == ply,
              let item = gamesByID[id], let decision = Decision(exercise, library: gamesByID),
              decision.position == line.board, decision.prefix == line.moves.map(\.uci),
              GameMoment(item: item, ply: ply).grade(in: analyses) == .miss,
              analyses[id]?.results[ply]?.assessment.best == best.uci else { return nil }
        return availableMaiaScores[exercise]?.alternative(to: best, in: decision, excluding: submitted)
    }
}
