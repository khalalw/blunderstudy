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
        func mates(_ line: LabLine) -> Bool {
            line.ended == .loss && line.board.turn != line.boards[start].turn
        }

        if result.puzzleFeedback == .allowsMate {
            let reply = alternative.notation(start + 1)
            text = reply.hasSuffix("#") ? "\(move) allows \(reply)." : "\(move) allows forced mate starting with \(reply)."
        } else if bestLine.count <= 9, mates(reference), !mates(alternative), (played.late.mate ?? 0) <= 0 {
            text = bestLine.count == 1
                ? "\(solution) is checkmate. \(move) isn't."
                : "\(solution) leads to mate. \(move) doesn't."
        } else if let totals = Self.material(reference, alternative, from: start),
                  try Self.material(Self.continuation(best.early, after: line, move: best.move),
                                    Self.continuation(played.early, after: line, move: played.move), from: start) != nil {
            let first = Self.describe(totals.played)
            let second = Self.describe(totals.best, units: totals.played == 0)
            text = "\(move) comes out \(first). \(solution) comes out \(second)."
        } else if playedLine.count == 1, alternative.ended == .draw {
            text = "\(move) ends the game in a draw."
        } else if result.best != best.move.uci {
            // The unrestricted search can find a third move ahead of both.
            text = "Stockfish couldn’t confirm the solution. Step through both lines to compare."
        } else {
            text = "Stockfish prefers \(solution). Step through both lines to see the difference."
        }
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

    // Both searches must show a lead throughout the window. Quote the
    // smallest gap in the displayed lines, measuring both at that same ply.
    private static func material(_ best: LabLine, _ played: LabLine, from start: Int) -> (best: Int, played: Int)? {
        guard min(best.moves.count, played.moves.count) >= start + 8 else { return nil }
        let root = best.boards[start]
        let initial = root.balance(for: root.turn)
        var smallest = Int.max
        var totals: (Int, Int)?
        for ply in (start + 4)...(start + 8) {
            let b = best.boards[ply].balance(for: root.turn)
            let p = played.boards[ply].balance(for: root.turn)
            guard b > p else { return nil }
            if b - p < smallest {
                smallest = b - p
                totals = (b - initial, p - initial)
            }
        }
        return totals
    }

    private static func describe(_ value: Int, units: Bool = true) -> String {
        guard value != 0 else { return "even" }
        let points = units ? (abs(value) == 1 ? " point" : " points") : ""
        return "\(abs(value))\(points) \(value > 0 ? "up" : "down")"
    }
}
