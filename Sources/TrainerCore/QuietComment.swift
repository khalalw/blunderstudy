extension MoveComment {
    /// A hypothetical pass can identify a danger. Test the resulting
    /// position as well, including other ways the opponent could give mate.
    var preventsMate: String? {
        guard !Task.isCancelled, !after.inCheck, let opponent = before.afterPass,
              let threat = opponent.native.firstMate, after.native.firstMate == nil
        else { return nil }
        return "\(san) stops the threat of \(threat.notation)."
    }

    /// Count a new defender only if the opponent can take and the moved
    /// piece can legally take back. A geometric defender might be pinned.
    var protection: String? {
        guard !after.inCheck, !Task.isCancelled, let opponent = before.afterPass else { return nil }
        let replies = after.legalMoves
        let old = opponent.legalMoves.filter { opponent.captures($0) }
        if let attacker = old.first(where: { $0.to == move.from && opponent.winsExchange($0, minimum: 1) }),
           after.captures(of: move.to, among: replies).isEmpty {
            return "\(san) moves the \(role) away from \(name(attacker.from))."
        }
        for capture in old where capture.to != move.from && replies.contains(capture) && after.captures(capture) {
            let target = capture.to
            guard before.pieces[target] != " ", before.pieces[target] == after.pieces[target],
                  after.captureFact(capture)?.recapturers.contains(move.to) == true,
                  opponent.captureFact(capture)?.recapturers.contains(move.from) == false else { continue }
            return "\(san) defends \(name(target)) against \(name(capture.from))."
        }
        return nil
    }

    /// State the attack, never that the target must be lost. Reject a
    /// profitable capture of the attacker and require a legal follow-up.
    var freshAttack: String? {
        guard let pass = after.afterPass, !Task.isCancelled else { return nil }
        let map = ThreatMap(after, previous: before)
        guard !map.incomplete, !map.candidates.contains(where: { $0.target == move.to }) else { return nil }
        for threat in map.candidates where threat.isNew && threat.move.from == move.to {
            let target = threat.target
            // A pawn challenge already names this attack in pawnPurpose.
            if "Pp".contains(piece), "Pp".contains(after.pieces[target]) { continue }
            let replies = after.legalMoves
            guard pass.legalMoves.contains(threat.move), createsAttack(threat),
                  replies.contains(where: { reply in
                      reply.from != target && reply.to != move.to &&
                          after.playing(reply).winsExchange(threat.move, minimum: 1)
                  }) else { continue }
            return knightPressure(on: target, replies: replies) ?? "\(san) attacks \(name(target))."
        }
        return nil
    }

    func quietPurpose(allowAttack: Bool = true, reviewingGame: Bool = false, playedReply: Move? = nil,
                      describeStructure: Bool = true, opening: [Move]? = nil) -> String? {
        guard !Task.isCancelled, move.promotion == nil, !before.captures(move),
              !after.inCheck, !san.hasPrefix("O-O") else { return nil }
        let replies = after.legalMoves
        guard !replies.isEmpty else { return nil }
        if !positiveOnly, reviewingGame, let mate = after.native.firstMate {
            return "After \(san), \(after.turn == .white ? "White" : "Black") can play \(mate.notation)."
        }
        if let response = matingReplyToCapture ?? (reviewingGame ? matingClearance() : nil) { return response }
        if !positiveOnly, let take = playedReply, after.captures(take), let fact = after.captureFact(take),
           fact.target == move.to, (fact.gain ?? 0) > 0 {
            let suffix = take.to == fact.target ? "" : " en passant"
            return "In the game, \(san) was met by \(after.san(take)), taking the \(role) on \(destination)\(suffix)."
        }
        if let tactic = prevention { return tactic }
        let attack = allowAttack ? freshAttack : nil
        if "Kk".contains(piece), let attack { return attack }
        if let ending = endingIdea { return ending }
        if "Nn".contains(piece), attack == nil, let post = placement { return protection ?? post }
        var escape: String?
        if describeStructure, let change = structure(escape: &escape) {
            // A new line beside the king can be the same attack as above.
            return attack ?? change
        }
        if let opening, let principle = openingPrinciple(history: opening) {
            return attack ?? protection ?? principle
        }
        let plan = placement ?? pawnPurpose
        if attack == nil, !("Pp".contains(piece) && plan != nil), let defense = protection { return defense }
        if let attack, let plan, plan.hasPrefix("\(san) "), !plan.contains(" and "),
           attack.count + plan.count < 114 {
            return String(attack.dropLast()) + " and " + plan.dropFirst(san.count + 1)
        }
        if let idea = attack ?? plan { return idea }
        guard let fallback = knightEntry ?? escape else { return nil }
        return activity ?? fallback
    }
}

extension ReviewAction {
    /// Suppress repeated positional observations on a short shuffle.
    /// Never discard a new consequence, forced reply or tactical warning.
    func repeated(_ text: String) -> Bool {
        guard index >= 2, text.hasPrefix("\(san) ") else { return false }
        for prior in [index - 2, index - 4] where prior >= 0 {
            let earlier = game.moves[prior]
            guard earlier.to == move.to || game.positions[prior].pieces[earlier.from] == before.pieces[move.from]
            else { continue }
            let note = MoveComment(before: game.positions[prior], move: earlier, after: game.positions[prior + 1])
            let opening = prior < 20 && game.positions.first == Position() ? Array(game.moves.prefix(prior)) : nil
            if let priorText = note.quietPurpose(opening: opening), priorText.hasPrefix("\(note.san) "),
               text.dropFirst(san.count) == priorText.dropFirst(note.san.count) { return true }
        }
        return false
    }
}
