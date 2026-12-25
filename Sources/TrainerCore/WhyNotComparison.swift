import Foundation

/// A post-answer comparison of two specific roots. The lines always start
/// with the original solution and the new choice, even when both are sound.
public struct WhyNotComparison: Sendable {
    public let text: String
    public let bestLine: [String]
    public let playedLine: [String]

    static func search(_ executable: URL, line: LabLine, move: Move, best: Move,
                       worker: EngineWorker) async throws -> Self {
        let legal = line.board.legalMoves
        guard line.ended == nil, move != best, legal.contains(move), legal.contains(best) else {
            throw EngineProbe.Failure.invalidRequest
        }
        // Run normal candidate discovery too. Two poor moves can look
        // equivalent in isolation. Never consult a table or a grading cache.
        let trials = try await MixedSearch.trials(executable, line: line, worker: worker,
                                                  grading: [best, move], stockfishOnly: true)
        guard let reference = trials.first(where: { $0.move == best }),
              let alternative = trials.first(where: { $0.move == move }) else {
            throw EngineProbe.Failure.invalidResponse
        }
        return try Self(line: line, best: reference, played: alternative, trials: trials)
    }

    init(line: LabLine, best: MixedTrial, played: MixedTrial, trials: [MixedTrial]? = nil) throws {
        let result = try MixedSearch.compare(trials ?? [best, played], reference: best.move,
                                             move: played.move, reviewing: true)
        let start = line.moves.count
        let reference = try Self.continuation(best.late, after: line, move: best.move)
        let alternative = try Self.continuation(played.late, after: line, move: played.move)
        bestLine = reference.moves.dropFirst(start).map(\.uci)
        playedLine = alternative.moves.dropFirst(start).map(\.uci)

        let move = alternative.notation(start)
        if result.grade == .sound {
            text = "\(move) also works."
            return
        }
        guard playedLine.count > 1 || alternative.ended == .draw else {
            throw EngineProbe.Failure.invalidResponse
        }
        let solution = reference.notation(start)
        guard result.best == best.move.uci, result.stable, result.scores?.usable == true else {
            text = "Stockfish couldn’t confirm the solution. Step through both lines to compare."
            return
        }
        if playedLine.count == 1, alternative.ended == .draw {
            text = "\(move) ends the game in a draw."
            return
        }
        // compare() grades against unrestricted candidates. Only after that
        // check succeeds may the selected pair supply the explanation.
        let evidence = played.assessment(against: best, practical: true)
        let facts = MoveExplanation(history: line, assessment: evidence)
        try Task.checkCancellation()
        text = facts?.comparison ?? "Stockfish prefers \(solution). Step through both lines to see the difference."
    }

    private static func continuation(_ pv: SearchLine, after line: LabLine, move: Move) throws -> LabLine {
        guard pv.moves.first == move.uci, let steps = line.board.replay(pv.moves) else {
            throw EngineProbe.Failure.invalidResponse
        }
        var history = line
        for step in steps {
            if history.ended != nil { break }
            history.append(step.move)
        }
        return history
    }
}
