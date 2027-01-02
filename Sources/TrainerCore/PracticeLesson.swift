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

    /// Even a retry with no saved analysis can show a legal mate in one.
    /// Prefer the reply on the board when there are several ways to mate.
    package static func allowedMate(from board: Position, moves: [String], at ply: Int) -> String? {
        guard !Task.isCancelled, ply.isMultiple(of: 2), moves.indices.contains(ply) else { return nil }
        let played = board.replayForDisplay(moves)
        guard played.indices.contains(ply) else { return nil }
        let step = played[ply]
        let mate: String? = if played.indices.contains(ply + 1), played[ply + 1].san.hasSuffix("#") {
            played[ply + 1].san
        } else {
            step.position.native.firstMate?.notation
        }
        guard let mate else { return nil }
        return "After \(step.san), \(mate) is checkmate."
    }

    /// Longer mates need a verified comparison. Only name a reply agreed
    /// upon by the searches, even when the displayed branch is the solution.
    private static func allowedMate(from board: Position, result: Assessment, at ply: Int) -> String? {
        if let mate = allowedMate(from: board, moves: result.playedLine, at: ply) { return mate }
        guard !Task.isCancelled, result.puzzleFeedback == .allowsMate else { return nil }
        let played = board.replayForDisplay(result.playedLine)
        guard played.indices.contains(ply + 1), let earlier = result.witness?.played ?? result.replyLine,
              earlier.starts(with: result.playedLine.prefix(ply + 2)) else {
            return "Your opponent can force checkmate."
        }
        return "\(played[ply].san) allows forced mate starting with \(played[ply + 1].san)."
    }

    /// Lead with the consequence, then describe just the solution move.
    /// Never use a saved tactic from a different continuation.
    package static func mateLesson(_ mate: String, from board: Position, solution: [String], at ply: Int,
                                   history: LabLine? = nil, proof: Assessment? = nil) -> String {
        guard !Task.isCancelled, solution.indices.contains(ply), let frames = board.replay(solution),
              frames[ply].position.native.firstMate == nil else { return mate }
        let idea: String?
        if let proof, proof.bestLine.starts(with: solution), let history, history.board == board,
           let facts = MoveExplanation(history: history, assessment: proof, ply: ply) {
            idea = reason(facts, through: 1)
        } else {
            idea = line(from: board, moves: Array(solution.prefix(ply + 1)), at: ply, history: history)
        }
        return [mate, idea].compactMap { $0 }.joined(separator: " ")
    }

    public static func idea(for attempt: Attempt, decision: Decision,
                            analyses: [String: GameAnalysis], at turn: Int? = nil,
                            showingSolution: Bool = false, concise: Bool = false) -> String? {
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
        func lesson(_ moves: [String]) -> String? {
            let history = decision.prefix.count + ply < 20 ? try? decision.replayLine() : nil
            return line(from: board, moves: moves, at: ply, history: history)
        }
        if let hint = attempt.hint {
            let moves = attempt.puzzle?.run.line ?? [hint]
            guard moves.indices.contains(submitted), moves[submitted] == hint else { return nil }
            return lesson(moves)
        }
        guard let result = attempt.assessment, result.stable, let grade = attempt.score,
              let move = attempt.moves.first.flatMap(board.parse), decision.validate(result, for: move),
              result.playedLine.starts(with: attempt.moves),
              result.bestLine.indices.contains(submitted), result.playedLine.indices.contains(submitted),
              result.bestLine.prefix(submitted).elementsEqual(result.playedLine.prefix(submitted)),
              result.bestLine.indices.contains(ply) else { return nil }

        let mate = grade == .miss && ply == submitted && result.playedLine[ply] != result.bestLine[ply]
            ? allowedMate(from: board, result: result, at: ply) : nil
        if !concise, let mate { return mate }

        if result.exactReview == true || attempt.pair?.episode.exact == true || attempt.mixed?.proof.exact == true {
            if let mate { return mate }
            let branch = showingSolution ? result.bestLine : result.playedLine
            guard branch.indices.contains(ply), let steps = board.replay(branch) else { return nil }
            let step = MoveComment(before: ply == 0 ? board : steps[ply - 1].position,
                                   move: steps[ply].move, after: steps[ply].position,
                                   positiveOnly: showingSolution || grade == .sound)
            guard let observation = step.exactObservation.map(step.captureLead) else { return result.detail }
            if result.exactReview == true, !result.detail.isEmpty {
                return "\(result.detail) \(observation)"
            }
            return observation
        }

        // A sound alternative gets its own line, including when it ended a
        // combination early. Never borrow the solution's proof for that move.
        if !showingSolution, grade == .sound, result.playedLine[submitted] != result.bestLine[submitted] {
            let branch = attempt.puzzle == nil ? result.playedLine : attempt.moves
            guard branch.indices.contains(ply) else { return nil }
            if let history = try? decision.replayLine(),
               let facts = MoveExplanation(history: history, assessment: result, ply: ply, usePlayed: true),
               let text = reason(facts, through: branch.count - ply) {
                return text
            }
            return lesson(branch)
        }

        // An instant match need not retain the saved witness. Use it only for
        // that same line and never in place of an exact table result.
        let solution = attempt.puzzle?.run.line ?? result.bestLine
        guard solution.indices.contains(ply), result.bestLine.starts(with: solution) else { return mate }
        let saved = result.exactReview == true ? nil : decision.savedReview(in: analyses)
        let proof = result.witness != nil ? result : saved
        if let mate {
            return mateLesson(mate, from: board, solution: solution, at: ply,
                              history: try? decision.replayLine(), proof: proof)
        }
        if grade == .sound || showingSolution,
           let proof, proof.bestLine.starts(with: solution), let history = try? decision.replayLine(),
           let facts = MoveExplanation(history: history, assessment: proof, ply: ply) {
            let idea = reason(facts, through: solution.count - ply, afterMiss: !concise && grade == .miss && submitted == ply)
            let includeGame = !concise || (grade == .sound && move != decision.example)
            if includeGame, ply == 0, let saved,
               matchesGameMistake(decision, solution: solution, saved: saved, analyses: analyses),
               let original = result.witness == nil ? facts : MoveExplanation(history: history, assessment: saved) {
                return gameContext(original, idea: idea, solution: solution)
            }
            if showingSolution, grade == .miss, ply == submitted, proof.playedLine == result.playedLine,
               let lesson = consequence(facts, idea: idea, inGame: false, concise: concise) {
                return lesson
            }
            if let idea { return idea }
        }
        if ply != submitted || showingSolution { return lesson(solution) }
        if grade == .miss, let history = try? decision.replayLine(),
           let idea = miss(in: history, result: result, at: ply, published: attempt.puzzle?.run.line) {
            return idea
        }
        if ply == 0, case .sample = attempt.exercise, result.best == decision.example.uci {
            return decision.note
        }
        if let pair = attempt.pair { return pair.episode.consequence }
        guard grade != .miss || attempt.puzzle != nil else { return nil }
        return lesson(solution)
    }

    private static func matchesGameMistake(_ decision: Decision, solution: [String], saved: Assessment,
                                           analyses: [String: GameAnalysis]) -> Bool {
        guard case let .game(id, index) = decision.exercise, let job = analyses[id],
              job.grade(at: index) == .miss, !job.hasEnding(at: index),
              job.mixed?[index]?.qualified?.exact != true, job.episode(at: index)?.exact != true else { return false }
        return saved.bestLine.starts(with: solution) && saved.playedLine.first == decision.example.uci
    }

    /// A matched retry can use the original game's verified context even
    /// though the saved attempt still records the first practice answer.
    package static func solvedRetry(decision: Decision, solution: [String],
                                    analyses: [String: GameAnalysis]) -> String? {
        guard !Task.isCancelled, let move = solution.first, move != decision.example.uci,
              let saved = decision.savedReview(in: analyses),
              matchesGameMistake(decision, solution: solution, saved: saved, analyses: analyses),
              let history = try? decision.replayLine(),
              let original = MoveExplanation(history: history, assessment: saved) else { return nil }
        return gameContext(original, idea: reason(original, through: solution.count), solution: solution)
    }

    /// Blind retry has no persisted attempt. The played branch can be a
    /// different sound move and must never inherit the original game's loss.
    public static func reportRetry(decision: Decision, solution: Assessment,
                                   analyses: [String: GameAnalysis], answer: Assessment? = nil) -> String? {
        guard !Task.isCancelled, case let .game(id, ply) = decision.exercise,
              let job = analyses[id], decision.reportRetry(in: job) == solution,
              let history = try? decision.replayLine() else { return nil }
        if let answer {
            guard answer.stable, let grade = answer.grade,
                  let move = answer.playedLine.first.flatMap(decision.position.parse),
                  decision.validate(answer, for: move) else { return nil }
            if grade == .miss {
                if answer.exactReview == true || job.hasEnding(at: ply) { return answer.detail }
                return miss(in: history, result: answer, at: 0) ?? answer.detail
            }
            if let branch = MoveExplanation(history: history, assessment: answer, usePlayed: true),
               let reason = reason(branch, through: answer.playedLine.count) { return reason }
            return line(from: decision.position, moves: answer.playedLine, history: history)
        }
        if !job.hasEnding(at: ply), let facts = MoveExplanation(history: history, assessment: solution,
                                                               reviewingMistake: job.grade(at: ply) == .miss) {
            let idea = reason(facts, through: solution.bestLine.count)
            if job.grade(at: ply) == .miss {
                return gameContext(facts, idea: idea, solution: solution.bestLine)
            }
            if let idea { return idea }
        }
        return line(from: decision.position, moves: solution.bestLine, history: history)
    }

    private static func gameContext(_ facts: MoveExplanation, idea: String?, solution: [String]) -> String? {
        if let text = consequence(facts, idea: idea, inGame: true) { return text }
        guard let tried = facts.played else { return idea }
        let reason = idea ?? line(from: facts.root, moves: solution, history: facts.history)
        let original = "In your game, you played \(tried.first.san)"
        if let reply = tried.reply, reply.position.inCheck,
           !facts.best.first.position.legalMoves.contains(reply.move) {
            return [reason, "\(original), allowing \(reply.san)."].compactMap { $0 }.joined(separator: " ")
        }
        return [reason, "\(original)."].compactMap { $0 }.joined(separator: " ")
    }

    /// Cite a possibility from the saved searches, never a claim that
    /// the opponent played the reply or that a temporary gain survived.
    private static func consequence(_ facts: MoveExplanation, idea: String?, inGame: Bool,
                                    concise: Bool = false) -> String? {
        guard let tried = facts.played, let reply = tried.reply else { return nil }
        let source = inGame ? "In your game, you played" : "You played"
        let start = "\(source) \(tried.first.san), allowing \(reply.san)"
        let best = facts.best.first
        if facts.allowsMate, reply.san.hasSuffix("#"),
           best.position.native.firstMate == nil {
            let reason = idea ?? "\(best.san) avoids immediate checkmate."
            if concise { return "After \(tried.first.san), \(reply.san) is checkmate. \(reason)" }
            return "\(reason) \(start)."
        }
        if facts.allowsMate, facts.forcedMate {
            if concise {
                let mate = "\(tried.first.san) allows forced mate starting with \(reply.san)."
                return [mate, idea].compactMap { $0 }.joined(separator: " ")
            }
            if let idea { return "\(idea) \(source) \(tried.first.san), allowing forced mate starting with \(reply.san)." }
        }
        if let fork = facts.allowedFork {
            if concise {
                let reason = fork.escape ?? idea ?? "After \(best.san), neither analyzed line continues with the \(reply.san) fork."
                return "\(reason) \(fork.reason)"
            }
            let context = inGame ? "In your game, " : ""
            return [context + fork.reason, fork.escape ?? idea].compactMap { $0 }.joined(separator: " ")
        }
        if let exposure = facts.exposedKing {
            let reason = idea ?? "\(best.san) keeps the pawn on \(squareName(tried.first.move.from))."
            let context = inGame ? "In your game, " : ""
            return "\(reason) \(context)\(exposure)"
        }
        guard facts.materialEdge, tried.losesToCapture, let square = reply.target,
              !best.position.legalMoves.contains(reply.move) else { return nil }
        let victim = TacticalOpportunity.role(tried.first.position.pieces[square])
        let reason = idea ?? "\(best.san) prevents \(reply.san)."
        return "\(reason) \(start) to take your \(victim)."
    }

    private static func motif(in history: LabLine, proof: Assessment) -> (Skill, TacticalOpportunity)? {
        for skill in [Skill.fork, .pin, .skewer] {
            if let tactic = TacticalOpportunity.confirmed(skill, history: history, assessment: proof) {
                return (skill, tactic)
            }
        }
        return nil
    }

    /// The same evidence as review, limited to the selected solver turn.
    /// A reminder is for the missed turn only. A line that already shows
    /// the reply and payoff needs no restatement of the pattern.
    static func reason(_ facts: MoveExplanation, through visible: Int, afterMiss: Bool = false) -> String? {
        let step = facts.best.first
        let note = MoveComment(before: facts.root, move: step.move, after: step.position)
        guard visible > 0, !Task.isCancelled else { return nil }
        guard let detail = note.winningIdea(facts, through: visible) ?? facts.puzzle(through: visible) else {
            // An attacker that can be taken may rule out naming a pin or
            // skewer. The capture in the revealed example still happened.
            if visible >= 3, let (_, tactic) = facts.shape, tactic.capture == 2 {
                let capture = facts.root.captures(step.move)
                let stop = capture ? nil : note.preventsMate
                if let finish = facts.immediatePayoff(tactic, includingFirst: !capture && stop == nil) {
                    if let stop { return "\(stop) \(finish)" }
                    return note.captureLead(finish)
                }
            }
            let shown = facts.best.late.steps.prefix(visible).map { $0.move.uci }
            return line(from: facts.root, moves: shown, at: 0, history: facts.history, proof: facts.best)
        }
        let idea = note.captureLead(detail)
        guard afterMiss, !idea.contains(". "), !facts.best.mates(forMover: true),
              let (skill, tactic) = facts.reviewShape, tactic.capture < visible else { return idea }
        switch skill {
        case .fork: return idea + " Check whether either target can take the attacker."
        case .pin: return idea + " Check whether the pinned piece can take the attacker."
        case .skewer: return idea + " Check whether the front piece can move with check."
        default: return idea
        }
    }

    /// A published response can branch away from the engine line. In that
    /// case, describe what actually happens in the displayed variation.
    public static func idea(for puzzle: ReferencePuzzle, published: [String]?, at ply: Int,
                            checked: Assessment?, missed: Move? = nil) -> String? {
        guard !Task.isCancelled, ply.isMultiple(of: 2) else { return nil }
        let answer = puzzle.proof?.choices.first
        if let missed, let mate = revealedMiss(for: puzzle, published: published, at: ply,
                                               move: missed, checked: checked, mateOnly: true) {
            return mate
        }
        if let published {
            guard published.indices.contains(ply) else { return nil }
            if let proof = answer, proof.stable, proof.grade == .sound, proof.bestLine.starts(with: published),
               let explanation = MoveExplanation(history: puzzle.line, assessment: proof, ply: ply),
               let text = reason(explanation, through: published.count - ply) {
                return text
            }
            return line(from: puzzle.board, moves: published, at: ply, history: puzzle.line)
        }
        guard ply == 0, let proof = answer, proof.stable, proof.grade == .sound else { return nil }
        if let checked {
            guard checked.stable, let grade = checked.grade,
                  let move = checked.playedLine.first.flatMap(puzzle.board.parse),
                  Decision.validate(checked, on: puzzle.board, for: move) else { return nil }
            if grade == .sound, move.uci != proof.best {
                return MoveExplanation(history: puzzle.line, assessment: checked, usePlayed: true)
                    .flatMap { reason($0, through: checked.playedLine.count) }
                    ?? line(from: puzzle.board, moves: checked.playedLine, history: puzzle.line)
            }
            if grade == .miss, checked.best == proof.best, checked.bestLine == proof.bestLine,
               let facts = MoveExplanation(history: puzzle.line, assessment: checked) {
                let text = reason(facts, through: checked.bestLine.count)
                if let lesson = consequence(facts, idea: text, inGame: false, concise: true) { return lesson }
                if let text { return text }
            }
        }
        if puzzle.proof?.exact == true {
            guard let move = puzzle.board.parse(proof.best) else { return nil }
            let step = MoveComment(before: puzzle.board, move: move, after: puzzle.board.playing(move), positiveOnly: true)
            return [proof.detail, step.exactObservation.map(step.captureLead)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        if let facts = MoveExplanation(history: puzzle.line, assessment: proof),
           let text = reason(facts, through: proof.bestLine.count) { return text }
        if let checked, checked.grade == .miss, checked.best == proof.best,
           let text = miss(in: puzzle.line, result: checked, at: ply) { return text }
        return line(from: puzzle.board, moves: proof.bestLine, history: puzzle.line) ?? puzzle.explanation
    }

    /// A mate allowed by the submitted move takes precedence on both
    /// branches. Only the played branch needs the other comparisons.
    public static func revealedMiss(for puzzle: ReferencePuzzle, published: [String]?, at ply: Int,
                                    move: Move, checked: Assessment?, mateOnly: Bool = false) -> String? {
        guard !Task.isCancelled, ply >= 0, ply.isMultiple(of: 2) else { return nil }
        let line = published ?? puzzle.proof?.choices.first?.bestLine ?? []
        guard line.indices.contains(ply), let frames = puzzle.board.replay(line),
              frames[ply].move != move else { return nil }
        let board = ply == 0 ? puzzle.board : frames[ply - 1].position
        guard board.legalMoves.contains(move) else { return nil }
        func explain(_ mate: String) -> String {
            guard puzzle.proof?.exact != true else { return mate }
            return mateLesson(mate, from: puzzle.board, solution: line, at: ply,
                              history: puzzle.line, proof: puzzle.proof?.choices.first)
        }
        if ply == 0, let result = checked ?? puzzle.cached(move), result.stable, result.grade == .miss,
           result.best == line[0], Decision.validate(result, on: board, for: move) {
            if let mate = allowedMate(from: board, result: result, at: ply) { return explain(mate) }
            guard !mateOnly else { return nil }
            if puzzle.proof?.exact == true || result.exactReview == true { return result.detail }
            if let text = miss(in: puzzle.line, result: result, at: 0, published: published) { return text }
            if published == nil { return result.detail }
        }
        guard published != nil else { return nil }
        if let mate = allowedMate(from: board, moves: [move.uci], at: 0) { return explain(mate) }
        guard !mateOnly else { return nil }
        let note = MoveComment(before: board, move: move, after: board.playing(move))
        if frames[ply].san.hasSuffix("#") { return note.captureLead("You missed checkmate with \(frames[ply].san).") }
        let difference = "The published line uses \(frames[ply].san) instead of \(note.san)."
        if !board.captures(move), frames.indices.contains(ply + 2) {
            let reply = frames[ply + 1], follow = frames[ply + 2]
            if reply.position.captures(follow.move) {
                let target = TacticalOpportunity.role(reply.position.pieces[follow.move.to])
                return "\(difference) After \(reply.san), \(follow.san) takes the \(target)."
            }
        }
        return note.captureLead(difference)
    }

    /// Only after a stable comparison and legal replay. Start at the
    /// submitted turn, never at an earlier success in a combination.
    private static func miss(in history: LabLine, result: Assessment, at ply: Int, published: [String]? = nil) -> String? {
        let root = history.board
        let played = root.replayForDisplay(result.playedLine)
        let best = root.replayForDisplay(result.bestLine)
        guard ply.isMultiple(of: 2), played.indices.contains(ply), best.indices.contains(ply),
              played[ply].move != best[ply].move else { return nil }
        let move = played[ply].san
        let decision = ply == 0 ? root : played[ply - 1].position
        let note = MoveComment(before: decision, move: played[ply].move, after: played[ply].position)
        let confirmedReply = played.indices.contains(ply + 1) &&
            result.witness?.played.starts(with: result.playedLine.prefix(ply + 2)) != false
        if confirmedReply {
            let reply = played[ply + 1].san
            if reply.hasSuffix("#") { return note.captureLead("After \(move), \(reply) is checkmate.") }
            // Only the first reply describes the threat. Later moves may vary.
            if result.puzzleFeedback == .allowsMate {
                return note.captureLead("\(move) allows forced mate starting with \(reply).")
            }
        }
        if best[ply].san.hasSuffix("#") { return note.captureLead("You missed checkmate with \(best[ply].san).") }

        if confirmedReply, played.indices.contains(ply + 3),
           let facts = MoveExplanation(history: history, assessment: result, ply: ply),
           let fork = facts.allowedFork {
            return note.captureLead([fork.reason, fork.escape].compactMap { $0 }.joined(separator: " "))
        }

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
                return note.captureLead(lesson.detail)
            }
            let text = best.dropFirst(ply + 1).first?.move != played[ply + 1].move
                ? "\(move) allows \(event)."
                : "In the line after \(move), your opponent can play \(event)."
            return note.captureLead(text)
        }
        // After a missed check, show the capture in the revealed line.
        // It need not be a lasting gain. Never substitute another branch.
        let follow = ply + 2
        if best[ply].san.hasSuffix("+"), !decision.captures(best[ply].move),
           published?.starts(with: result.bestLine.prefix(ply + 1)) != false,
           published != nil || result.witness?.best.starts(with: result.bestLine.prefix(follow + 1)) != false {
            let shown = published.map { root.replayForDisplay($0) } ?? best
            if shown.indices.contains(follow), shown[ply + 1].position.captures(shown[follow].move),
               !shown[follow].position.legalMoves.contains(where: { $0.to == shown[follow].move.to }) {
                let reply = shown[ply + 1], take = shown[follow]
                let victim = TacticalOpportunity.role(reply.position.pieces[take.move.to])
                return note.captureLead("\(move) misses \(best[ply].san). After \(reply.san), \(take.san) takes the \(victim).")
            }
        }
        for i in [ply, follow] where best.indices.contains(i) {
            if result.witness?.best.starts(with: result.bestLine.prefix(i + 1)) != false,
               let event = event(in: best, at: i, decision: decision),
               confirmedEvent(result.witness?.best, at: i, matching: event) {
                let text = i == ply ? "You missed \(event)."
                    : "You missed \(best[ply].san), setting up \(event) in this line."
                return note.captureLead(text)
            }
        }
        guard confirmedReply else { return nil }
        return note.captureLead("After \(move), your opponent’s best reply is \(played[ply + 1].san).")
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
    public static func line(from root: Position, moves: [String], at ply: Int = 0,
                            history: LabLine? = nil) -> String? {
        line(from: root, moves: moves, at: ply, history: history, proof: nil)
    }

    private static func line(from root: Position, moves: [String], at ply: Int,
                             history: LabLine?, proof: VerifiedVariation?) -> String? {
        guard ply.isMultiple(of: 2), moves.indices.contains(ply), !Task.isCancelled else { return nil }
        let frames = root.replayForDisplay(moves)
        guard frames.count == moves.count else { return nil }
        let first = frames[ply]
        let before = ply == 0 ? root : frames[ply - 1].position
        let note = MoveComment(before: before, move: first.move, after: first.position, positiveOnly: true)
        return observation(note, root: root, moves: moves, frames: frames, ply: ply, history: history, proof: proof)
            .map(note.captureLead)
    }

    private static func observation(_ note: MoveComment, root: Position, moves: [String],
                                    frames: [(position: Position, move: Move, san: String)],
                                    ply: Int, history: LabLine?, proof: VerifiedVariation?) -> String? {
        guard let last = frames.last else { return nil }
        let first = frames[ply]
        let before = note.before
        if proof == nil {
            let finish = last.san.hasSuffix("#") ? frames.dropFirst(ply + 1).map(\.move) : nil
            if let idea = note.matingClearance(matching: finish) { return idea }
        }
        if last.san.hasSuffix("#"), frames.count % 2 == 1 {
            if let mate = note.checkmate { return mate }
            if frames.count == ply + 3, let line = ExplanationLine(root: before, moves: Array(moves[ply...])) {
                return note.finish(reply: line.steps[1], last: line.steps[2], inGame: false)
            }
            return ply + 1 == frames.count ? "\(first.san) is checkmate."
                : "In this line, \(first.san) sets up mate with \(last.san)."
        }
        if first.position.labEnding, first.position.deadMaterial || first.position.legalMoves.isEmpty ||
            first.move.promotion != nil, let ending = note.endingIdea { return ending }
        if let promotion = first.move.promotion {
            return "\(first.san) promotes the pawn to a \(TacticalOpportunity.role(promotion))."
        }
        let capture = before.captures(first.move)
        let follow = frames.indices.contains(ply + 2) && frames[ply + 1].position.captures(frames[ply + 2].move)
            ? frames[ply + 2] : nil
        func withPayoff(_ idea: String, nameVictim: Bool = false) -> String {
            guard let follow else { return idea }
            let reply = frames[ply + 1]
            let target = TacticalOpportunity.role(reply.position.pieces[follow.move.to])
            let payoff = "\(idea) After \(reply.san), \(follow.san) takes the \(target)."
            if frames.indices.contains(ply + 3), frames[ply + 3].move.to == follow.move.to {
                if nameVictim { return "\(payoff) \(frames[ply + 3].san) takes back." }
                return "\(idea) After \(reply.san) \(follow.san), \(frames[ply + 3].san) takes back."
            }
            return payoff
        }
        let captures = if let proof { proof.forkCaptures(at: 2) } else { follow.map { [$0.move] } }
        if !capture || first.position.inCheck,
           let tactic = note.doubleAttack(followedBy: follow?.move, forkCaptures: captures) {
            return withPayoff(tactic)
        }
        if let pin = note.pin(includingMateDefense: !capture && follow == nil) {
            return withPayoff(pin, nameVictim: true)
        }
        if let trap = note.trappedPiece(in: Array(frames.dropFirst(ply + 1))) { return trap }
        if !capture, let stop = note.preventsMate { return stop }
        // Verified lines have already checked for a pin and hidden recaptures.
        if proof == nil {
            let replies = frames.dropFirst(ply + 1).prefix(3).map { ($0.move, $0.san) }
            if let idea = note.pinIdea(following: replies) { return idea }
        }
        if let attack = note.freshAttack {
            if follow != nil { return withPayoff(attack) }
            // Keep passed-pawn placement ahead of an incidental attack.
            // A king's ordinary approach to a pawn still yields to a direct attack.
            if !capture, !"Kk".contains(note.piece), let tip = note.endgameActivity { return tip }
            // The authored opening notes also explain the development behind a pawn attack.
            return note.openingIdea ?? attack
        }
        if first.position.inCheck, first.position.legalMoves.count == 1, frames.indices.contains(ply + 1) {
            return "\(first.san) leaves only one legal reply, \(frames[ply + 1].san)."
        }
        let opening: [Move]?
        if ply < 20, root == Position() {
            opening = frames.prefix(ply).map(\.move)
        } else if let history, history.moves.count + ply < 20, history.board == root, history.boards.first == Position() {
            opening = history.moves + frames.prefix(ply).map(\.move)
        } else {
            opening = nil
        }
        if capture {
            if frames.dropFirst(ply + 1).first?.move.to != first.move.to, let change = note.captureStructure {
                return change
            }
            if let check = note.uncoveredCheck { return check }
            let piece = before.pieces[first.move.to]
            let target = piece == " " ? "pawn en passant" : TacticalOpportunity.role(piece)
            return "\(first.san) takes the \(target)" + (first.position.inCheck ? " with check." : ".")
        }
        if let follow {
            let reply = frames[ply + 1]
            let target = TacticalOpportunity.role(reply.position.pieces[follow.move.to])
            return "After \(first.san) \(reply.san), \(follow.san) takes the \(target)."
        }
        if frames.indices.contains(ply + 2), frames[ply + 1].move.to == first.move.to,
           first.position.captures(frames[ply + 1].move) {
            let reply = frames[ply + 1], advance = frames[ply + 2]
            let push = MoveComment(before: reply.position, move: advance.move, after: advance.position)
            if "Pp".contains(push.piece), let purpose = push.pawnPurpose {
                return "\(first.san) offers the \(note.role). After \(reply.san), \(purpose)"
            }
        }
        if let idea = note.openingIdea { return idea }
        if let plan = note.quietPurpose(allowAttack: false, opening: opening) { return plan }
        if let activity = note.activity, !first.position.inCheck { return activity }
        if first.position.inCheck { return note.uncoveredCheck ?? "\(first.san) gives check." }
        if before.inCheck { return "\(first.san) gets the king out of check." }
        return nil
    }
}
