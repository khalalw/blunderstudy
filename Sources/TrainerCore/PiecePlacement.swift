extension MoveComment {
    var placement: String? {
        guard !Task.isCancelled, !after.inCheck, !before.captures(move), move.promotion == nil else { return nil }
        let replies = after.legalMoves
        func exposed(_ square: Int) -> Bool {
            after.canTakeAttacker(square, replies: replies)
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
        if piece == rook, ideas.isEmpty, let file = rookFile(move.to) {
            if move.from % 8 != move.to % 8 {
                let location = seventh ? "keeps the rook on the \(rank) rank and shifts it to" : "puts the rook on"
                ideas.append("\(location) the \(file)")
            } else if let partner = doublingRook(replies: replies) {
                ideas.append("clears \(squareName(move.from)) for \(name(partner)), preparing to double on the \(file)")
            }
        }
        return ideas.isEmpty ? nil : "\(san) \(ideas.joined(separator: " and "))."
    }

    /// The route must work on the current board and survive at least one
    /// legal reply without either rook losing material on its square.
    private func doublingRook(replies: [Move]) -> Int? {
        let advances = before.turn == .white ? move.to > move.from : move.to < move.from
        guard advances, let next = after.afterPass, after.native.firstMate == nil else { return nil }
        let path = stride(from: move.from, through: move.to, by: before.turn == .white ? 8 : -8)
        func safe(_ doubled: Position) -> Bool {
            let captures = doubled.legalMoves
            return !doubled.canTakeAttacker(move.from, replies: captures) &&
                !doubled.canTakeAttacker(move.to, replies: captures) && doubled.native.firstMate == nil
        }
        for follow in next.legalMoves where follow.to == move.from && follow.from / 8 == move.from / 8 &&
            after.pieces[follow.from] == piece && !after.canTakeAttacker(follow.from, replies: replies) {
            guard safe(next.playing(follow)) else { continue }
            for reply in replies where !path.contains(reply.to) {
                guard !Task.isCancelled else { return nil }
                let board = after.playing(reply)
                if board.legalMoves.contains(follow), safe(board.playing(follow)) { return follow.from }
            }
        }
        return nil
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
               after.pinner(of: square) == nil,
               after.captures(of: move.to, among: after.legalMoves).allSatisfy({
                   $0.recapturers.contains(square)
               }) { support = square }
        }
        return support
    }
}
