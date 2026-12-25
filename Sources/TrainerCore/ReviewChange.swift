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
}

extension Game {
    /// Only confirmed errors get a new explanation. Opponent moves are kept
    /// separately from the player's reviews, including when Black is the player.
    func mistakeExplanation(at index: Int, analysis: GameAnalysis, result: Assessment,
                            mark: MoveQuality) -> (text: String?, includeNotes: Bool)? {
        guard [.mistake, .blunder, .missed].contains(mark), result.scores?.usable == true,
              result.playedLine.first == moves[index].uci, result.best != moves[index].uci,
              let history = try? LabLine(start: positions[0], moves: Array(moves.prefix(index))),
              history.ended == nil, !history.claimable, history.intendedClaims.isEmpty else { return nil }

        let mine = analysis.results[index] != nil
        let facts = MoveExplanation(history: history, assessment: result)
        var change = facts?.allowsMate == true || facts?.missesMate == true ? nil : result.reviewChange(mine: mine)
        if mark == .missed {
            // The opportunity may still be available one full move later.
            for ply in [index - 1, index - 3] where ply >= 0 {
                guard !analysis.disputed(ply), let previous = analysis.reportMove(at: ply)?.assessment,
                      previous.stable, previous.scores?.usable == true,
                      let loss = previous.reviewEvidence?.loss, loss >= 10 else { continue }
                change = mine ? "You missed a chance to punish \(san[ply])." :
                    "Your opponent missed a chance to punish your \(san[ply])."
                break
            }
        }
        let detail = facts?.review
        let sentences = [change, detail].compactMap { $0 }
        guard !sentences.isEmpty, !Task.isCancelled else { return nil }
        return (sentences.joined(separator: " "), detail == nil)
    }
}
