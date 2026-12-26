extension MoveComment {
    /// The caller supplies the standard-start history up to, but excluding,
    /// this move. A piece on a home square may have returned or been replaced.
    func openingPrinciple(history: [Move]) -> String? {
        guard !Task.isCancelled, history.count < 20, !before.inCheck, !after.inCheck,
              move.promotion == nil, !"Kk".contains(piece) else { return nil }
        let white = before.turn == .white
        let own = white ? "White" : "Black", other = white ? "Black" : "White"
        // Even a legal capture or queen chase can walk into mate or
        // leave another piece hanging. Don't suggest it in that case.
        func hasCounterplay(_ board: Position) -> Bool {
            board.legalMoves.contains {
                (board.captures($0) && board.winsExchange($0, minimum: 1)) ||
                    board.native.playing($0)?.notation.hasSuffix("#") == true
            }
        }
        if !positiveOnly, !before.captures(move), "BbNn".contains(piece),
           let reply = after.legalMoves.first(where: { $0.to == move.to && after.winsExchange($0, minimum: 1) }) {
            guard !hasCounterplay(after.playing(reply)) else { return nil }
            return "\(san) lets \(other) take the \(role) with \(after.san(reply))."
        }
        let home = white ? 0 : 56, theirs = 56 - home
        func untouched(_ square: Int) -> Bool {
            !history.contains { $0.from == square || $0.to == square }
        }
        func developing(_ candidate: Move, on board: Position) -> Bool {
            "BbNn".contains(board.pieces[candidate.from]) && untouched(candidate.from) &&
                candidate.from / 8 == (board.turn == .white ? 0 : 7) && candidate.to / 8 != candidate.from / 8
        }
        // Verify the attack with a legal capture. A pinned knight may appear
        // to chase the queen, and an undefended attacker may just be lost.
        func attacksQueen(_ attacker: Int, _ queen: Int, on board: Position) -> Bool {
            guard board.attacked(queen, by: board.turn == .white ? .black : .white),
                  board.afterPass?.legalMoves.contains(Move(attacker, queen)) == true else { return false }
            return !hasCounterplay(board)
        }
        if !positiveOnly, "Qq".contains(piece) {
            guard !after.legalMoves.contains(where: { $0.to == move.to }) else { return nil }
            let replies = after.legalMoves.filter { after.pieces[$0.to] == " " }
            for minor in [true, false] {
                for reply in replies where minor ? developing(reply, on: after) : "Pp".contains(after.pieces[reply.from]) {
                    let next = after.playing(reply)
                    guard attacksQueen(reply.to, move.to, on: next) else { continue }
                    let action = minor ? "develop the \(TacticalOpportunity.role(after.pieces[reply.from])) and " : ""
                    return "\(san) lets \(other) \(action)attack the queen with \(after.san(reply))."
                }
            }
        }
        guard !before.captures(move) else { return nil }
        if developing(move, on: before),
           let queen = after.pieces.firstIndex(of: white ? "q" : "Q"),
           attacksQueen(move.to, queen, on: after) {
            return "\(san) develops the \(role) and attacks the queen on \(squareName(queen))."
        }
        guard !positiveOnly else { return nil }
        func waiting(_ rank: Int) -> [Int] {
            [1, 2, 5, 6].map { rank + $0 }.filter { $0 != move.from && untouched($0) }
        }
        let idle = waiting(home)
        if "NnBbQq".contains(piece), history.contains(where: { $0.to == move.from }),
           let square = idle.first {
            return "\(san) moves the \(role) again while \(name(square)) has yet to move."
        }
        guard !developing(move, on: before) else { return nil }
        if after.pieces[home + 4] == (white ? "K" : "k"),
           let castle = history.first(where: { $0.from == theirs + 4 }),
           abs(castle.from - castle.to) == 2, after.pieces[castle.to] == (white ? "k" : "K") {
            return "\(san) leaves \(own)’s king on \(squareName(home + 4)) while \(other) has already castled."
        }
        let rivals = waiting(theirs)
        if idle.count >= rivals.count + 2, after.pieces.filter({ "NnBb".contains($0) }).count == 8 {
            return "\(san) leaves \(own) with \(idle.count) minor pieces still to develop, compared with \(rivals.count) for \(other)."
        }
        return nil
    }
}
