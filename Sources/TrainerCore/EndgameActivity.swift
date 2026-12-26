import CBlunderstudy

extension MoveComment {
    var endgameActivity: String? {
        guard !Task.isCancelled, after.labEnding, !after.deadMaterial, move.promotion == nil,
              !"Pp".contains(piece), !("Kk".contains(piece) && abs(move.from - move.to) == 2) else { return nil }
        let replies = after.legalMoves
        guard !replies.isEmpty, !replies.contains(where: {
            $0.to == move.to && after.exchangeResult($0, minimum: 1) != .disproved
        }) else { return nil }
        if let middle = LabLesson.Example.opposition(before: before, move: move, after: after) {
            return "\(san) takes the opposition across \(squareName(middle)). Neither king can step there."
        }

        let board = after.pieces
        let pawns = board.indices.filter { "Pp".contains(board[$0]) }
        let passed = pawns.filter { after.passedPawn(at: $0) }
        for square in passed {
            let white = board[square] == "P"
            let own = white == (before.turn == .white)
            let step = white ? 8 : -8
            let pawn = "\(white ? "White" : "Black")’s passed pawn on \(squareName(square))"
            if !own, move.to == square + step {
                return "\(san) puts the \(role) directly in front of \(pawn), blocking its advance."
            }
            if "Rr".contains(piece), move.to % 8 == square % 8, move.from % 8 != square % 8,
               (square - move.to) * step > 0 {
                let ray = st_inspect(after.native.state, UInt8(square))
                if (own ? ray.defenders : ray.attackers) & (1 << move.to) != 0 {
                    return "\(san) puts the rook behind \(pawn)."
                }
            }
            let goal = square % 8 + (white ? 56 : 0)
            if !own, goal == move.to, abs(square - goal) <= 16 {
                return "\(san) occupies \(squareName(goal)), the promotion square for \(pawn)."
            }
            if abs(square - goal) <= 16, board[goal] == " ", !before.attacked(goal, by: before.turn),
               after.afterPass?.legalMoves.contains(Move(move.to, goal)) == true,
               replies.filter({ $0.to == goal && $0.promotion != nil }).allSatisfy({
                   after.playing($0).legalMoves.contains(Move(move.to, goal))
               }) {
                return "\(san) covers \(squareName(goal)), the promotion square for \(pawn)."
            }
            if own, move.to != square + step,
               st_inspect(after.native.state, UInt8(square)).defenders & (1 << move.to) != 0,
               st_inspect(before.native.state, UInt8(square)).defenders & (1 << move.from) == 0 {
                return "\(san) supports \(pawn)."
            }
        }

        guard "Kk".contains(piece), !before.captures(move) else { return nil }
        func distance(_ a: Int, _ b: Int) -> Int { max(abs(a % 8 - b % 8), abs(a / 8 - b / 8)) }
        let closer = pawns.filter {
            distance(move.to, $0) < distance(move.from, $0) &&
                abs(move.to % 8 - $0 % 8) <= abs(move.from % 8 - $0 % 8) &&
                abs(move.to / 8 - $0 / 8) <= abs(move.from / 8 - $0 / 8)
        }
        func priority(_ square: Int) -> Int {
            let friendly = board[square].isUppercase == (before.turn == .white)
            return distance(move.to, square) * 4 + (passed.contains(square) ? 0 : 2) + (friendly ? 1 : 0)
        }
        guard let target = closer.min(by: { priority($0) < priority($1) }),
              distance(move.to, target) <= (passed.contains(target) ? 3 : 2) else { return nil }
        let white = board[target] == "P"
        let own = white == (before.turn == .white)
        guard !own || move.to != target + (white ? 8 : -8) else { return nil }
        let pawn = "\(white ? "White" : "Black")’s \(passed.contains(target) ? "passed " : "")pawn on \(squareName(target))"
        if distance(move.to, target) == 1 {
            return "\(san) brings the king next to \(pawn)."
        }
        return "\(san) brings the king closer to \(pawn)."
    }
}
