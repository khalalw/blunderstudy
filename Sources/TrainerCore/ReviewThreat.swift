/// Describe a specific threat from the played move in a completed game.
/// The reply is an example from the played line, never an inferred game move.
public extension Game {
    func reviewThreat(at index: Int, analysis: GameAnalysis) -> String? {
        guard !Task.isCancelled, let mark = quality(at: index, analysis: analysis),
              [.best, .excellent, .good, .inaccuracy].contains(mark),
              let result = analysis.reportMove(at: index)?.assessment, result.scores?.usable == true,
              result.playedLine.first == moves[index].uci, result.playedLine.count >= 2,
              result.mateOpportunity == nil,
              result.reviewEvidence?.early.best.mate == nil, result.reviewEvidence?.late.best.mate == nil,
              result.reviewEvidence?.early.played.mate == nil, result.reviewEvidence?.late.played.mate == nil
        else { return nil }

        // Some matched reviews have no saved early line. The note only
        // describes a legal example, never consensus on the best defense.
        let prefix = result.playedLine.prefix(2)
        let root = positions[index]
        if let witness = result.witness, !witness.played.starts(with: prefix) { return nil }
        if result.reviewEvidence == nil {
            guard result.witness != nil, !root.isMatingLine(result.playedLine),
                  !root.isMatingLine(result.bestLine) else { return nil }
        }
        guard !root.inCheck, let steps = root.replay(Array(prefix)) else { return nil }
        let (after, move, played) = steps[0]
        let (defended, reply, defense) = steps[1]
        guard !after.inCheck, let pass = after.afterPass, !defended.legalMoves.isEmpty else { return nil }

        // A pass nominates a threat. At least one real legal alternative
        // must allow it, and the displayed reply must actually stop it.
        let replies = after.legalMoves.filter { $0 != reply }
        guard !replies.isEmpty else { return nil }
        let note: String
        if let mate = pass.mateInOne {
            guard root.mateInOne == nil, defended.mateInOne == nil else { return nil }
            let finish = pass.san(mate)
            let allows = replies.filter { after.playing($0).native.playing(mate)?.notation == finish }
            guard !allows.isEmpty else { return nil }
            let answer = allows.count == replies.count
                ? "Only \(defense) prevents mate in one."
                : "\(defense) stops it."
            note = "\(played) threatens \(finish). \(answer)"
        } else if let fork = pass.knightFork(from: move.to, after: after, reply: reply, defended: defended) {
            note = "\(played) threatens \(fork)"
        } else {
            return nil
        }
        guard !Task.isCancelled, var history = try? LabLine(start: positions[0], moves: Array(moves.prefix(index + 1))),
              history.ended == nil, !history.claimable, history.intendedClaims.isEmpty else { return nil }
        history.append(reply)
        guard history.ended == nil, !history.claimable else { return nil }
        return note
    }
}

private extension Position {
    var mateInOne: Move? {
        legalMoves.first { move in
            let next = playing(move)
            return next.inCheck && next.legalMoves.isEmpty
        }
    }

    // Require new targets and a profitable legal capture on each attacked
    // major piece. For checks the same target must survive every evasion.
    func forkTargets(for jump: Move) -> [Int] {
        guard "Nn".contains(pieces[jump.from]), let step = native.playing(jump) else { return [] }
        let fork = Position(step.board)
        let replies = fork.legalMoves
        guard !replies.isEmpty, !replies.contains(where: { $0.to == jump.to }) else { return [] }
        let targets = fork.newTargets(after: self).filter { "RrQq".contains(fork.pieces[$0]) }
        func profitable(_ target: Int, on board: Position) -> Bool {
            let take = Move(jump.to, target)
            return board.legalMoves.contains(take) && board.winsExchange(take, minimum: 2)
        }
        if let king = fork.checkedKing {
            guard knightAttacks(king, from: jump.to), replies.allSatisfy({ $0.from == king }) else { return [] }
            for target in targets where replies.allSatisfy({ profitable(target, on: fork.playing($0)) }) {
                return [king, target]
            }
        } else if targets.count >= 2, let pass = fork.afterPass {
            let attacked = targets.filter { profitable($0, on: pass) }
            if attacked.count == 2 { return attacked }
        }
        return []
    }

    func knightAttacks(_ square: Int, from origin: Int) -> Bool {
        abs(square % 8 - origin % 8) * abs(square / 8 - origin / 8) == 2
    }

    func knightFork(from square: Int, after: Position, reply: Move, defended: Position) -> String? {
        guard "Nn".contains(pieces[square]) else { return nil }
        let defense = after.san(reply)
        for jump in legalMoves where jump.from == square {
            let targets = forkTargets(for: jump)
            guard !targets.isEmpty else { continue }
            // Require a concrete escape or refutation, never just a failed
            // exchange search. A legal fork can still lose the knight.
            let answer: String
            if reply.to == square || !defended.legalMoves.contains(jump) {
                answer = "\(defense) prevents it."
            } else if targets.contains(reply.from), !knightAttacks(reply.to, from: jump.to) {
                answer = "\(defense) moves the \(targetName(reply.from)) out of reach."
            } else {
                let attempt = defended.playing(jump)
                guard let capture = attempt.legalMoves.first(where: { $0.to == jump.to }) else { continue }
                answer = "After \(defense), \(defended.san(jump)) allows \(attempt.san(capture))."
            }
            let fork = san(jump)
            guard after.legalMoves.contains(where: { move in
                guard move != reply else { return false }
                let board = after.playing(move)
                return targets.allSatisfy { board.pieces[$0] == pieces[$0] }
                    && board.native.playing(jump)?.notation == fork && board.forkTargets(for: jump) == targets
            }) else { continue }
            let victims = targets.map { "\(targetName($0)) on \(squareName($0))" }.joined(separator: " and ")
            return "\(fork), forking the \(victims). \(answer)"
        }
        return nil
    }

    func targetName(_ square: Int) -> String {
        switch pieces[square].lowercased() {
        case "k": "king"
        case "q": "queen"
        default: "rook"
        }
    }
}
