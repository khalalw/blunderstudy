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
                    let openFile = rookFile(a)
                    let front = white ? max(a, b) : min(a, b)
                    if board[b] == rook, openFile != nil, let next = after.afterPass,
                       let attack = pawnAttack(from: front, among: next.legalMoves) {
                        ideas.append("\(action) against \(name(attack.to))")
                    } else {
                        let description = openFile ?? "\(squareName(a).prefix(1))-file"
                        ideas.append("\(action) on the \(description)")
                    }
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
            } else if let plan = doublingPlan(replies: replies) {
                let aim = plan.target.map { "against \(name($0))" } ?? "on the \(file)"
                ideas.append("clears \(squareName(move.from)) for \(name(plan.partner)), preparing to double \(aim)")
            }
        }
        return ideas.isEmpty ? nil : "\(san) \(ideas.joined(separator: " and "))."
    }

    private func pawnAttack(from rook: Int, among moves: [Move]) -> Move? {
        let white = before.turn == .white
        let pawn: Character = white ? "p" : "P"
        return moves.first {
            $0.from == rook && $0.to % 8 == rook % 8 && (white ? $0.to > rook : $0.to < rook) &&
                after.pieces[$0.to] == pawn
        }
    }

    /// The route must work on the current board and survive at least one
    /// legal reply without either rook losing material on its square.
    private func doublingPlan(replies: [Move]) -> (partner: Int, target: Int?)? {
        let white = before.turn == .white
        let advances = white ? move.to > move.from : move.to < move.from
        guard advances, let next = after.afterPass, after.native.firstMate == nil else { return nil }
        let path = stride(from: move.from, through: move.to, by: white ? 8 : -8)
        let moves = next.legalMoves
        let attack = pawnAttack(from: move.to, among: moves)
        func safe(_ doubled: Position) -> Bool {
            let captures = doubled.legalMoves
            return !doubled.canTakeAttacker(move.from, replies: captures) &&
                !doubled.canTakeAttacker(move.to, replies: captures) && doubled.native.firstMate == nil
        }
        var fallback: Int?
        for follow in moves where follow.to == move.from && follow.from / 8 == move.from / 8 &&
            after.pieces[follow.from] == piece && !after.canTakeAttacker(follow.from, replies: replies) {
            guard safe(next.playing(follow)) else { continue }
            for reply in replies where !path.contains(reply.to) {
                guard !Task.isCancelled else { return nil }
                let board = after.playing(reply)
                guard board.legalMoves.contains(follow) else { continue }
                let doubled = board.playing(follow)
                guard safe(doubled) else { continue }
                guard let attack else { return (follow.from, nil) }
                // One reply may move or shield the pawn while another leaves it under pressure.
                if doubled.pieces[attack.to] == after.pieces[attack.to], doubled.legalThreats(to: attack.to).contains(attack) {
                    return (follow.from, attack.to)
                }
                if fallback == nil { fallback = follow.from }
            }
        }
        return fallback.map { ($0, nil) }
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
