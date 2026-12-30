extension MoveComment {
    /// Compare the same pawn pushes in both orders. Each line establishes
    /// which side gets a passed pawn. The game result can still vary.
    var pawnBreakTiming: String? {
        guard !Task.isCancelled, "Pp".contains(piece), !after.inCheck,
              after.pieces.allSatisfy({ " KkPp".contains($0) }), let prior = before.afterPass else { return nil }
        let replies = after.legalMoves
        guard !after.canTakeAttacker(move.to, replies: replies) else { return nil }
        let side = before.turn == .white ? "White" : "Black"
        let other = before.turn == .white ? "Black" : "White"
        for push in replies where "Pp".contains(after.pieces[push.from]) && !after.captures(push) {
            guard !Task.isCancelled else { return nil }
            guard abs(push.to % 8 - move.to % 8) == 1, push.promotion == nil else { continue }
            let take = Move(move.to, push.to)
            let advanced = after.playing(push)
            guard advanced.legalMoves.contains(take), advanced.winsExchange(take, minimum: 1),
                  advanced.playing(take).passedPawn(at: push.to) else { continue }
            let past = push.to + (after.turn == .white ? 8 : -8)
            guard after.pieces.indices.contains(past),
                  let late = prior.replay([push.uci, move.uci, Move(push.to, past).uci]),
                  late[2].position.passedPawn(at: past),
                  !late[2].position.attacked(past, by: before.turn) else { continue }
            let only = before.legalMoves.allSatisfy { otherMove in
                otherMove == move || !before.playing(otherMove).attacked(push.to, by: before.turn)
            }
            let start = only ? "Only \(san)" : san
            return "\(start) covers \(squareName(push.to)). After \(after.san(push)), \(advanced.san(take)) gives \(side) a passed pawn. " +
                "If \(other) plays \(late[0].san) first, \(late[1].san) allows \(late[2].san), giving \(other) a passed pawn instead."
        }
        return nil
    }

    /// The defender can still catch the new piece on the promotion move.
    /// Count only a clear, uninterrupted advance, never a game result.
    var pawnRace: String? {
        let board = after.pieces
        guard !Task.isCancelled, board.lazy.filter({ $0 != " " }).prefix(4).count == 3,
              let pawn = board.firstIndex(where: { "Pp".contains($0) }),
              let king = board.firstIndex(of: "K"), let blackKing = board.firstIndex(of: "k"),
              !after.legalMoves.isEmpty else { return nil }
        let white = board[pawn] == "P"
        let defender = white ? blackKing : king
        let defenderMoves = (after.turn == .black) == white
        let goal = pawn % 8 + (white ? 56 : 0)
        let step = white ? 8 : -8
        let target = squareName(goal)
        let hunter = "the king on \(squareName(defender))"
        if defenderMoves, after.legalMoves.contains(Move(defender, pawn)) {
            guard !positiveOnly else { return nil }
            return "\(san) lets \(hunter) take the pawn on \(squareName(pawn)) immediately."
        }
        guard stride(from: pawn + step, through: goal, by: step).allSatisfy({ board[$0] == " " }) else { return nil }
        func distance(_ square: Int) -> Int {
            max(abs(square % 8 - goal % 8), abs(square / 8 - goal / 8))
        }
        let pushes = min(5, distance(pawn)) // A clear first double step saves one turn.
        if pushes == 1, !defenderMoves {
            let promotion = Move(pawn, goal, "q")
            guard after.legalMoves.contains(promotion) else { return nil }
            let promoted = after.playing(promotion)
            if !promoted.inCheck, promoted.legalMoves.isEmpty { return nil }
        }
        if distance(defender) > pushes + (defenderMoves ? 1 : 0) {
            let count = pushes == 1 ? "one push" : "\(pushes) pushes"
            if positiveOnly {
                return defenderMoves ? "After \(san), \(hunter) is too far away to catch the pawn if it advances straight to \(target) in \(count)." : nil
            }
            return "\(san) leaves \(hunter) too far away to catch the pawn if it advances straight to \(target) in \(count)."
        }

        // Inside the square, distance alone is insufficient. Replay one
        // legal route against the fastest pushes, with the other king fixed.
        guard !positiveOnly || !defenderMoves else { return nil }
        var position = after
        var square = pawn
        for _ in 0..<(2 * pushes + 1) {
            guard !Task.isCancelled else { return nil }
            let moves = position.legalMoves
            if (position.turn == .black) == white {
                if moves.contains(where: { $0.to == square }) {
                    if square == goal {
                        return "\(san) lets \(hunter) reach \(target) in time to capture the new queen if the pawn pushes straight through."
                    }
                    return "\(san) lets \(hunter) catch the pawn on \(squareName(square)) if it keeps advancing."
                }
                guard square != goal, let approach = moves.min(by: { distance($0.to) < distance($1.to) })
                else { return nil }
                position = position.playing(approach)
            } else {
                guard let push = moves.filter({ $0.from == square && ($0.promotion == nil || $0.promotion == "q") })
                    .min(by: { distance($0.to) < distance($1.to) }) else { return nil }
                position = position.playing(push)
                square = push.to
            }
        }
        return nil
    }
}
