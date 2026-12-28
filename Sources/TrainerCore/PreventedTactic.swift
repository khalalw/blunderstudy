extension MoveComment {
    /// Only consider empty squares the opponent can reach before the push.
    private var pawnGuards: (prior: Position, squares: [Int])? {
        guard !Task.isCancelled, "Pp".contains(piece), move.promotion == nil,
              !before.captures(move), !after.inCheck, let prior = before.afterPass else { return nil }
        let front = move.to + (before.turn == .white ? 8 : -8)
        let squares = [front - 1, front + 1].filter {
            abs($0 % 8 - move.to % 8) == 1 && before.pieces.indices.contains($0) &&
                before.pieces[$0] == " " && before.attacked($0, by: after.turn)
        }
        return squares.isEmpty ? nil : (prior, squares)
    }

    private func pawnReply(to threat: Move) -> (Position, Move)? {
        guard after.legalMoves.contains(threat) else { return nil }
        let challenged = after.playing(threat)
        let answer = Move(move.to, threat.to)
        guard challenged.legalMoves.contains(answer), challenged.winsExchange(answer, minimum: 1) else { return nil }
        return (challenged, answer)
    }

    /// Prefer an immediate pin or king fork to a pin after development.
    var prevention: String? {
        guard let (prior, squares) = pawnGuards else { return nil }
        var futurePin: String?
        for square in squares {
            for threat in prior.legalMoves where threat.to == square && "BbNn".contains(before.pieces[threat.from]) {
                let free = prior.playing(threat)
                let bishop = "Bb".contains(free.pieces[square])
                guard bishop || free.inCheck, let (challenged, answer) = pawnReply(to: threat) else { continue }
                // Developing the knight can block a defender that covers the
                // square now, so check the future pin before rejecting it.
                if futurePin == nil, bishop {
                    futurePin = pinAfterDevelopment(by: threat, answer: answer)
                }
                guard !free.legalMoves.contains(where: { $0.to == square }) else { continue }
                let shapes = TacticalShape.candidates(on: after, move: threat, after: challenged)
                for shape in TacticalShape.candidates(on: prior, move: threat, after: free)
                    where shape.attacker == square && shapes.contains(shape) {
                    let guardText = "\(san) guards \(squareName(square)), so the pawn can take"
                    if shape.skill == .pin, "Nn".contains(after.pieces[shape.first]),
                       "KkQq".contains(after.pieces[shape.second]),
                       free.afterPass?.legalMoves.contains(Move(square, shape.first)) == true {
                        return "\(guardText) a bishop trying to pin \(name(shape.first)) to \(name(shape.second))."
                    }
                    guard shape.skill == .fork, "Nn".contains(free.pieces[square]),
                          let king = free.checkedKing, shape.first == king || shape.second == king else { continue }
                    let target = shape.first == king ? shape.second : shape.first
                    let take = Move(square, target)
                    guard "QqRr".contains(after.pieces[target]), free.legalMoves.contains(where: { reply in
                        guard reply.from == king else { return false }
                        let next = free.playing(reply)
                        return next.legalMoves.contains(take) && next.winsExchange(take, minimum: 1)
                    }) else { continue }
                    return "\(guardText) a knight trying to fork \(name(king)) and \(name(target))."
                }
            }
        }
        return futurePin
    }

    /// A direct pawn attack takes precedence even when the caller is
    /// suppressing attack text. Only describe an otherwise quiet move.
    var knightEntry: String? {
        guard move.to / 8 == (before.turn == .white ? 2 : 5),
              let (prior, squares) = pawnGuards, let next = after.afterPass,
              !next.legalMoves.contains(where: { $0.from == move.to && next.captures($0) }) else { return nil }
        for threat in prior.legalMoves where squares.contains(threat.to) && "Nn".contains(before.pieces[threat.from]) {
            let free = prior.playing(threat)
            guard !free.inCheck, safeFromTrade(threat.to, in: free),
                  let (challenged, answer) = pawnReply(to: threat),
                  challenged.playing(answer).native.firstMate == nil else { continue }
            let side = before.turn == .white ? "White" : "Black"
            return "\(san) keeps \(name(threat.from)) from settling on \(squareName(threat.to)). " +
                "\(side) can now answer \(after.san(threat)) with \(challenged.san(answer))."
        }
        return nil
    }

    /// A queen may cover the knight but lose to a recapture. An even trade
    /// or an unresolved exchange makes the knight's stay too uncertain.
    private func safeFromTrade(_ square: Int, in board: Position) -> Bool {
        !board.legalMoves.contains { $0.to == square && board.exchangeResult($0, minimum: 0) != .disproved }
    }

    /// Compare developing immediately with the same setup after the pawn
    /// push. A hypothetical pass leaves the opponent's setup unchanged.
    private func pinAfterDevelopment(by bishop: Move, answer: Move) -> String? {
        let white = before.turn == .white
        let home = white ? 0 : 56
        guard let ready = after.afterPass else { return nil }
        for knight in before.legalMoves where (knight.from == home + 1 || knight.from == home + 6) &&
            "Nn".contains(before.pieces[knight.from]) && knight.to / 8 == (white ? 2 : 5) &&
            before.pieces[knight.to] == " " {
            guard !Task.isCancelled else { return nil }
            let line = [knight.uci, bishop.uci]
            guard let exposed = before.replay(line), !exposed[0].position.inCheck else { continue }
            let pinned = exposed[1].position
            let shapes = TacticalShape.candidates(on: exposed[0].position, move: bishop, after: pinned)
            guard let pin = shapes.first(where: {
                $0.skill == .pin && $0.attacker == bishop.to && $0.first == knight.to &&
                    "KkQq".contains(pinned.pieces[$0.second])
            }) else { continue }
            guard !pinned.legalMoves.contains(where: { $0.to == bishop.to }),
                  pinned.afterPass?.legalMoves.contains(Move(bishop.to, knight.to)) == true else { continue }

            guard let guarded = ready.replay(line + [answer.uci]) else { continue }
            let developed = guarded[0].position, challenged = guarded[1].position
            guard safeFromTrade(knight.to, in: developed), developed.native.firstMate == nil,
                  TacticalShape.candidates(on: developed, move: bishop, after: challenged).contains(pin),
                  challenged.winsExchange(answer, minimum: 1),
                  guarded[2].position.native.firstMate == nil else { continue }
            let side = white ? "White" : "Black"
            return "\(san) guards \(squareName(bishop.to)). If \(side) plays \(guarded[0].san), " +
                "a pin with \(guarded[1].san) would run into \(guarded[2].san)."
        }
        return nil
    }
}
