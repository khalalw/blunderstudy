import CBlunderstudy

extension Position {
    /// A rear doubled pawn has no clear pawn path. A pawn that just jumped
    /// past an enemy pawn can still be captured en passant on this turn.
    func passedPawn(at square: Int) -> Bool {
        let board = pieces
        guard board.indices.contains(square), "Pp".contains(board[square]) else { return false }
        let white = board[square] == "P"
        let enemy: Character = white ? "p" : "P"
        for other in board.indices where white ? other / 8 > square / 8 : other / 8 < square / 8 {
            let gap = abs(other % 8 - square % 8)
            if gap == 0 && board[other] == board[square] || gap <= 1 && board[other] == enemy { return false }
        }
        if square / 8 == (white ? 3 : 4), white != (turn == .white) {
            let target = square + (white ? -8 : 8)
            if board[target] == " ", legalMoves.contains(where: { $0.to == target && captures($0) }) { return false }
        }
        return true
    }
}

extension MoveComment {
    var pawnStructure: String? {
        guard !Task.isCancelled, "Pp".contains(piece) || "Pp".contains(before.pieces[move.to]) else { return nil }
        let board = after.pieces
        let moving: Character = before.turn == .white ? "P" : "p"
        for pawn: Character in [moving, moving == "P" ? "p" : "P"] {
            let side = pawn == "P" ? "White" : "Black"
            let current = board.indices.filter { board[$0] == pawn }
            let prior = before.pieces.indices.filter { before.pieces[$0] == pawn }
            func origin(_ square: Int) -> Int { square == move.to ? move.from : square }
            func isolated(_ square: Int, in pawns: [Int]) -> Bool {
                !pawns.contains { abs($0 % 8 - square % 8) == 1 }
            }
            if !positiveOnly, board[move.to] == pawn, move.from % 8 != move.to % 8,
               let other = current.first(where: { $0 != move.to && $0 % 8 == move.to % 8 }) {
                let kind = isolated(move.to, in: current) ? "isolated doubled" : "doubled"
                return "\(san) leaves \(side) with \(kind) pawns on \(squareName(other)) and \(destination)."
            }
            let passers = positiveOnly && pawn != moving ? [] : current.filter { after.passedPawn(at: $0) }
            for square in passers {
                let old = origin(square)
                let fresh = !before.passedPawn(at: old)
                let location = squareName(square)
                for neighbor in current where abs(neighbor % 8 - square % 8) == 1 {
                    let gap = (square / 8 - neighbor / 8) * (pawn == "P" ? 1 : -1)
                    let wasAdjacent = abs(origin(neighbor) % 8 - old % 8) == 1
                    if gap == 1, fresh || !wasAdjacent || origin(neighbor) / 8 != old / 8 - (pawn == "P" ? 1 : -1),
                       st_inspect(after.native.state, UInt8(square)).defenders & (1 << neighbor) != 0 {
                        return "\(san) leaves \(side) with a passed pawn on \(location) protected by the pawn on \(squareName(neighbor))."
                    }
                    if abs(gap) <= 1, passers.contains(neighbor), fresh || !wasAdjacent {
                        return "\(san) leaves \(side) with connected passed pawns on \(location) and \(squareName(neighbor))."
                    }
                }
                if fresh { return "\(san) leaves \(side) with a passed pawn on \(location)." }
            }
            if !positiveOnly || pawn != moving,
               let lone = current.first(where: { isolated($0, in: current) && !isolated(origin($0), in: prior) }) {
                return "\(san) leaves \(side) with an isolated pawn on \(squareName(lone))."
            }
        }
        return positiveOnly ? nil : lostPawnSupport
    }

    /// Even a pawn that changes file on every advance must be able to
    /// reach a supporting square. Only mention lost support when a legal
    /// capture that did not already win the exchange can exploit it now.
    private var lostPawnSupport: String? {
        guard "Pp".contains(piece), let prior = before.afterPass else { return nil }
        let white = piece == "P"
        let board = after.pieces
        let step = white ? 1 : -1
        for target in board.indices where target / 8 == move.from / 8 + step && abs(target % 8 - move.from % 8) == 1 {
            guard target != move.to, board[target].isUppercase == white, !" Kk".contains(board[target]),
                  st_inspect(before.native.state, UInt8(target)).defenders & (1 << move.from) != 0,
                  !board.indices.contains(where: {
                      let advances = (target / 8 - $0 / 8) * step - 1
                      return board[$0] == piece && abs(abs(target % 8 - $0 % 8) - 1) <= advances
                  }),
                  let capture = after.legalMoves.first(where: {
                      $0.to == target && after.winsExchange($0, minimum: 1) &&
                          (!prior.legalMoves.contains($0) || prior.exchangeResult($0, minimum: 1) == .disproved)
                  }) else { continue }
            return "\(san) leaves \(name(target)) without pawn support against \(after.san(capture))."
        }
        return nil
    }
}
