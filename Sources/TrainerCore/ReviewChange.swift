import Foundation

/// Both scores are rooted before the decision, from the mover's perspective.
/// These bands affect wording only. Require the same transition at both budgets.
enum ReviewBalance: String {
    case worse, equal, slight = "slightly better", clear = "clearly better", winning

    init(centipawns: Int) {
        switch centipawns {
        case 300...: self = .winning
        case 125...: self = .clear
        case 50...: self = .slight
        case (-49)...: self = .equal
        default: self = .worse
        }
    }

    // Older saved searches have only 2W + D. Use broad bands on that scale
    // directly, without converting the expected score back to centipawns.
    init(expected: Int) {
        switch expected {
        case 1900...: self = .winning
        case 1500...: self = .clear
        case 1150...: self = .slight
        case 851...: self = .equal
        default: self = .worse
        }
    }
}

extension Assessment {
    func reviewChange(mine: Bool) -> String? {
        guard let scores, hasTrainingScores ? trainingGrade == .miss : stable && scores.usable else { return nil }
        let before, after: ReviewBalance
        if let pair = reviewEvidence {
            guard pair.valid, !pair.playedWasBest,
                  let a = pair.early.best.centipawns, let b = pair.late.best.centipawns,
                  let c = pair.early.played.centipawns, let d = pair.late.played.centipawns,
                  a > c, b > d, ReviewBalance(centipawns: a) == ReviewBalance(centipawns: b),
                  ReviewBalance(centipawns: c) == ReviewBalance(centipawns: d) else { return nil }
            before = ReviewBalance(centipawns: a)
            after = ReviewBalance(centipawns: c)
        } else {
            guard scores.loss > 0, ReviewBalance(expected: scores.earlyBest) == ReviewBalance(expected: scores.best),
                  ReviewBalance(expected: scores.earlyPlayed) == ReviewBalance(expected: scores.played)
            else { return nil }
            before = ReviewBalance(expected: scores.best)
            after = ReviewBalance(expected: scores.played)
        }
        guard before != after else { return nil }
        let start = before == .equal ? "The position was equal" :
            (mine ? "You were " : "Your opponent was ") + before.rawValue
        let subject = mine ? "you’re" : (before == .equal ? "your opponent is" : "they’re")
        if before == .winning, after == .clear || after == .slight {
            let edge = after == .clear ? "a clear advantage" : "a small edge"
            return mine ? "Your winning position slipped to \(edge)." : "Your opponent’s winning position slipped to \(edge)."
        }
        let end = after == .equal ? "the position is equal" : "\(subject) \(after.rawValue)"
        return "\(start), but now \(end)."
    }

    /// Later moves can diverge or reach a draw while both budgets still
    /// support this particular reply. Recheck just the agreed legal prefix.
    func reviewReply(at board: Position) -> ExplanationLine.Step? {
        guard let witness, witness.discovery == best, playedLine.count >= 2,
              witness.played.starts(with: playedLine.prefix(2)) else { return nil }
        return ExplanationLine(root: board, moves: Array(playedLine.prefix(2)))?.steps.last
    }

    /// Do not imply a precise balance when the two evaluations disagree.
    func reviewBalance(mine: Bool) -> String? {
        guard let scores, scores.usable else { return nil }
        let first, last: Int
        let band: (Int) -> ReviewBalance
        if let pair = reviewEvidence {
            guard pair.valid, let a = pair.early.played.centipawns, let b = pair.late.played.centipawns else { return nil }
            first = a
            last = b
            band = { ReviewBalance(centipawns: $0) }
        } else {
            first = scores.earlyPlayed - 1000
            last = scores.played - 1000
            band = { ReviewBalance(expected: 1000 + $0) }
        }
        if band(first) == .equal, band(last) == .equal { return "The position stays about even." }
        guard first.signum() == last.signum(), band(abs(first)) == band(abs(last)) else { return nil }
        let ahead = (first > 0) == mine
        switch band(abs(first)) {
        case .slight: return ahead ? "You have a small edge." : "Your opponent has a small edge."
        case .clear: return ahead ? "You have a clear advantage." : "Your opponent has a clear advantage."
        case .winning: return ahead ? "You’re winning." : "Your opponent is winning."
        default: return nil
        }
    }
}

/// Keep the fallback for a refuted threat and the optional exchange lesson
/// tied to the same decision as the main commentary.
public struct ReviewNote {
    public let text: String
    public let score: String?
    public let exchangeLesson: AttackLesson?

    init(_ text: String, score: String? = nil, exchangeLesson: AttackLesson? = nil) {
        self.text = text
        self.score = score
        self.exchangeLesson = exchangeLesson
    }
}

extension Assessment {
    fileprivate func mistakeScore(mine: Bool) -> String? {
        guard hasTrainingScores || scores?.usable != false else { return nil }
        if let change = reviewChange(mine: mine) { return change }
        let who = mine ? "your" : "your opponent’s"
        let loss = reviewEvidence?.loss ?? scores?.loss ?? 0
        return "This made \(who) position \(loss >= 20 ? "much " : "")worse."
    }
}

extension Game {
    func mistakeExplanation(at index: Int, result: Assessment, mine: Bool, inReport: Bool) -> ReviewNote? {
        guard result.playedLine.first == moves[index].uci, result.best != moves[index].uci,
              let better = positions[index].parse(result.best) else { return nil }
        let history = try? LabLine(start: positions[0], moves: Array(moves.prefix(index)))
        if let history, history.claimable || !history.intendedClaims.isEmpty {
            return ReviewNote("A draw claim was available here.")
        }
        let score = result.mistakeScore(mine: mine)
        let previous = index > 0 ? positions[index - 1] : nil
        let lesson = inReport ? result.exchangeLesson(at: positions[index], previous: previous) : nil
        let facts = history.flatMap { MoveExplanation(history: $0, assessment: result, reviewingMistake: true) }
        if let facts, let reason = facts.review {
            let appendScore = !facts.allowsMate && !facts.missesMate && !reason.contains(". ")
            let text = appendScore ? [reason, score].compactMap { $0 }.joined(separator: " ") : reason
            return ReviewNote(text, score: score, exchangeLesson: lesson)
        }

        // Never infer a refutation from the game continuation or just the
        // deeper search. An even trade isn't an explanation for a mistake.
        let first: String
        if let played = facts?.played, let reply = played.reply, let target = reply.target, played.losesToCapture {
            let piece = TacticalOpportunity.role(played.first.position.pieces[target])
            first = "After \(san[index]), \(reply.san) wins material by taking the \(piece)."
        } else {
            first = ReviewAction(game: self, index: index, result: result, alternative: (better, facts)).text()
        }
        return ReviewNote([first, score].compactMap { $0 }.joined(separator: " "), score: score, exchangeLesson: lesson)
    }
}
