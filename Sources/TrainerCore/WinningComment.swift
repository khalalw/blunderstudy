extension MoveComment {
    /// The same move can have a saved continuation, a different continuation
    /// in the game, and a shorter one in a published exercise. Never combine them.
    func winningIdea(_ facts: MoveExplanation, through revealed: Int? = nil) -> String? {
        let line = facts.best
        let visible = revealed ?? .max
        guard visible > 0, line.first.move == move, facts.root == before else { return nil }
        if let mate = checkmate { return mate }
        let finishLine = line.mates(forMover: true) && line.late.steps.count <= visible
            ? line.late.steps.dropFirst().map(\.move) : nil
        if let idea = matingClearance(matching: finishLine) { return idea }
        if line.mates(forMover: true), line.late.steps.count <= visible, after.inCheck || line.shared.count > 3 {
            if line.shared.count == 3, line.shared[2].san.hasSuffix("#") {
                return finish(reply: line.shared[1], last: line.shared[2], inGame: false)
            }
            if let last = line.late.steps.last, line.late.steps.count == line.shared.count {
                if let reply = line.reply, reply.move.to == move.to, reply.change < 0, move.promotion == nil {
                    return "\(san) offers the \(role). After \(reply.san), this line ends in mate with \(last.san)."
                }
                return "In this line, \(san) sets up checkmate with \(last.san)."
            }
        }
        if let (_, tactic) = facts.reviewShape {
            let idea: String
            if let pinned = tactic.pinnedSquare, before.captures(move), "Pp".contains(after.pieces[pinned]) {
                // A verified pin can win the piece behind a pawn. Keep that
                // tactic without listing the pawn as another target.
                idea = tactic.attacker == move.to ? "\(san) sets up a pin." : "\(san) uncovers a pin by \(name(tactic.attacker))."
            } else {
                idea = tactic.attacker == move.to ? tactic.practiceIdea :
                    "After \(san), \(name(tactic.attacker)) \(tactic.action)"
            }
            // Both searches prove the tactic, but can choose different defenses.
            // A revealed puzzle shows one of them. Review needs a shared reply.
            if (revealed ?? line.shared.count) >= 3, let finish = facts.immediatePayoff(tactic, includingFirst: false) {
                return "\(idea) \(finish)"
            }
            return idea
        }
        if let fact = facts.motifs.first(where: { $0.plies <= visible && $0.motif != .offer && $0.motif != .trap }) {
            if fact.motif == .discovery, line.shared.count >= 3 {
                let follow = line.shared[2]
                return "\(san) clears \(squareName(move.from)). After \(line.shared[1].san), \(name(follow.move.from)) can play \(follow.san)."
            }
            return facts.reviewMotif(fact)
        }
        // Practice shows the selected line. Game review may only cite the
        // replies the searches share. The attack itself needs no saved reply.
        let shown = (revealed == nil ? line.shared : line.late.steps).prefix(visible)
        if !line.mates(forMover: true) {
            if before.captures(move), let pin {
                guard shown.count >= 3, let target = shown[2].target else { return pin }
                let victim = TacticalOpportunity.role(shown[1].position.pieces[target])
                return "\(pin) After \(shown[1].san), \(shown[2].san) takes the \(victim)."
            }
            if let trap = trappedPiece(in: shown.dropFirst().map { ($0.position, $0.move, $0.san) }) {
                return doubleAttack ?? pin ?? trap
            }
        }
        let payoff = verifiedCapture(facts, through: visible)
        if !line.mates(forMover: true),
           let idea = pinIdea(in: line, through: revealed, requireCapture: payoff != nil) { return idea }
        return payoff
    }

    /// A verified gain on another square takes priority over an incidental pin.
    private func verifiedCapture(_ facts: MoveExplanation, through visible: Int) -> String? {
        let line = facts.best
        guard visible >= 3, line.shared.count >= 3, let reply = line.reply else { return nil }
        let follow = line.shared[2]
        if let target = facts.reviewAttack?.target, follow.target == target {
            return "\(san) attacks \(name(target)). After \(reply.san), \(follow.san) takes it."
        }
        guard let value = line.retainedAmount, value > 0, follow.change == value, follow.target != nil else { return nil }
        let amount = value == 1 ? "one point" : "\(value) points"
        if reply.move.to == move.to, reply.change < 0, move.promotion == nil {
            return "\(san) offers the \(role). After \(reply.san), \(follow.san) leaves a net gain of \(amount) in this line."
        }
        if reply.recapture || line.first.target == nil {
            return "After \(san) \(reply.san), \(follow.san) gives a net gain of \(amount) in this line."
        }
        return nil
    }

    func pinIdea(in line: VerifiedVariation, through revealed: Int? = nil, requireCapture: Bool = false) -> String? {
        guard !line.losesToCapture, !line.mates(forMover: false) else { return nil }
        let shown = (revealed == nil ? line.shared : line.late.steps).prefix(revealed ?? .max)
        // Don't cut the trade short when the recapture is just beyond
        // the puzzle or the two review lines diverge there.
        let sources = revealed == nil ? [line.early, line.late] : [line.late]
        if shown.count == 3, sources.contains(where: { $0.steps.dropFirst(3).first?.recapture == true }) {
            return pinIdea(following: [], requireCapture: requireCapture)
        }
        return pinIdea(following: shown.dropFirst().prefix(3).map { ($0.move, $0.san) }, requireCapture: requireCapture)
    }

    func finish(reply: ExplanationLine.Step, last: ExplanationLine.Step, inGame: Bool) -> String {
        let forced = after.legalMoves == [reply.move]
        if reply.move.to == move.to, reply.change < 0, move.promotion == nil {
            if let line = clearance(from: last.move.from, to: last.move.to, gap: reply.move.from),
               "BbRrQq".contains(reply.position.pieces[last.move.from]), forced {
                let defender = TacticalOpportunity.role(after.pieces[reply.move.from])
                return "\(san) gives up the \(role) to draw the \(defender) away from \(squareName(reply.move.from)), clearing the \(line) for \(last.san)."
            }
            if forced { return "\(san) gives up the \(role). The only reply, \(reply.san), allows \(last.san)." }
            let prefix = inGame ? "In the game" : "In this line"
            return "\(san) offers the \(role). \(prefix), \(reply.san) allows \(last.san)."
        }
        if forced { return "\(san) forces \(reply.san), allowing \(last.san)." }
        return "After \(san), \(reply.san) allows \(last.san)."
    }

    /// The attacked piece can legally take the attacker, but doing so
    /// opens a line for a check with one legal answer and then mate.
    /// A different piece might win the attacker without clearing that line.
    func matingClearance(matching finish: [Move]? = nil) -> String? {
        guard !Task.isCancelled, !after.inCheck, move.promotion == nil, !before.captures(move) else { return nil }
        let replies = after.legalMoves
        for take in replies where take.to == move.to && "BbNnRrQq".contains(after.pieces[take.from]) {
            guard after.afterPass?.legalMoves.contains(Move(move.to, take.from)) == true,
                  !before.legalMoves.contains(Move(move.from, take.from)),
                  !after.canTakeAttacker(move.to, replies: replies.filter { $0.from != take.from }) else { continue }
            let next = after.playing(take)
            for check in next.legalMoves where "BbRrQq".contains(next.pieces[check.from]) {
                guard let line = clearance(from: check.from, to: check.to, gap: take.from) else { continue }
                let checked = next.playing(check)
                guard checked.inCheck else { continue }
                let defenses = checked.legalMoves
                guard defenses.count == 1, let defense = defenses.first,
                      let mate = checked.playing(defense).native.firstMate, !Task.isCancelled else { continue }
                if let finish, finish != [take, check, defense, Move(mate.move)] { continue }
                let checkingMove = next.san(check)
                let side = after.turn == .white ? "White" : "Black"
                var text = "\(san) attacks \(name(take.from)). Taking with \(after.san(take)) opens the \(line) for \(checkingMove). " +
                    "\(side) must play \(checked.san(defense)), allowing \(mate.notation)."
                let others = replies.filter { $0.from == take.from && $0 != take }
                if others.count == 1, let other = others.first,
                   after.playing(other).native.playing(check)?.notation == checkingMove {
                    let target = TacticalOpportunity.role(after.pieces[take.from])
                    text += " The \(target)’s only other move, \(after.san(other)), also allows \(checkingMove)."
                }
                return text
            }
        }
        return nil
    }

    /// The square must lie strictly inside the sliding piece's path.
    func clearance(from: Int, to: Int, gap: Int) -> String? {
        let dx = to % 8 - from % 8, dy = to / 8 - from / 8
        guard min(from, to) < gap, gap < max(from, to),
              dx * (gap / 8 - from / 8) == dy * (gap % 8 - from % 8) else { return nil }
        if dx == 0 { return "\(squareName(from).prefix(1))-file" }
        return dy == 0 ? "rank" : "diagonal"
    }

    func playedSequence(_ steps: [ExplanationLine.Step]) -> String? {
        guard steps.count == 3, steps[0].move == move else { return nil }
        let reply = steps[1], last = steps[2]
        if last.san.hasSuffix("#"), after.legalMoves.count == 1 {
            return finish(reply: reply, last: last, inGame: true)
        }
        guard "QqRrBbNn".contains(piece), reply.change < 0, last.recapture, reply.move.to == move.to,
              let king = last.position.checkedKing,
              last.position.attackers(to: king, by: before.turn).contains(last.move.to),
              let line = clearance(from: last.move.to, to: king, gap: reply.move.from)
        else { return nil }
        return "\(san) offers the \(role). In the game, \(reply.san) opened the \(line) for \(last.san)."
    }
}

extension ReviewAction {
    var gameSequence: String? {
        guard alternative == nil, game.moves.indices.contains(index + 2),
              game.san[index + 2].hasSuffix("#") || game.san[index + 2].hasSuffix("+"),
              let line = ExplanationLine(root: before, moves: game.moves[index...index + 2].map(\.uci))
        else { return nil }
        return MoveComment(before: before, move: move, after: after).playedSequence(line.steps)
    }

    /// A challenger illustrates a concrete drawback. Its score alone cannot
    /// establish that every other move loses.
    var challenger: String? {
        guard let result, result.best == move.uci, result.trainingGrade == .sound,
              let other = result.comparison?.otherLine, other.count >= 2, other.first != move.uci,
              let line = ExplanationLine(root: before, moves: other) else { return nil }
        let start = line.steps[0], reply = line.steps[1]
        if reply.san.hasSuffix("#"), after.native.firstMate == nil {
            return "\(san) avoids immediate mate. \(start.san) allows \(reply.san)."
        }
        guard !after.legalMoves.contains(reply.move), let target = reply.target, (reply.gain ?? 0) > 0, reply.change < 0,
              line.firstTrade(played: true).map({ $0 < 0 }) == true,
              line.settledChange.map({ $0 < 0 }) == true else { return nil }
        let victim = TacticalOpportunity.role(start.position.pieces[target])
        return "\(san) avoids \(reply.san). After \(start.san), it takes the \(victim) on \(squareName(target))."
    }
}
