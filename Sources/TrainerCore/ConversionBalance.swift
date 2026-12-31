/// Both engine scores use the player's turn at the root. Only the table's
/// played position needs to be flipped back from the opponent's perspective.
enum ConversionBalance: Equatable, Sendable {
    case winning, edge, equal, worse, losing

    struct Decision {
        var before: ConversionBalance?
        var after: ConversionBalance?
        // Recovery only needs to know whether this position could be winning.
        var winningForRecovery: Bool?
    }

    static func decision(in item: LibraryGame, analysis: GameAnalysis, ply: Int, verified: Bool) -> Decision {
        guard analysis.gameID == item.id, item.game.moves.indices.contains(ply),
              item.game.positions[ply].turn == item.side, !analysis.disputed(ply),
              let move = analysis.results[ply], move.assessment.playedLine.first == item.game.moves[ply].uci
        else { return Decision() }
        var estimate = estimates(move.assessment)
        // A capture can enter table coverage from an engine-only root.
        // Withhold a saved table result until its own branch has been rechecked.
        if let ending = analysis.ending(at: ply) {
            if !verified { estimate.winningForRecovery = nil }
            if let root = ending.before {
                estimate.before = verified ? Self(root.labOutcome) : nil
                estimate.winningForRecovery = estimate.before.map { $0 == .winning }
            } else {
                // A verified draw after the suggested capture contradicts an
                // engine win based on that very move. The root stays unknown.
                let best = move.assessment.best == item.game.moves[ply].uci ? ending.played : ending.best
                if let best, !verified || Self(best.labOutcome.opposite) != estimate.before {
                    estimate.before = nil
                    // A checked draw can disagree with the exact band while
                    // still agreeing that neither search found a win.
                    if best.labOutcome == .loss || estimate.winningForRecovery == true {
                        estimate.winningForRecovery = nil
                    }
                }
                if let played = ending.played, verified, estimate.before == .losing,
                   played.labOutcome.opposite != .loss { estimate.before = nil }
                // A verified child alone cannot certify a recovery at the root.
                if ending.played?.labOutcome == .loss, estimate.winningForRecovery == false {
                    estimate.winningForRecovery = nil
                }
            }
            if ending.before != nil || ending.played != nil {
                estimate.after = verified ? ending.played.map { Self($0.labOutcome.opposite) } : nil
            }
        }
        return estimate
    }

    private init(_ outcome: LabOutcome) {
        switch outcome {
        case .win: self = .winning
        case .loss: self = .losing
        case .draw: self = .equal
        }
    }

    private static func estimates(_ result: Assessment) -> Decision {
        guard result.exactReview != true, let scores = result.scores, scores.valid else { return Decision() }
        if let pair = result.reviewEvidence {
            guard pair.valid else { return Decision() }
            // A split grade on the actual move need not obscure the opportunity.
            let before = abs(scores.earlyBest - scores.best) <= 300 ? agreed(pair.early.best, pair.late.best) : nil
            let after = abs(scores.earlyPlayed - scores.played) <= 300 ? agreed(pair.early.played, pair.late.played) : nil
            // Two non-winning scores can straddle any lower review band.
            // A positive result still requires the original agreement checks.
            let below = belowWin(pair.early.best) && belowWin(pair.late.best)
            return Decision(before: before, after: after, winningForRecovery: below ? false : before.map { $0 == .winning })
        }
        // Earlier reviews saved only 2W + D, centered on 1,000.
        let below = ReviewBalance(expected: scores.earlyBest) != .winning && ReviewBalance(expected: scores.best) != .winning
        guard scores.usable else { return Decision(winningForRecovery: below ? false : nil) }
        func legacy(_ a: Int, _ b: Int) -> Self? {
            agreed(a - 1000, b - 1000) { ReviewBalance(expected: 1000 + $0) }
        }
        let before = legacy(scores.earlyBest, scores.best)
        return Decision(before: before, after: legacy(scores.earlyPlayed, scores.played),
                        winningForRecovery: below ? false : before.map { $0 == .winning })
    }

    private static func belowWin(_ score: ReviewEvaluation) -> Bool {
        if let cp = score.centipawns { return ReviewBalance(centipawns: cp) != .winning }
        return (score.mate ?? 0) < 0
    }

    private static func agreed(_ a: ReviewEvaluation, _ b: ReviewEvaluation) -> Self? {
        if let first = a.centipawns, let second = b.centipawns {
            return agreed(first, second, band: ReviewBalance.init(centipawns:))
        }
        guard let first = a.mate, let second = b.mate, first.signum() == second.signum() else { return nil }
        return first > 0 ? .winning : .losing
    }

    private static func agreed(_ a: Int, _ b: Int, band: (Int) -> ReviewBalance) -> Self? {
        let balance = band(abs(a))
        guard balance == band(abs(b)) else { return nil }
        if balance == .equal { return .equal }
        guard a.signum() == b.signum() else { return nil }
        if balance == .winning { return a > 0 ? .winning : .losing }
        return a > 0 ? .edge : .worse
    }
}
