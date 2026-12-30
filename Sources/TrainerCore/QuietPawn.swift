import CBlunderstudy

extension MoveComment {
    /// Only the changed relationship belongs to the move. A defender that
    /// slides along the same ray hasn't added support.
    var pawnPurpose: String? {
        guard !Task.isCancelled, !before.inCheck, !after.inCheck, move.promotion == nil, !before.captures(move),
              let next = after.afterPass else { return nil }
        let white = before.turn == .white
        let own: Character = white ? "P" : "p"
        let enemy: Character = white ? "p" : "P"
        let center = [27, 28, 35, 36] // d4, e4, d5, e5
        let followUps = piece == own ? next.legalMoves : []
        var facts = [String]()
        if piece == own {
            if let block = pawnBlock(followUps: followUps) { return block }
            // Require a passer before the push, including a two-square push
            // past a pawn that could take en passant.
            if before.passedPawn(at: move.from) {
                let distance = white ? 7 - move.to / 8 : move.to / 8
                let span = distance == 1 ? "one square" : "\(distance) squares"
                facts.append("brings the passed pawn within \(span) of promotion")
            }
            if let target = followUps.first(where: { $0.from == move.to && after.pieces[$0.to] == enemy }) {
                facts.append("challenges the pawn on \(squareName(target.to))")
            }
        }

        // The core checks actual recaptures when attacked and king safety
        // otherwise. Geometric attacks would also count an absolute pin.
        for square in center where after.pieces[square] == own && square != move.to {
            guard st_inspect(after.native.state, UInt8(square)).defenders & (1 << move.to) != 0,
                  st_inspect(before.native.state, UInt8(square)).defenders & (1 << move.from) == 0
            else { continue }
            facts.append("supports the pawn on \(squareName(square))")
            break
        }
        if piece == own {
            let step = white ? 1 : -1
            if let square = center.first(where: {
                after.pieces[$0] == " " && $0 / 8 == move.to / 8 + step && abs($0 % 8 - move.to % 8) == 1
            }), after.pinner(of: move.to) == nil {
                facts.append("controls \(squareName(square))")
            }
            let bishop: Character = white ? "B" : "b"
            if let opening = followUps.first(where: { $0.to == move.from && after.pieces[$0.from] == bishop &&
                abs($0.from % 8 - move.from % 8) == 1 }) {
                facts.append("opens a diagonal for the bishop on \(squareName(opening.from))")
            }
        }
        guard !facts.isEmpty else { return nil }
        return "\(san) \(facts.prefix(2).joined(separator: " and "))."
    }

    /// Check the opponent's options before the push. A legal attack on a
    /// rook or queen doesn't establish that the piece would have been lost.
    private func pawnBlock(followUps: [Move]) -> String? {
        guard let prior = before.afterPass else { return nil }
        let moves = prior.legalMoves
        var facts = [String]()
        var target: Int?
        if let push = moves.first(where: { $0.to == move.to && "Pp".contains(before.pieces[$0.from]) }),
           let attack = prior.playing(push).afterPass?.legalMoves.first(where: {
               $0.from == move.to && "RrQq".contains(before.pieces[$0.to])
           }) {
            target = attack.to
            facts.append("stops \(name(push.from)) from advancing to attack \(name(attack.to))")
        }
        for take in moves where "RrQq".contains(before.pieces[take.to]) && "BbRrQq".contains(before.pieces[take.from]) {
            guard let line = clearance(from: take.from, to: take.to, gap: move.to) else { continue }
            let attacker = TacticalOpportunity.role(before.pieces[take.from])
            let end = target == take.to ? squareName(take.to) : name(take.to)
            facts.append("blocks the \(attacker)’s \(line) from \(squareName(take.from)) to \(end)")
            break
        }
        guard let first = facts.first else { return nil }
        if !after.attacked(move.from, by: after.turn),
           let knight = followUps.first(where: { $0.to == move.from && "Nn".contains(after.pieces[$0.from]) }) {
            facts.append("clears \(squareName(move.from)) for \(name(knight.from))")
        }
        let extra = facts.dropFirst().joined(separator: " and ")
        return "\(san) \(first)." + (extra.isEmpty ? "" : " It also \(extra).")
    }
}
