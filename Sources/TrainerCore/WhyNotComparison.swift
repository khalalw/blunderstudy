import Foundation

/// A post-answer comparison of two specific roots. The lines always start
/// with the original solution and the new choice, even when both are sound.
public struct WhyNotComparison: Sendable {
    public let text: String
    public let bestLine: [String]
    public let playedLine: [String]
    /// A practice preview must never parse the comparison text or disclose
    /// its solution. A line by itself doesn't establish that the move failed.
    public let practiceReply: PracticeReplyEvidence?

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
        let evidence = played.assessment(against: best, practical: true)
        if result.stable, result.grade == .sound {
            practiceReply = .alsoWorks
        } else if result.best == best.move.uci, result.stable, result.scores?.usable == true {
            practiceReply = evidence.practiceReply(at: line, prefix: [], move: played.move)
        } else {
            practiceReply = nil
        }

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

/// Only expose evidence about the submitted branch before solution reveal.
public enum PracticeReplyEvidence: Equatable, Sendable {
    case alsoWorks
    case checkmate(Move)
    case capture(Move)
    case consequence(Move, PuzzleFeedback)
}

extension Assessment {
    mutating func retainReply(from early: Comparison) {
        guard stable, grade == .miss, early.best.root == best, playedLine.count >= 2,
              early.played.moves.starts(with: playedLine.prefix(2)) else { return }
        replyLine = early.played.moves
    }

    public func practiceReply(at turn: LabLine, prefix: [String], move: Move) -> PracticeReplyEvidence? {
        let branch = prefix + [move.uci]
        guard stable, playedLine.starts(with: branch), turn.ended == nil,
              turn.board.legalMoves.contains(move) else { return nil }
        var after = turn
        after.append(move)
        guard after.ended == nil else { return nil }
        if grade == .sound { return .alsoWorks }
        guard grade == .miss, let uci = playedLine.dropFirst(branch.count).first,
              let reply = after.board.parse(uci) else { return nil }
        // Immediate mate is provable on the board even for older saved checks.
        if after.board.san(reply).hasSuffix("#") { return .checkmate(reply) }
        guard let earlier = witness?.played ?? replyLine, earlier.starts(with: branch), scores?.usable != false,
              let variation = VerifiedVariation(history: turn, early: Array(earlier.dropFirst(prefix.count)),
                                                late: Array(playedLine.dropFirst(prefix.count)), played: true),
              variation.reply?.move == reply else { return nil }
        if variation.losesToCapture { return .capture(reply) }
        if let feedback = puzzleFeedback, feedback == .allowsMate ||
            (feedback == .losingReply && variation.reply?.target == nil) {
            return .consequence(reply, feedback)
        }
        return nil
    }
}
