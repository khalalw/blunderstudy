extension MoveComment {
    /// Replay the same entry before and after the push. Prefer a concrete
    /// pin or fork over a knight foothold on either of the pawn's diagonals.
    var prevention: String? {
        guard !Task.isCancelled, "Pp".contains(piece), move.promotion == nil,
              !before.captures(move), !after.inCheck, let prior = before.afterPass else { return nil }
        let front = move.to + (before.turn == .white ? 8 : -8)
        var knightEntry: String?
        var futurePin: String?
        for square in [front - 1, front + 1] where abs(square % 8 - move.to % 8) == 1 {
            guard before.pieces.indices.contains(square), before.pieces[square] == " ",
                  before.attacked(square, by: after.turn) else { continue }
            for threat in prior.legalMoves where threat.to == square && "BbNn".contains(before.pieces[threat.from]) {
                guard after.legalMoves.contains(threat) else { continue }
                let challenged = after.playing(threat)
                let answer = Move(move.to, square)
                guard challenged.legalMoves.contains(answer), challenged.winsExchange(answer, minimum: 1) else { continue }
                let free = prior.playing(threat)
                let captures = free.legalMoves.filter { $0.to == square }
                if "Nn".contains(free.pieces[square]), !free.inCheck {
                    // A queen may already cover the square but lose to a recapture.
                    // An even trade or an incomplete exchange rules out the claim.
                    guard knightEntry == nil, square / 8 == (before.turn == .white ? 3 : 4),
                          captures.allSatisfy({ free.exchangeResult($0, minimum: 0) == .disproved }),
                          challenged.playing(answer).native.firstMate == nil else { continue }
                    let side = before.turn == .white ? "White" : "Black"
                    knightEntry = "\(san) keeps \(name(threat.from)) from settling on \(squareName(square)). " +
                        "\(side) can now answer \(after.san(threat)) with \(challenged.san(answer))."
                    continue
                }
                // Developing the knight can block a defender that covers the
                // square now, so check the future pin before rejecting it.
                if futurePin == nil, "Bb".contains(free.pieces[square]) {
                    futurePin = pinAfterDevelopment(by: threat, answer: answer)
                }
                guard captures.isEmpty else { continue }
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
        return futurePin ?? knightEntry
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
            guard !developed.canTakeAttacker(knight.to), developed.native.firstMate == nil,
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
