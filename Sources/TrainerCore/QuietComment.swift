extension MoveComment {
    /// A hypothetical pass can identify a danger. Test the resulting
    /// position as well, including other ways the opponent could give mate.
    var preventsMate: String? {
        guard !Task.isCancelled, !after.inCheck, let opponent = before.afterPass,
              let threat = opponent.legalMoves.first(where: { opponent.native.playing($0)?.notation.hasSuffix("#") == true }),
              !after.legalMoves.contains(where: { after.native.playing($0)?.notation.hasSuffix("#") == true })
        else { return nil }
        return "\(san) stops the threat of \(opponent.san(threat))."
    }

    /// Count a new defender only if the opponent can take and the moved
    /// piece can legally take back. A geometric defender might be pinned.
    var protection: String? {
        guard !after.inCheck, !Task.isCancelled, let opponent = before.afterPass else { return nil }
        let replies = after.legalMoves
        let old = opponent.legalMoves.filter { opponent.captures($0) }
        if let attacker = old.first(where: { $0.to == move.from && opponent.winsExchange($0, minimum: 1) }),
           !replies.contains(where: { $0.to == move.to }) {
            return "\(san) moves the \(role) away from \(name(attacker.from))."
        }
        for capture in old where capture.to != move.from && replies.contains(capture) && after.captures(capture) {
            let target = capture.to
            guard before.pieces[target] != " ", before.pieces[target] == after.pieces[target],
                  after.playing(capture).legalMoves.contains(Move(move.to, target)),
                  !opponent.playing(capture).legalMoves.contains(Move(move.from, target)) else { continue }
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
            guard pass.legalMoves.contains(threat.move), createsAttack(threat),
                  after.legalMoves.contains(where: { reply in
                      reply.from != target && reply.to != move.to &&
                          after.playing(reply).winsExchange(threat.move, minimum: 1)
                  }) else { continue }
            return "\(san) attacks \(name(target))."
        }
        return nil
    }

    func quietPurpose(allowAttack: Bool = true, reviewingGame: Bool = false, playedReply: Move? = nil,
                      describeStructure: Bool = true, opening: [Move]? = nil) -> String? {
        guard !Task.isCancelled, move.promotion == nil, !before.captures(move),
              !after.inCheck, !san.hasPrefix("O-O"), !after.legalMoves.isEmpty else { return nil }
        let replies = after.legalMoves
        if !positiveOnly, reviewingGame, let mate = replies.first(where: { after.native.playing($0)?.notation.hasSuffix("#") == true }) {
            return "After \(san), \(after.turn == .white ? "White" : "Black") can play \(after.san(mate))."
        }
        if let response = matingReplyToCapture { return response }
        if !positiveOnly, let take = playedReply, take.to == move.to, replies.contains(take), after.winsExchange(take, minimum: 1) {
            return "In the game, \(san) was met by \(after.san(take)), taking the \(role) on \(destination)."
        }
        if let tactic = prevention { return tactic }
        let attack = allowAttack ? freshAttack : nil
        if "Kk".contains(piece), let attack { return attack }
        if let ending = endingIdea { return ending }
        if "Nn".contains(piece), attack == nil, let post = placement { return protection ?? post }
        if describeStructure, let change = structure {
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
        return attack ?? plan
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
