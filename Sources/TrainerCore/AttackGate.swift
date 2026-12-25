extension MaterialProbe {
    /// A quiet move can create a loss by removing the only legal recapture.
    /// Never put these moves in the existing-threat or grading trials.
    private var defenderDepartures: [Move: Set<Move>] {
        guard minimumGain == 2, !incompleteExchange, neglect == nil,
              !board.needsTables, !board.inCheck, board.legalMoves.count > 1,
              targets.count == 1, let target = targets.first,
              let passed = board.afterPass else { return [:] }
        let captures = passed.legalMoves.filter { $0.to == target }
        guard captures.allSatisfy({ passed.exchangeResult($0, minimum: 2) == .disproved }) else { return [:] }
        var departures = [Move: Set<Move>]()
        for capture in captures {
            let replies = passed.playing(capture).legalMoves.filter { $0.to == target }
            guard replies.count == 1, let recapture = replies.first else { continue }
            // Kings and queens can be sole defenders. Exclude castling because
            // it moves a second piece and can even displace the target.
            for move in board.legalMoves where move.from == recapture.from {
                guard !board.captures(move), move.promotion == nil,
                      board.pieces[move.from].uppercased() != "K" || abs(move.from - move.to) != 2 else { continue }
                let after = board.playing(move)
                guard !after.inCheck, !after.attacked(move.to, by: after.turn),
                      after.legalMoves.contains(capture),
                      after.exchangeResult(capture, minimum: 2) == .proved,
                      !after.playing(capture).legalMoves.contains(where: { $0.to == target }) else { continue }
                departures[move, default: []].insert(capture)
            }
        }
        return departures
    }

    func hasAbandonedDefenderExample() -> Bool {
        !defenderDepartures.isEmpty
    }

    /// One ordinary matched trial. A one-sided material estimate alone cannot
    /// show that moving the defender worsens the expected result.
    func abandonedDefenderExample(initialFEN: String, prefix: [String],
                                  search: (Move, Bool) async throws -> MaterialSearch) async throws -> MaterialExample? {
        try Task.checkCancellation()
        guard let history = try? LabLine(initialFEN: initialFEN, prefix: prefix),
              history.board == board, history.supportsEstimate else { return nil }
        let departures = defenderDepartures
        let moves = departures.keys.sorted { $0.uci < $1.uci }
        let attacks = departures.values.flatMap { $0 }
        guard let move = board.rankQuietMoves(moves, attacks: attacks, minimumGain: 2).first?.move else { return nil }
        let trial: MaterialSearch
        do {
            try Task.checkCancellation()
            trial = try await search(move, false)
            try Task.checkCancellation()
        } catch EngineProbe.Failure.timedOut {
            try Task.checkCancellation()
            return nil
        }

        let result = trial.assessment
        guard result.stable, trial.decisiveLoss, !trial.adverseMate, trial.matingLine == nil,
              result.playedLine.first == move.uci,
              result.playedLine.prefix(2).elementsEqual(trial.earlierPlayed.prefix(2)),
              trial.earlierBest.first == result.best, result.bestLine.first == result.best else { return nil }
        let earlier = MaterialExample(neglect: trial.earlierPlayed, defense: trial.earlierBest)
        let later = MaterialExample(neglect: result.playedLine, defense: result.bestLine)
        guard validAbandonedDefenderExample(earlier, history: history),
              validAbandonedDefenderExample(later, history: history) else { return nil }
        return later
    }

    /// Recheck the saved example offline, including the negative exchange
    /// before departure and the exact same profitable capture afterwards.
    func validAbandonedDefenderExample(_ example: MaterialExample, history: LabLine) -> Bool {
        guard history.board == board, let previous = history.boards.dropLast().last,
              board.newTargets(after: previous) == targets, let target = targets.first,
              example.neglect.count >= 6, example.defense.count >= 6,
              let move = board.parse(example.neglect[0]),
              let capture = board.playing(move).parse(example.neglect[1]),
              defenderDepartures[move]?.contains(capture) == true,
              example.defense.first != move.uci,
              history.supportsProof(example.neglect, defense: false, revision: revision),
              history.supportsProof(example.defense, defense: true, revision: revision),
              lossSurvivesRecaptures(example.neglect),
              defenseProblem(example.defense, target: target, preview: true) == nil else { return false }
        return true
    }
}
