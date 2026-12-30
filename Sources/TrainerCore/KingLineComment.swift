extension MoveComment {
    /// A slider may gain a line to either king's surroundings. Name the
    /// target, without claiming the attack wins material or threatens mate.
    var kingLine: String? {
        guard !Task.isCancelled, !before.inCheck, !after.inCheck,
              !"Kk".contains(piece), move.promotion == nil,
              before.native.state.rights == after.native.state.rights,
              let pass = after.afterPass else { return nil }

        func adjacent(_ a: Int, _ b: Int) -> Bool {
            max(abs(a % 8 - b % 8), abs(a / 8 - b / 8)) == 1
        }
        if "Pp".contains(piece), let king = before.pieces.firstIndex(of: before.turn == .white ? "K" : "k"),
           adjacent(move.from, king) { return nil }

        // Prefer a concrete target over an empty square. Legal moves rule
        // out blocked lines and sliders pinned away from the target.
        var escape: String?
        for attacks in [pass, after] where !positiveOnly || attacks.turn == before.turn {
            let white = attacks.turn == .white
            guard let king = after.pieces.firstIndex(of: white ? "k" : "K") else { continue }
            let owner = white ? "Black" : "White"
            let now = attacks.turn == before.turn ? after : pass
            let replies = now.legalMoves
            for line in attacks.legalMoves where adjacent(line.to, king) {
                let target = line.to
                // A second attacker can join an existing attack. Sliding up
                // a file the same rook already covered adds no new attacker.
                let origin = line.from == move.to ? move.from : line.from
                guard "BbRrQq".contains(after.pieces[line.from]),
                      !replies.contains(where: { $0.to == line.from }),
                      before.pieces[target] == after.pieces[target],
                      !before.attackers(to: target, by: attacks.turn).contains(origin) else { continue }
                let role = TacticalOpportunity.role(after.pieces[line.from])
                let slider = "\(white ? "White" : "Black")’s \(role) on \(squareName(line.from))"
                if after.pieces[target] != " " {
                    if line.from == move.to {
                        return "\(san) aims at \(squareName(target)), next to \(owner)’s king."
                    }
                    // Don't lead with a side effect near our own king
                    // when the move has a concrete purpose of its own.
                    if attacks.turn != before.turn {
                        guard attacks.winsExchange(line, minimum: 1), placement == nil,
                              pawnPurpose == nil, before.activity(move) == nil else { continue }
                    }
                    if positiveOnly { return "After \(san), \(slider) attacks \(name(target)) beside \(owner)’s king." }
                    return "\(san) lets \(slider) attack \(name(target)) beside \(owner)’s king."
                }
                guard escape == nil else { continue }
                let prior = attacks.turn == before.turn ? before.afterPass : before
                let step = Move(king, target)
                guard let original = prior?.legalMoves, original.contains(step), !replies.contains(step),
                      original.filter({ $0.from == king }).count > replies.filter({ $0.from == king }).count
                else { continue }
                escape = positiveOnly
                    ? "After \(san), \(slider) denies \(squareName(target)) to \(owner)’s king."
                    : "\(san) lets \(slider) deny \(squareName(target)) to \(owner)’s king."
            }
        }
        return escape
    }
}
