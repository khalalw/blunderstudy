import CBlunderstudy

extension Position {
    /// An equal exchange can break a pin. For an ordinary attack, rule
    /// out a profitable capture of the attacker. Unknown exchanges stay out.
    func canTakeAttacker(_ square: Int, pinnedSquare: Int? = nil) -> Bool {
        legalMoves.contains { reply in
            reply.to == square && exchangeResult(reply, minimum: reply.from == pinnedSquare ? 0 : 1) != .disproved
        }
    }
}

extension MoveExplanation {
    // Keep Compare a move and the underlying detectors independent of
    // which observations qualify for review and revealed practice.
    var reviewAttack: ThreatMap.Threat? {
        let step = best.first
        guard let attack = created,
              MoveComment(before: root, move: step.move, after: step.position).createsAttack(attack)
        else { return nil }
        return attack
    }

    var reviewShape: (skill: Skill, tactic: TacticalOpportunity)? {
        guard let shape, !best.first.position.canTakeAttacker(shape.tactic.attacker, pinnedSquare: shape.tactic.pinnedSquare)
        else { return nil }
        return shape
    }
}

extension MoveComment {
    /// A piece can take something on the way out. The reply must win
    /// more than that capture, including any further trades on the square.
    func trappedPiece(in continuation: [(position: Position, move: Move, san: String)] = []) -> String? {
        guard !Task.isCancelled else { return nil }
        let targets = after.newTargets(after: before)
        guard !targets.isEmpty, let pass = after.afterPass else { return nil }
        let moves = pass.legalMoves
        let replies = after.legalMoves
        guard !replies.isEmpty else { return nil }
        let balance = after.balance(for: before.turn)
        for target in targets {
            // A pinned slider can still move along the pin. Check the target
            // itself, independently of the legality of those moves.
            guard st_inspect(after.native.state, UInt8(target)).pinned & (1 << target) == 0,
                  moves.contains(where: { $0.to == target && pass.winsExchange($0, minimum: 1) }) else { continue }
            let exits = replies.filter { $0.from == target }
            guard exits.allSatisfy({ exit in
                let next = after.playing(exit)
                let cost = balance - next.balance(for: before.turn)
                return next.legalMoves.contains { take in
                    take.to == exit.to && next.winsExchange(take, minimum: UInt8(cost + 1))
                }
            }), !Task.isCancelled else { continue }

            // Keep immediate mating threats ahead of a material observation.
            guard !moves.contains(where: { pass.san($0).hasSuffix("#") }) else { return nil }
            let start = preventsMate.map { "\($0.dropLast()) and" } ?? san
            let idea = "\(start) attacks \(name(target)), which has no safe square."
            // The shown defense can give up a different piece. Name the
            // actual victim, without claiming a net gain or a forced reply.
            var square = target
            var otherCapture: String?
            for (index, step) in continuation.enumerated() {
                if step.san.hasPrefix("O-O"), square == step.move.from + (step.move.to > step.move.from ? 3 : -4) {
                    square = (step.move.from + step.move.to) / 2
                } else if step.move.from == square {
                    square = step.move.to
                } else if !index.isMultiple(of: 2) {
                    let reply = continuation[index - 1]
                    guard reply.position.captures(step.move) else { continue }
                    let victim = TacticalOpportunity.role(reply.position.pieces[step.move.to])
                    let lead = index == 1 ? "After \(reply.san)" : "Later in this line"
                    let payoff = "\(idea) \(lead), \(step.san) takes the \(victim)."
                    if step.move.to == square { return payoff }
                    if otherCapture == nil { otherCapture = payoff }
                }
            }
            return otherCapture ?? idea
        }
        return nil
    }

    /// A check evasion can make an old attack legal again without creating
    /// it. A stationary attacker needs a genuinely new line to the target.
    func createsAttack(_ attack: ThreatMap.Threat) -> Bool {
        guard !Task.isCancelled, attack.isNew else { return false }
        if before.captures(move), !"NnBbRrQq".contains(after.pieces[attack.target]) { return false }
        if before.inCheck || attack.move.from != move.to {
            guard !before.attacked(attack.target, by: before.turn) else { return false }
        } else if before.legalMoves.contains(Move(move.from, attack.target)) {
            return false
        }
        return !after.canTakeAttacker(attack.move.from)
    }

    /// Describe the new targets, never a forced gain. A king in check
    /// cannot pass, so require a real evasion that permits the follow-up.
    var doubleAttack: String? { doubleAttack(followedBy: nil) }

    /// A published line can choose a different target in a three-way fork.
    func doubleAttack(followedBy capture: Move?) -> String? {
        guard !Task.isCancelled else { return nil }
        let replies = after.legalMoves
        guard !replies.isEmpty else { return nil }
        for shape in TacticalShape.candidates(on: before, move: move, after: after)
            where shape.skill == .fork || shape.skill == .skewer {
            let attacker = shape.attacker
            let subject = attacker == move.to ? san : "After \(san), \(name(attacker))"
            let targets = [shape.first, shape.second]
            if let capture, capture.from != attacker || !targets.contains(capture.to) { continue }
            guard targets.contains(where: { "QqRr".contains(after.pieces[$0]) }) else { continue }

            // A checking capture may trade off the attacker. Only make an
            // exception for a supported capture that already pays for itself.
            let captures = replies.filter { $0.to == attacker }
            if !captures.isEmpty {
                guard attacker == move.to, before.captures(move), before.winsExchange(move, minimum: 1),
                      captures.allSatisfy({ reply in
                          (!targets.contains(reply.from) || after.exchangeResult(reply, minimum: 1) == .disproved) &&
                              after.playing(reply).legalMoves.contains { $0.to == attacker }
                      }) else { continue }
            }
            func canTake(_ target: Int, on board: Position) -> Bool {
                let take = Move(attacker, target)
                return board.legalMoves.contains(take) && board.winsExchange(take, minimum: 1)
            }
            if let king = after.checkedKing {
                guard targets.contains(king) else { continue }
                let target = shape.first == king ? shape.second : shape.first
                guard replies.contains(where: { reply in
                    reply.from == king && reply.to != attacker && canTake(target, on: after.playing(reply))
                }) else { continue }
                if shape.skill == .skewer {
                    return "\(subject) skewers \(name(king)) with \(name(target)) behind it."
                }
                return "\(subject) forks \(name(king)) and \(name(target))."
            }
            guard shape.skill == .fork, let pass = after.afterPass,
                  targets.allSatisfy({ canTake($0, on: pass) }) else { continue }
            return "\(subject) forks \(name(shape.first)) and \(name(shape.second))."
        }
        return nil
    }
}
