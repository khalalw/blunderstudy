import CBlunderstudy

extension MoveComment {
    var placement: String? {
        guard !Task.isCancelled, !after.inCheck, !before.captures(move), move.promotion == nil else { return nil }
        let replies = after.legalMoves
        func exposed(_ square: Int) -> Bool {
            replies.contains { $0.to == square && after.exchangeResult($0, minimum: 1) != .disproved }
        }
        guard !replies.isEmpty, !exposed(move.to) else { return nil }

        let white = before.turn == .white
        let rook: Character = white ? "R" : "r"
        let queen: Character = white ? "Q" : "q"
        let board = after.pieces
        var ideas: [String] = []
        if "Nn".contains(piece), let support = outpostSupport {
            ideas.append("puts the knight on an outpost supported by \(name(support))")
        }
        let seventh = move.to / 8 == (white ? 6 : 1)
        let rank = white ? "seventh" : "second"
        if piece == rook, seventh, move.from / 8 != move.to / 8 {
            ideas.append("brings the rook to the \(rank) rank")
        }
        let heavy = board.indices.filter { board[$0] == rook || board[$0] == queen }
        pairs: for a in heavy where board[a] == rook && !exposed(a) {
            for b in heavy where a != b && !exposed(b) {
                let file = a % 8 == b % 8
                guard file || (board[b] == rook && a / 8 == b / 8) else { continue }
                let step = file ? 8 : 1
                guard stride(from: min(a, b) + step, to: max(a, b), by: step).allSatisfy({ board[$0] == " " })
                else { continue }
                // The pair either came into line or another piece moved out of the way.
                if a == move.to || b == move.to {
                    guard file ? move.from % 8 != a % 8 : move.from / 8 != a / 8 else { continue }
                } else if !(min(a, b)..<max(a, b)).contains(move.from) || (file && move.from % 8 != a % 8) {
                    continue
                }
                if file {
                    let action = board[b] == rook ? "doubles the rooks" : "lines up the rook and queen"
                    let description = rookFile(a) ?? "\(squareName(a).prefix(1))-file"
                    ideas.append("\(action) on the \(description)")
                } else {
                    ideas.append("connects the rooks on \(squareName(a)) and \(squareName(b))")
                }
                break pairs
            }
        }
        if piece == rook, ideas.isEmpty, move.from % 8 != move.to % 8, let file = rookFile(move.to) {
            let location = seventh ? "keeps the rook on the \(rank) rank and shifts it to" : "puts the rook on"
            ideas.append("\(location) the \(file)")
        }
        return ideas.isEmpty ? nil : "\(san) \(ideas.joined(separator: " and "))."
    }

    private func rookFile(_ square: Int) -> String? {
        let own: Character = before.turn == .white ? "P" : "p"
        let pawns = stride(from: square % 8, to: 64, by: 8).map { after.pieces[$0] }.filter { "Pp".contains($0) }
        guard !pawns.contains(own) else { return nil }
        return "\(pawns.isEmpty ? "open" : "half-open") \(squareName(square).prefix(1))-file"
    }

    private var outpostSupport: Int? {
        let white = before.turn == .white
        let rank = move.to / 8
        guard (4...5).contains(white ? rank : 7 - rank) else { return nil }
        var support: Int?
        for square in after.pieces.indices where abs(square % 8 - move.to % 8) == 1 {
            let ahead = (square / 8 - rank) * (white ? 1 : -1)
            let pawn = after.pieces[square]
            if ahead > 0, pawn == (white ? "p" : "P") { return nil }
            if ahead == -1, pawn == (white ? "P" : "p"),
               st_inspect(after.native.state, UInt8(square)).pinned & (1 << square) == 0,
               after.legalMoves.allSatisfy({ reply in
                   reply.to != move.to || after.playing(reply).legalMoves.contains(Move(square, move.to))
               }) { support = square }
        }
        return support
    }
}
