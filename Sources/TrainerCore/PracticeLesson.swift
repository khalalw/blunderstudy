/// Feedback for a revealed decision. The arrows mark the first move and
/// the verified capture in the example, skipping intervening replies.
public struct RevealedTactic: Sendable {
    public let title: String
    public let explanation: String
    public let moves: [Move]
}

/// A short observation for a revealed answer. Never used to grade a move,
/// schedule a review, or infer what the player saw.
public enum PracticeLesson {
    public static func tactic(for attempt: Attempt, decision: Decision,
                              analyses: [String: GameAnalysis]) -> RevealedTactic? {
        guard !Task.isCancelled, decision.exercise == attempt.exercise,
              attempt.hint == nil, attempt.score == .miss, (attempt.puzzle?.run.ply ?? 0) == 0,
              let uci = attempt.uci, attempt.moves == [uci],
              let result = attempt.assessment, result.stable, result.best != uci,
              result.puzzleFeedback != .allowsMate,
              let move = decision.position.parse(uci), decision.validate(result, for: move),
              let history = try? decision.replayLine() else { return nil }
        if let id = attempt.exercise.gameID, let ply = attempt.exercise.sourcePly,
           analyses[id]?.disputed(ply) == true { return nil }

        // The authored example supplies a line, never a grade. Verify its
        // fork and payoff against the actual search before using the note.
        let example = ["d5e7", "g8h8", "e7c8"]
        if case .sample("sample-03") = attempt.exercise, result.best == decision.example.uci,
           result.bestLine.starts(with: example),
           TacticalOpportunity.confirmed(.fork, history: history,
                                         early: result.witness?.best ?? example, late: result.bestLine) != nil,
           let steps = decision.position.replay(example) {
            return RevealedTactic(title: "You missed a fork", explanation: decision.note,
                                  moves: [steps[0].move, steps[2].move])
        }

        let proof = result.witness != nil ? result : decision.savedReview(in: analyses)
        guard let proof, proof.best == result.best, let (skill, tactic) = motif(in: history, proof: proof),
              tactic.capture == 2, proof.bestLine.prefix(3).elementsEqual(result.bestLine.prefix(3)),
              let steps = decision.position.replay(Array(result.bestLine.prefix(3))) else { return nil }
        let payoff = steps[2]
        let piece = TacticalOpportunity.role(steps[1].position.pieces[payoff.move.to])
        return RevealedTactic(title: "You missed a \(skill.rawValue.lowercased())",
                              explanation: "\(tactic.practiceIdea) After \(steps[1].san), \(payoff.san) takes the \(piece).",
                              moves: [steps[0].move, payoff.move])
    }

    /// A solver move and the frame just after it belong to the same turn.
    /// Engine variations illustrate one decision, even during playback.
    public static func turn(in solution: [String]?, step: Int, revealed: Bool) -> Int? {
        guard revealed, step >= 0 else { return nil }
        guard let solution else { return 0 }
        let ply = step / 2 * 2
        return step <= solution.count && solution.indices.contains(ply) ? ply : nil
    }

    public static func idea(for attempt: Attempt, decision: Decision,
                            analyses: [String: GameAnalysis], at turn: Int? = nil,
                            showingSolution: Bool = false) -> String? {
        guard decision.exercise == attempt.exercise, !Task.isCancelled else { return nil }
        if let id = attempt.exercise.gameID, let ply = attempt.exercise.sourcePly,
           analyses[id]?.disputed(ply) == true { return nil }
        let submitted = attempt.puzzle?.run.ply ?? 0
        let ply = turn ?? submitted
        guard ply >= 0, ply.isMultiple(of: 2), ply == 0 || attempt.puzzle != nil else { return nil }
        if case .sample = attempt.exercise, attempt.assessment == nil, ply == 0,
           attempt.hint == nil, let uci = attempt.uci, decision.position.parse(uci) != nil {
            return decision.note
        }
        let board = decision.position
        if let hint = attempt.hint {
            let moves = attempt.puzzle?.run.line ?? [hint]
            guard moves.indices.contains(submitted), moves[submitted] == hint else { return nil }
            return line(from: board, moves: moves, at: ply)
        }
        guard let result = attempt.assessment, result.stable, let grade = result.grade,
              let move = attempt.moves.first.flatMap(board.parse), decision.validate(result, for: move),
              result.playedLine.starts(with: attempt.moves),
              result.bestLine.indices.contains(submitted), result.playedLine.indices.contains(submitted),
              result.bestLine.prefix(submitted).elementsEqual(result.playedLine.prefix(submitted)),
              result.bestLine.indices.contains(ply) else { return nil }

        // A sound alternative gets its own line, including when it ended a
        // combination early. Never borrow the solution's proof for that move.
        if !showingSolution, grade == .sound, result.playedLine[submitted] != result.bestLine[submitted] {
            if let history = try? decision.replayLine(),
               let text = MoveExplanation(history: history, assessment: result, ply: ply, usePlayed: true)?.puzzle {
                return text
            }
            return line(from: board, moves: result.playedLine, at: ply)
        }

        // An instant match need not retain the saved witness. Use it only for
        // that same line and never in place of an exact table result.
        let proof = result.witness != nil || result.exactReview == true ? result : decision.savedReview(in: analyses)
        if let proof, proof.bestLine.starts(with: result.bestLine), let history = try? decision.replayLine() {
            if ply == 0, grade == .sound, let (_, tactic) = motif(in: history, proof: proof) {
                return tactic.practiceIdea
            }
            let remaining = (attempt.puzzle?.run.line.count ?? result.bestLine.count) - ply
            if grade == .sound || attempt.puzzle != nil || attempt.puzzleSet != nil,
               let text = MoveExplanation(history: history, assessment: proof, ply: ply)?.puzzle(through: remaining) {
                return text
            }
        }
        if ply != submitted { return line(from: board, moves: result.bestLine, at: ply) }
        if grade == .miss, let idea = miss(on: board, result: result, at: ply) {
            return idea
        }
        if ply == 0, case .sample = attempt.exercise, result.best == decision.example.uci {
            return decision.note
        }
        if let pair = attempt.pair { return pair.episode.consequence }
        guard grade != .miss || attempt.puzzle != nil else { return nil }
        return line(from: board, moves: result.bestLine, at: ply)
    }

    private static func motif(in history: LabLine, proof: Assessment) -> (Skill, TacticalOpportunity)? {
        for skill in [Skill.fork, .pin, .skewer] {
            if let tactic = TacticalOpportunity.confirmed(skill, history: history, assessment: proof) {
                return (skill, tactic)
            }
        }
        return nil
    }

    /// A published response can branch away from the engine line. In that
    /// case, describe what actually happens in the displayed variation.
    public static func idea(for puzzle: ReferencePuzzle, published: [String]?, at ply: Int,
                            checked: Assessment?) -> String? {
        guard let proof = puzzle.proof.choices.first, proof.stable, proof.grade == .sound,
              !Task.isCancelled, ply.isMultiple(of: 2) else { return nil }
        if let published {
            guard published.indices.contains(ply) else { return nil }
            if proof.bestLine.starts(with: published),
               let explanation = MoveExplanation(history: puzzle.line, assessment: proof, ply: ply),
               let text = explanation.puzzle(through: published.count - ply) {
                return text
            }
            return line(from: puzzle.board, moves: published, at: ply)
        }
        guard ply == 0 else { return nil }
        if let checked {
            guard checked.stable, let grade = checked.grade,
                  let move = checked.playedLine.first.flatMap(puzzle.board.parse),
                  Decision.validate(checked, on: puzzle.board, for: move) else { return nil }
            if grade == .sound, move.uci != proof.best {
                return MoveExplanation(history: puzzle.line, assessment: checked, usePlayed: true)?.puzzle
                    ?? line(from: puzzle.board, moves: checked.playedLine)
            }
            if grade == .miss, checked.best == proof.best, checked.bestLine == proof.bestLine,
               let text = MoveExplanation(history: puzzle.line, assessment: checked)?.puzzle {
                return text
            }
        }
        if puzzle.proof.exact { return proof.detail }
        if let text = MoveExplanation(history: puzzle.line, assessment: proof)?.puzzle { return text }
        if let checked, checked.grade == .miss, checked.best == proof.best,
           let text = miss(on: puzzle.board, result: checked, at: ply) { return text }
        return line(from: puzzle.board, moves: proof.bestLine) ?? puzzle.explanation
    }

    /// Only after a stable comparison and legal replay. Start at the
    /// submitted turn, never at an earlier success in a combination.
    private static func miss(on root: Position, result: Assessment, at ply: Int) -> String? {
        let played = root.replayForDisplay(result.playedLine)
        let best = root.replayForDisplay(result.bestLine)
        guard ply.isMultiple(of: 2), played.indices.contains(ply), best.indices.contains(ply),
              played[ply].move != best[ply].move else { return nil }
        let move = played[ply].san
        let decision = ply == 0 ? root : played[ply - 1].position
        let confirmedReply = played.indices.contains(ply + 1) &&
            result.witness?.played.starts(with: result.playedLine.prefix(ply + 2)) != false
        if confirmedReply {
            let reply = played[ply + 1].san
            if reply.hasSuffix("#") { return "After \(move), \(reply) is checkmate." }
            // Only the first reply describes the threat. Later moves may vary.
            if result.puzzleFeedback == .allowsMate {
                return "\(move) allows forced mate starting with \(reply)."
            }
        }
        if best[ply].san.hasSuffix("#") { return "You missed checkmate with \(best[ply].san)." }

        // Only cite the first three plies from this decision. Keep the
        // entire continuation available to rule out later recaptures.
        func confirmedEvent(_ moves: [String]?, at index: Int, matching eventText: String) -> Bool {
            guard let moves else { return true }
            let steps = root.replayForDisplay(moves)
            return steps.indices.contains(index) && event(in: steps, at: index, decision: decision) == eventText
        }
        if confirmedReply, let event = event(in: played, at: ply + 1, decision: decision),
           confirmedEvent(result.witness?.played, at: ply + 1, matching: event) {
            if result.witness != nil,
               let lesson = AttackLesson(position: decision, line: Array(result.playedLine.dropFirst(ply))),
               lesson.kind != .unknown {
                return lesson.detail
            }
            return best.dropFirst(ply + 1).first?.move != played[ply + 1].move
                ? "\(move) allows \(event)."
                : "In the line after \(move), your opponent can play \(event)."
        }
        for i in [ply, ply + 2] where best.indices.contains(i) {
            if result.witness?.best.starts(with: result.bestLine.prefix(i + 1)) != false,
               let event = event(in: best, at: i, decision: decision),
               confirmedEvent(result.witness?.best, at: i, matching: event) {
                return i == ply ? "You missed \(event)."
                    : "You missed \(best[ply].san), setting up \(event) in this line."
            }
        }
        guard confirmedReply else { return nil }
        return "After \(move), your opponent’s best reply is \(played[ply + 1].san)."
    }

    private static func event(in line: [(position: Position, move: Move, san: String)],
                              at index: Int, decision: Position) -> String? {
        let (_, move, san) = line[index]
        let before = index == 0 ? decision : line[index - 1].position
        if san.hasSuffix("#") { return "\(san), which delivers checkmate" }
        let check = san.hasSuffix("+")
        let suffix = check ? " with check" : ""
        if let promotion = move.promotion {
            return "\(san), which promotes to a \(TacticalOpportunity.role(promotion))\(suffix)"
        }
        if before.captures(move) {
            // A recapture may only recover material the player just took.
            // Check legal trades on this square even if the PV stops early,
            // and reject a refund elsewhere in the saved continuation.
            let side = before.turn
            let balance = before.balance(for: side)
            let baseline = max(balance, decision.balance(for: side))
            guard before.winsExchange(move, minimum: UInt8(clamping: baseline - balance + 1)),
                  line[index...].allSatisfy({ $0.position.balance(for: side) > baseline }) else { return nil }
            return "\(san), which takes the \(TacticalOpportunity.role(before.pieces[move.to]))\(suffix)"
        }
        return check ? "\(san), which gives check" : nil
    }

    /// Legal, observable events only, including in a published line without
    /// an independent evaluation. Never describe an example as forced mate.
    public static func line(from root: Position, moves: [String], at ply: Int = 0) -> String? {
        guard ply.isMultiple(of: 2), moves.indices.contains(ply), !Task.isCancelled else { return nil }
        let frames = root.replayForDisplay(moves)
        guard frames.count == moves.count, let last = frames.last else { return nil }
        let first = frames[ply]
        let before = ply == 0 ? root : frames[ply - 1].position
        if last.san.hasSuffix("#"), frames.count % 2 == 1 {
            return ply + 1 == frames.count ? "\(first.san) is checkmate."
                : "In this line, \(first.san) sets up mate with \(last.san)."
        }
        if let promotion = first.move.promotion {
            return "\(first.san) promotes the pawn to a \(TacticalOpportunity.role(promotion))."
        }
        if first.position.inCheck, first.position.legalMoves.count == 1, frames.indices.contains(ply + 1) {
            return "\(first.san) leaves only one legal reply, \(frames[ply + 1].san)."
        }
        if before.captures(first.move) {
            let target = TacticalOpportunity.role(before.pieces[first.move.to])
            return "\(first.san) takes the \(target)" + (first.position.inCheck ? " with check." : ".")
        }
        if frames.indices.contains(ply + 2), frames[ply + 1].position.captures(frames[ply + 2].move) {
            let reply = frames[ply + 1], follow = frames[ply + 2]
            let target = TacticalOpportunity.role(reply.position.pieces[follow.move.to])
            return "After \(first.san) \(reply.san), \(follow.san) takes the \(target)."
        }
        if first.position.inCheck { return "\(first.san) gives check." }
        if before.inCheck { return "\(first.san) gets the king out of check." }
        return nil
    }
}
