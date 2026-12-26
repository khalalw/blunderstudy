/// A pass nominates a threat. Check it against legal replies and any saved
/// evidence before describing it in the finished game.
public extension Game {
    func reviewThreat(at index: Int, analysis: GameAnalysis?, refuted: Set<Move> = []) -> String? {
        guard !Task.isCancelled, moves.indices.contains(index), analysis?.disputed(index) != true,
              analysis?.hasEnding(at: index) != true, analysis == nil || analysis?.gameID == (legacyKey ?? id)
        else { return nil }
        return ReviewAction(game: self, index: index, result: analysis?.reportMove(at: index)?.assessment)
            .threat(refuted: refuted)
    }
}

extension ReviewAction {
    func threat(refuted: Set<Move>) -> String? {
        let root = before, after = self.after
        guard !after.inCheck, let pass = after.afterPass else { return nil }
        let defense: ExplanationLine.Step?
        let mating: Bool
        let continuations: [[String]]
        if alternative != nil {
            guard let best = proof?.best, let reply = best.reply else { return nil }
            defense = reply
            mating = (result?.reviewEvidence?.early.best.mate ?? 0) > 0 &&
                (result?.reviewEvidence?.late.best.mate ?? 0) > 0
            continuations = [result?.bestLine, result?.witness?.best].compactMap { $0 }
        } else if let result {
            defense = result.reviewReply(at: root)
            mating = (result.reviewEvidence?.early.played.mate ?? 0) > 0 &&
                (result.reviewEvidence?.late.played.mate ?? 0) > 0
            continuations = [result.playedLine, result.witness?.played].compactMap { $0 }
            guard result.scores?.usable == true, result.exactReview != true, result.trainingGrade != .miss,
                  result.playedLine.first == move.uci, result.witness == nil || defense != nil,
                  mating || (result.mateOpportunity == nil &&
                    result.reviewEvidence?.early.best.mate == nil && result.reviewEvidence?.late.best.mate == nil &&
                    result.reviewEvidence?.early.played.mate == nil && result.reviewEvidence?.late.played.mate == nil)
            else { return nil }
        } else {
            defense = nil
            mating = false
            continuations = []
        }
        let map = ThreatMap(after, previous: root)
        let note = MoveComment(before: root, move: move, after: after)
        let fresh = map.threats.filter {
            $0.isNew && after.pieces[$0.move.from].isUppercase == (root.turn == .white) &&
                ($0.mateSAN != nil || (!refuted.contains($0.move) && note.createsAttack($0)))
        }
        guard !fresh.isEmpty || (result != nil && "Nn".contains(after.pieces[move.to])),
              var history = try? LabLine(start: game.positions[0], moves: Array(game.moves.prefix(index)) + [move]),
              history.ended == nil, !history.claimable, history.intendedClaims.isEmpty else { return nil }

        if let defense {
            history.append(defense.move)
            guard history.ended == nil, !history.claimable else { return nil }
        }
        let replies = after.legalMoves
        for mate in fresh {
            guard let finish = mate.mateSAN else { continue }
            let allows = replies.filter { after.playing($0).native.playing(mate.move)?.notation == finish }
            guard !allows.isEmpty else { continue }
            guard let defense, !mating else { return sentence("threatens mate with \(finish).") }
            guard !allows.contains(defense.move), !defense.position.legalMoves.contains(where: {
                defense.position.san($0).hasSuffix("#")
            }) else { return nil }
            let only = allows.count == replies.count - 1 ? "only " : ""
            return "\(san) threatens \(finish), which \(only)\(defense.san) stops."
        }
        guard !mating, replies.count > 1, !map.incomplete,
              !fresh.contains(where: { $0.mateSAN != nil }) else { return nil }
        func allowsCapture(_ candidate: ThreatMap.Threat, ignoring defense: Move) -> Bool {
            replies.contains { reply in
                reply != defense && reply.from != candidate.target && reply.to != candidate.move.from &&
                    after.playing(reply).winsExchange(candidate.move, minimum: 1)
            }
        }
        // Without analysis, name the observed attack when the target moved
        // away in the game. This says nothing about the quality of either move.
        if result == nil, alternative == nil, game.moves.indices.contains(index + 1) {
            let next = game.moves[index + 1]
            guard let attack = fresh.first(where: { $0.target == next.from && allowsCapture($0, ignoring: next) })
            else { return nil }
            return "Attacks the \(TacticalOpportunity.role(after.pieces[attack.target])) on \(squareName(attack.target))."
        }
        guard let defense else { return nil }
        let reply = defense.move
        let tried = continuations.compactMap {
            $0.dropFirst(2).first.flatMap(defense.position.parse)
        }
        if let fork = pass.knightFork(from: move.to, after: after, reply: reply,
                                      defended: defense.position, refuted: refuted.union(tried)) {
            return "\(san) threatens \(fork)"
        }
        guard !fresh.isEmpty, let proof else { return nil }
        // A profitable exchange on one square can still be a trap. Require
        // the payoff in both lines or a reply that actually saves the target.
        let target: Int
        if let take = proof.reviewAttack {
            guard !refuted.contains(take.move) else { return nil }
            target = take.target
        } else {
            guard defense.target == nil, !defense.position.inCheck else { return nil }
            let saved = ThreatMap(defense.position)
            guard !saved.incomplete, let attack = fresh.first(where: { candidate in
                let square = candidate.target
                let destination = reply.from == square ? reply.to : square
                guard !saved.candidates.contains(where: { $0.target == destination }),
                      proof.best.early.steps.dropFirst(2).first?.target != square,
                      proof.best.late.steps.dropFirst(2).first?.target != square,
                      reply.from == square || saved.inspect(square)?.defenders.contains(reply.to) == true
                else { return false }
                return allowsCapture(candidate, ignoring: reply)
            }) else { return nil }
            target = attack.target
        }
        return sentence("threatens the \(TacticalOpportunity.role(after.pieces[target])) on \(squareName(target)).")
    }
}

private extension Position {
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

    func knightFork(from square: Int, after: Position, reply: Move, defended: Position, refuted: Set<Move>) -> String? {
        guard "Nn".contains(pieces[square]) else { return nil }
        let defense = after.san(reply)
        for jump in legalMoves where jump.from == square && !refuted.contains(jump) {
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
                let role = TacticalOpportunity.role(attempt.pieces[capture.from])
                answer = "\(defense) lets the \(role) take the knight with \(attempt.san(capture))."
            }
            let fork = san(jump)
            guard after.legalMoves.contains(where: { move in
                guard move != reply else { return false }
                let board = after.playing(move)
                return targets.allSatisfy { board.pieces[$0] == pieces[$0] }
                    && board.native.playing(jump)?.notation == fork && board.forkTargets(for: jump) == targets
            }) else { continue }
            let victims = targets.map { "the \(targetName($0))" }.joined(separator: " and ")
            return "\(fork), forking \(victims), but \(answer)"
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
