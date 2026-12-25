/// An optional pause in a saved comparison. The full line remains available
/// for stepping and analysis. Material here describes the board, not a grade.
public struct ComparisonReplay: Equatable, Sendable {
    /// Absolute number of visible plies, including any combination prefix.
    public let stop: Int
    /// Net change for the side to move at the compared decision.
    public let materialChange: Int
    /// Exactly one rook for one opposing bishop or knight.
    public let isExchange: Bool

    public init?(position: Position, line: [String], from start: Int = 0) {
        guard line.indices.contains(start), line.count - start >= 4,
              let history = try? LabLine(initialFEN: position.fen, prefix: line),
              history.ended == nil, !history.claimable else { return nil }
        let boards = history.boards
        let moves = history.moves
        let decision = boards[start]
        let base = decision.balance(for: decision.turn)
        for index in start..<(moves.count - 2) {
            let move = moves[index]
            guard move.promotion != nil || boards[index].captures(move) else { continue }
            let after = boards[index + 1]
            let change = after.balance(for: decision.turn) - base
            guard abs(change) >= 2 else { continue }

            // Show the check evasion too. Require two quiet plies beyond
            // the pause and never skip a later check.
            let ply = index + (after.inCheck ? 2 : 1)
            guard moves.count - ply >= 2,
                  ((index + 1)..<(ply + 2)).allSatisfy({ !boards[$0].forcing(moves[$0]) }),
                  !boards[ply...].contains(where: \.inCheck) else { continue }

            // A quiet engine reply alone does not establish that the exchange
            // is over. Keep playing if a recapture or countercapture is unresolved.
            guard after.legalMoves.allSatisfy({ reply in
                if reply.promotion != nil || reply.to == move.to { return false }
                return !after.captures(reply) || after.exchangeResult(reply, minimum: 1) == .disproved
            }) else { continue }

            // A later pawn may add to this gain. If either side gives back
            // any of the apparent advantage, let the full line explain why.
            guard boards[(ply + 1)...].allSatisfy({ board in
                let later = board.balance(for: decision.turn) - base
                return change > 0 ? later >= change : later <= change
            }) else { return nil }
            stop = ply
            materialChange = change
            isExchange = abs(change) == 2 && !moves[start..<ply].contains(where: { $0.promotion != nil })
                && Self.exchangedRook(from: decision, to: boards[ply])
            return
        }
        return nil
    }

    private static func exchangedRook(from before: Position, to after: Position) -> Bool {
        var counts = [Character: Int]()
        for piece in before.pieces where piece != " " { counts[piece, default: 0] += 1 }
        for piece in after.pieces where piece != " " { counts[piece, default: 0] -= 1 }
        let missing = counts.filter { $0.value != 0 }
        return missing == ["R": 1, "b": 1] || missing == ["R": 1, "n": 1] ||
               missing == ["r": 1, "B": 1] || missing == ["r": 1, "N": 1]
    }
}
