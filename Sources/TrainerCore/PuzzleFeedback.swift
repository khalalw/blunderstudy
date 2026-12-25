/// Evidence about the submitted turn. This never determines the exercise grade.
/// In particular, a retained win can be ungraded in a precision puzzle.
public enum PuzzleFeedback: String, Codable, Sendable {
    case allowsMate, losingReply, winToDraw, winToLoss, drawToLoss
    case strongerMove, stillWinning, goodAlternative, differentSolution

    static func exact(_ before: LabOutcome, _ after: LabOutcome) -> Self? {
        switch (before, after) {
        case (.win, .draw): .winToDraw
        case (.win, .loss): .winToLoss
        case (.draw, .loss): .drawToLoss
        default: nil
        }
    }
}

extension Comparison {
    /// Classify while both restricted searches still have their WDL distributions.
    /// A score gap alone never establishes that a move loses.
    func puzzleFeedback(earlier: Self, decision: Outcome) -> PuzzleFeedback? {
        if decision == .allowsMate { return .allowsMate }
        guard best.root != played.root, earlier.best.root == best.root,
              earlier.played.root == played.root,
              let before = LabEstimate.consensus([earlier.best, best]), before != .loss,
              let after = LabEstimate.consensus([earlier.played, played]) else { return nil }
        // Several replies can win. Require a continuation at both budgets,
        // but only claim agreement about the resulting position.
        if decision == .loss, after == .loss, played.moves.count > 1, earlier.played.moves.count > 1 {
            return .losingReply
        }
        // Equally good wins and alternative mates are ordinary good alternatives.
        if decision != .loss, before == .win, after == .win, played.mate == nil, earlier.played.mate == nil,
           best.preferred(to: played), earlier.best.preferred(to: earlier.played) {
            return .stillWinning
        }
        return nil
    }
}
