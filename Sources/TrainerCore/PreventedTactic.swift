extension MoveComment {
    /// A pawn can make a tactic costly without making the move illegal.
    /// Check only its two diagonals, replaying the same threat on both boards.
    var prevention: String? {
        guard !Task.isCancelled, "Pp".contains(piece), move.promotion == nil,
              !before.captures(move), !after.inCheck, let prior = before.afterPass else { return nil }
        let front = move.to + (before.turn == .white ? 8 : -8)
        for square in [front - 1, front + 1] where abs(square % 8 - move.to % 8) == 1 {
            guard before.pieces.indices.contains(square), before.pieces[square] == " ",
                  before.attacked(square, by: after.turn) else { continue }
            for threat in prior.legalMoves where threat.to == square && "BbNn".contains(before.pieces[threat.from]) {
                let free = prior.playing(threat)
                guard !free.legalMoves.contains(where: { $0.to == square }),
                      after.legalMoves.contains(threat) else { continue }
                let challenged = after.playing(threat)
                let answer = Move(move.to, square)
                guard challenged.legalMoves.contains(answer), challenged.winsExchange(answer, minimum: 1) else { continue }
                let shapes = TacticalShape.candidates(on: after, move: threat, after: challenged)
                for shape in TacticalShape.candidates(on: prior, move: threat, after: free)
                    where shape.attacker == square && shapes.contains(shape) {
                    let guardText = "\(san) guards \(squareName(square)), so the pawn can take"
                    if shape.skill == .pin, "Nn".contains(after.pieces[shape.first]),
                       "KkQq".contains(after.pieces[shape.second]),
                       free.afterPass?.legalMoves.contains(Move(square, shape.first)) == true {
                        return "\(guardText) a bishop trying to pin \(name(shape.first)) to \(name(shape.second))."
                    }
                    guard shape.skill == .fork, "Nn".contains(free.pieces[square]),
                          let king = free.checkedKing, shape.first == king || shape.second == king else { continue }
                    let target = shape.first == king ? shape.second : shape.first
                    let take = Move(square, target)
                    guard "QqRr".contains(after.pieces[target]), free.legalMoves.contains(where: { reply in
                        guard reply.from == king else { return false }
                        let next = free.playing(reply)
                        return next.legalMoves.contains(take) && next.winsExchange(take, minimum: 1)
                    }) else { continue }
                    return "\(guardText) a knight trying to fork \(name(king)) and \(name(target))."
                }
            }
        }
        return nil
    }
}
