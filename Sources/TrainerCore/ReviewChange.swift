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
        guard stable, let scores, scores.usable else { return nil }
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
        let only = before == .winning && (after == .clear || after == .slight) ? "only " : ""
        let end = after == .equal ? "the position is equal" : "\(subject) \(only)\(after.rawValue)"
        return "\(start), but now \(end)."
    }

    /// This can still be shown if a visible threat verdict rules out a line.
    public func reviewScore(mine: Bool) -> String? {
        guard stable, requiresMissConfirmation, let scores, scores.usable, exactReview != true else { return nil }
        if let change = reviewChange(mine: mine) { return change }
        guard scores.loss > 0 else { return nil }
        let who = mine ? "Your" : "Your opponent’s"
        let units = scores.loss == 1 ? "percentage point" : "percentage points"
        return "\(who) expected score fell by at least \(scores.loss.formatted()) \(units)."
    }

    /// Later moves can diverge or reach a draw while both budgets still
    /// support this particular reply. Recheck just the agreed legal prefix.
    func reviewReply(at board: Position) -> ExplanationLine.Step? {
        guard let witness, witness.discovery == best, playedLine.count >= 2,
              witness.played.starts(with: playedLine.prefix(2)) else { return nil }
        return ExplanationLine(root: board, moves: Array(playedLine.prefix(2)))?.steps.last
    }
}

extension Game {
    /// Only confirmed errors get a new explanation. Opponent moves are kept
    /// separately from the player's reviews, including when Black is the player.
    func mistakeExplanation(at index: Int, analysis: GameAnalysis, result: Assessment,
                            mark: MoveQuality?) -> (text: String?, includeNotes: Bool)? {
        // Reports count historical turning points and practice uses the current
        // training grade. Neither verdict depends on a matching display badge.
        guard result.grade == .miss || result.trainingGrade == .miss ||
                mark == .mistake || mark == .blunder || mark == .missed,
              mark != .forced, let scores = result.scores, scores.usable,
              result.playedLine.first == moves[index].uci, result.best != moves[index].uci,
              let history = try? LabLine(start: positions[0], moves: Array(moves.prefix(index))),
              history.ended == nil else { return nil }
        if history.claimable || !history.intendedClaims.isEmpty {
            return ("A draw claim was available here.", false)
        }

        let mine = analysis.results[index] != nil
        let facts = MoveExplanation(history: history, assessment: result, reviewing: true)
        let detail = facts?.review
        let reply = facts?.played?.reply ?? result.reviewReply(at: history.board)
        var sentences = [String]()
        if let detail {
            sentences.append(detail)
        } else if let reply {
            if let target = reply.target {
                let piece = TacticalOpportunity.role(positions[index + 1].pieces[target])
                sentences.append("After \(san[index]), \(reply.san) takes the \(piece).")
            } else {
                sentences.append("Both searches give \(reply.san) after \(san[index]).")
            }
        }
        if detail == nil, mark == .missed {
            // The opportunity may still be available one full move later.
            for ply in [index - 1, index - 3] where ply >= 0 {
                guard !analysis.disputed(ply), let previous = analysis.reportMove(at: ply)?.assessment,
                      previous.stable, previous.scores?.usable == true,
                      let loss = previous.reviewEvidence?.loss, loss >= 10 else { continue }
                sentences.append(mine ? "You missed a chance to punish \(san[ply])." :
                    "Your opponent missed a chance to punish your \(san[ply]).")
                break
            }
        }
        if facts?.allowsMate != true, facts?.missesMate != true, let score = result.reviewScore(mine: mine) {
            sentences.append(score)
        }
        if sentences.isEmpty, let better = positions[index].parse(result.best) {
            sentences.append("Both searches preferred \(positions[index].san(better)) to \(san[index]).")
        }
        guard !sentences.isEmpty, !Task.isCancelled else { return nil }
        return (sentences.joined(separator: " "), detail == nil)
    }
}
