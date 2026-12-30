extension MoveComment {
    /// Keep this description independent of the table result. Opposition
    /// or a clear path to promotion need not be enough to win.
    var endingIdea: String? {
        guard !Task.isCancelled, after.labEnding else { return nil }
        let replies = after.legalMoves
        if replies.isEmpty {
            if after.inCheck { return checkmate }
            return "\(san) is stalemate. The king is safe, but there’s no legal move."
        }
        if after.deadMaterial {
            if let promotion = move.promotion, before.captures(move) {
                let victim = TacticalOpportunity.role(before.pieces[move.to])
                return "\(san) takes the \(victim) and promotes to a \(TacticalOpportunity.role(promotion)). Neither side has enough material to mate."
            }
            return "\(san) leaves too little material for either side to give mate."
        }
        if let promoted = move.promotion {
            if let take = replies.first(where: { $0.to == move.to }) {
                return "\(san) makes a \(TacticalOpportunity.role(promoted)), which \(after.san(take)) can take."
            }
            if replies.count == 1 {
                return "\(san) promotes to a \(TacticalOpportunity.role(promoted)) and leaves just one reply, \(after.san(replies[0]))."
            }
            return nil
        }
        if !before.captures(move), let race = pawnRace ?? pawnBreakTiming { return race }
        if let activity = endgameActivity { return activity }
        if !before.captures(move), "Pp".contains(piece), before.passedPawn(at: move.from) {
            return pawnStructure ?? pawnPurpose
        }
        return nil
    }

    var exactObservation: String? {
        guard after.labEnding else { return nil }
        if let idea = endingIdea { return idea }
        if let promotion = move.promotion {
            return "\(san) promotes the pawn to a \(TacticalOpportunity.role(promotion))."
        }
        if before.captures(move) {
            return "\(san) takes the \(TacticalOpportunity.role(before.pieces[move.to]))."
        }
        return pawnStructure ?? placement ?? protection ?? activity
    }
}

extension EndingReview {
    /// Child outcomes belong to the side to move after the decision.
    /// Called only on a confirmed, replayed table comparison.
    func resultChange(played san: String, alternative: String?) -> String? {
        guard let before, let played, [EndgameOutcome.win, .draw].contains(before),
              [.win, .draw, .loss].contains(played) else { return nil }
        let goal = before.labOutcome, outcome = played.labOutcome.opposite
        guard !outcome.preserves(goal) else { return nil }
        let loss = goal == .draw ? "turns a draw into a loss" :
            (outcome == .draw ? "turns a win into a draw" : "turns a win into a loss")
        let change = "\(san) \(loss)."
        guard let alternative, let best, [.win, .draw, .loss].contains(best),
              best.labOutcome.opposite == goal else { return change }
        return "\(change) \(alternative) was better because it keeps the \(goal == .win ? "win" : "draw")."
    }
}
