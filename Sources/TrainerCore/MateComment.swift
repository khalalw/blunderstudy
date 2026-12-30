extension MoveComment {
    var uncoveredCheck: String? {
        guard let king = after.checkedKing, !after.legalMoves.isEmpty else { return nil }
        let checkers = after.attackers(to: king, by: before.turn)
        guard let first = checkers.first else { return nil }
        if checkers.count == 2 {
            return "\(san) gives double check with \(name(first)) and \(name(checkers[1])). The king must move."
        }
        // An uncovered checker stayed put. This includes en passant but
        // excludes a rook that moved to its checking square by castling.
        guard before.pieces[first] == after.pieces[first] else { return nil }
        return "\(san) uncovers a check from \(name(first))."
    }

    var checkmate: String? {
        guard let king = after.checkedKing, after.legalMoves.isEmpty else { return nil }
        let checkers = after.attackers(to: king, by: before.turn)
        guard let first = checkers.first else { return nil }
        if checkers.count == 2 {
            return "\(san) is checkmate. The double check from \(name(first)) and \(name(checkers[1])) leaves the king no safe square."
        }

        let pieces = after.pieces
        let nearby = pieces.indices.filter {
            max(abs($0 / 8 - king / 8), abs($0 % 8 - king % 8)) == 1
        }
        let blocked = nearby.filter { pieces[$0] != " " && pieces[$0].isUppercase == (after.turn == .white) }
        let side = after.turn == .white ? "White" : "Black"
        let checker = "The \(TacticalOpportunity.role(pieces[first])) on \(squareName(first))"
        if "Nn".contains(pieces[first]), blocked == nearby {
            return "\(san) is smothered mate. \(checker) checks the king, boxed in by \(side)’s own pieces."
        }
        let exits = nearby.filter { $0 / 8 != king / 8 }
        if "RrQq".contains(pieces[first]), king / 8 == (after.turn == .white ? 0 : 7), first / 8 == king / 8,
           let last = exits.last, exits.allSatisfy({ pieces[$0] == (after.turn == .white ? "P" : "p") }) {
            let squares = exits.dropLast().map(squareName).joined(separator: ", ") + " and " + squareName(last)
            return "\(san) is back-rank mate. \(checker) covers the rank, and \(side)’s pawns block \(squares)."
        }
        if nearby.contains(first), after.attacked(first, by: before.turn) {
            return "\(san) is checkmate. \(checker) is protected, and the king on \(squareName(king)) has no escape."
        }
        let escape = blocked.isEmpty ? "covered" : "blocked or covered"
        return "\(san) is checkmate. \(checker) gives check, and every square next to the king on \(squareName(king)) is \(escape)."
    }
}
