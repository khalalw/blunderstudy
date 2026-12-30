extension MoveComment {
    /// A new exit can be useful even without a threat. Save it for when
    /// neither king's safety nor the move's other effects explain more.
    func kingSafety(escape: inout String?) -> String? {
        guard !Task.isCancelled, !("Kk".contains(piece) && abs(move.from - move.to) == 2) else { return nil }
        if before.native.state.rights != after.native.state.rights {
            let lost = PositionDraft(before).castling.subtracting(PositionDraft(after).castling)
            for side in [before.turn, after.turn] where !positiveOnly || side != before.turn {
                let rights = lost.intersection(side == .white ? "KQ" : "kq")
                guard let right = rights.first else { continue }
                let wing = rights.count == 2 ? "" : ("Kk".contains(right) ? " kingside" : " queenside")
                return "\(san) ends \(side == .white ? "White" : "Black")’s right to castle\(wing)."
            }
        }

        for side in [before.turn, after.turn] {
            let white = side == .white
            let home = white ? 0 : 7
            guard let king = before.pieces.firstIndex(of: white ? "K" : "k"),
                  king / 8 == home, !(3...4).contains(king % 8),
                  before.pieces[king] == after.pieces[king] else { continue }
            let pawn: Character = white ? "P" : "p"
            func inShield(_ square: Int) -> Bool {
                abs(square % 8 - king % 8) <= 1 && (1...2).contains(abs(square / 8 - home))
            }
            let square = squareName(king)
            if inShield(move.to), before.pieces[move.to] == pawn {
                return "\(san) removes a pawn from the shield around the king on \(square)."
            }
            if !positiveOnly, piece == pawn, inShield(move.from), !inShield(move.to) {
                return "\(san) moves the pawn from \(squareName(move.from)) out of the shield around the king on \(square)."
            }

            // A vacated square can still be under attack. Compare legal king
            // moves, including captures, before calling any exit the last one.
            guard !before.inCheck, !after.inCheck,
                  side == after.turn || inShield(move.from) || inShield(move.to),
                  let old = side == before.turn ? before : before.afterPass,
                  let new = side == after.turn ? after : after.afterPass else { continue }
            func exits(_ board: Position) -> [Int] {
                board.legalMoves.filter { $0.from == king && $0.to / 8 != home }.map(\.to)
            }
            let prior = exits(old), current = exits(new)
            if prior.isEmpty, current.contains(move.from), side == before.turn {
                escape = "\(san) gives the king room on \(squareName(move.from))."
            }
            if prior.count == 1, let exit = prior.first, current.isEmpty,
               before.pieces[exit] == " ", after.pieces.contains(where: { (white ? "rq" : "RQ").contains($0) }) {
                if !positiveOnly, side == before.turn, move.to == exit {
                    return "\(san) blocks the king’s last escape from the back rank."
                }
                if side == after.turn, after.pieces[exit] == " ", after.attacked(exit, by: before.turn),
                   !new.legalMoves.contains(where: { $0.to == move.to }) {
                    return "\(san) covers \(squareName(exit)), the last escape from the back rank for the king on \(square)."
                }
            }
        }
        return nil
    }
}
