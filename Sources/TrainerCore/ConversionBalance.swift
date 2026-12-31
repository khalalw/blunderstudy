/// Both engine scores use the player's turn at the root. Only the table's
/// played position needs to be flipped back from the opponent's perspective.
enum ConversionBalance: Equatable, Sendable {
    case winning, edge, equal, worse, losing

    static func decision(in item: LibraryGame, analysis: GameAnalysis, ply: Int,
                         verified: Bool) -> (before: Self?, after: Self?) {
        guard analysis.gameID == item.id, item.game.moves.indices.contains(ply),
              item.game.positions[ply].turn == item.side, !analysis.disputed(ply),
              let move = analysis.results[ply], move.assessment.playedLine.first == item.game.moves[ply].uci
        else { return (nil, nil) }
        var estimate = estimates(move.assessment)
        // A capture can enter table coverage from an engine-only root.
        // Withhold a saved table result until its own branch has been rechecked.
        if let ending = analysis.ending(at: ply) {
            if let root = ending.before {
                estimate.before = verified ? Self(root.labOutcome) : nil
            } else {
                // A verified draw after the suggested capture contradicts an
                // engine win based on that very move. The root stays unknown.
                let best = move.assessment.best == item.game.moves[ply].uci ? ending.played : ending.best
                if let best, !verified || Self(best.labOutcome.opposite) != estimate.before {
                    estimate.before = nil
                }
                if let played = ending.played, verified, estimate.before == .losing,
                   played.labOutcome.opposite != .loss { estimate.before = nil }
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

    private static func estimates(_ result: Assessment) -> (before: Self?, after: Self?) {
        guard result.exactReview != true, let scores = result.scores, scores.valid else { return (nil, nil) }
        if let pair = result.reviewEvidence {
            guard pair.valid else { return (nil, nil) }
            // A split grade on the actual move need not obscure the opportunity.
            let before = abs(scores.earlyBest - scores.best) <= 300 ? agreed(pair.early.best, pair.late.best) : nil
            let after = abs(scores.earlyPlayed - scores.played) <= 300 ? agreed(pair.early.played, pair.late.played) : nil
            return (before, after)
        }
        // Earlier reviews saved only 2W + D, centered on 1,000.
        guard scores.usable else { return (nil, nil) }
        func legacy(_ a: Int, _ b: Int) -> Self? {
            agreed(a - 1000, b - 1000) { ReviewBalance(expected: 1000 + $0) }
        }
        return (legacy(scores.earlyBest, scores.best), legacy(scores.earlyPlayed, scores.played))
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
