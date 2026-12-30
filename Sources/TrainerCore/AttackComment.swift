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
    struct PinAttack {
        let target: Int
        let pinner: Int
    }

    /// Inspection includes pinned pieces that reach the attacker's square
    /// geometrically. Subtract legal captures, including those along the pin.
    var exploitedPins: [PinAttack] {
        guard !Task.isCancelled, !before.inCheck, !after.inCheck,
              move.promotion == nil, !"Kk".contains(piece) else { return [] }
        let inspected = st_inspect(after.native.state, UInt8(move.to))
        let blocked = inspected.pinned & ~inspected.attackers
        guard blocked != 0, let pass = after.afterPass else { return [] }
        let takes = pass.legalMoves
        let pins = RustBoard.squares(in: blocked).compactMap { target -> PinAttack? in
            guard takes.contains(where: { $0.from == move.to && $0.to == target }),
                  !before.legalMoves.contains(where: { $0.from == move.from && $0.to == target }),
                  let pinner = TacticalShape.pinner(of: target, in: before.pieces), pinner != move.from
            else { return nil }
            return PinAttack(target: target, pinner: pinner)
        }
        guard !pins.isEmpty else { return [] }
        let replies = after.legalMoves
        guard !replies.isEmpty, !replies.contains(where: { reply in
            // An en passant capture removes the attacker off its landing square.
            let enPassant = after.pieces[reply.to] == " " && after.captures(reply)
            return (reply.to == move.to || enPassant) && after.exchangeResult(reply, minimum: 1) != .disproved
        }), after.native.firstMate == nil, pass.native.firstMate == nil,
            preventsMate == nil, !Task.isCancelled else { return [] }
        return pins
    }

    /// The pin explains the first move. It can disappear on the reply,
    /// so describe the capture as an event in this line, never a forced gain.
    func pinIdea(following line: [(move: Move, san: String)], inGame: Bool = false,
                 requireCapture: Bool = false) -> String? {
        let pins = exploitedPins
        let captured = pins.first { pin in
            line.count >= 2 && line[0].move.from != pin.target &&
                line[1].move.from == move.to && line[1].move.to == pin.target
        }
        guard let pin = captured ?? (requireCapture ? nil : pins.first) else { return nil }
        let victim = TacticalOpportunity.role(after.pieces[pin.target])
        let target = squareName(pin.target)
        guard captured != nil else {
            return "\(san) attacks the \(target) \(victim). That \(victim) can’t take on \(destination) because \(name(pin.pinner)) pins it to the king."
        }
        let idea = "\(san) attacks the pinned \(victim) on \(target), which can’t take on \(destination)."
        let take = inGame ? "In the game, \(line[1].san) took the \(victim) after \(line[0].san)."
            : "After \(line[0].san), \(line[1].san) takes the \(victim)."
        guard line.count > 2, line[2].move.to == pin.target else { return "\(idea) \(take)" }
        return "\(idea) \(take) \(line[2].san) \(inGame ? "took" : "takes") back."
    }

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
            guard pass.native.firstMate == nil else { return nil }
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
    var doubleAttack: String? { doubleAttack(followedBy: nil, forkCaptures: []) }

    /// A published line can choose a different target in a three-way fork.
    func doubleAttack(followedBy capture: Move?, forkCaptures: [Move]?) -> String? {
        guard !Task.isCancelled else { return nil }
        let shapes = TacticalShape.candidates(on: before, move: move, after: after)
        guard !shapes.isEmpty else { return nil }
        let replies = after.legalMoves
        guard !replies.isEmpty else { return nil }
        for shape in shapes where shape.skill == .fork || shape.skill == .skewer {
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
            guard canWinTargets(of: shape, replies: replies) else { continue }
            if let king = after.checkedKing {
                let target = shape.first == king ? shape.second : shape.first
                if shape.skill == .skewer {
                    return "\(subject) skewers \(name(king)) with \(name(target)) behind it."
                }
                return "\(subject) forks \(name(king)) and \(name(target))."
            }
            return "\(subject) forks \(name(shape.first)) and \(name(shape.second))."
        }
        // Keep existing skewers and more specific lessons ahead of additional forks.
        guard let forkCaptures, let fork = directFork(captures: forkCaptures, shapes: shapes),
              pin == nil, trappedPiece() == nil, preventsMate == nil,
              endgameActivity == nil, move.promotion == nil else { return nil }
        return "\(san) forks \(name(fork.first)) and \(name(fork.second))."
    }

    /// Only the moving piece can be the subject of “forks”. A capture of
    /// that piece must lose material, even if made by one of the targets.
    func directFork(captures: [Move], shapes: [TacticalShape]? = nil) -> TacticalShape? {
        guard !Task.isCancelled else { return nil }
        let candidates = shapes ?? TacticalShape.candidates(on: before, move: move, after: after)
        let forks = candidates.filter { shape in
            shape.skill == .fork && shape.attacker == move.to && captures.allSatisfy {
                $0.from == shape.attacker && ($0.to == shape.first || $0.to == shape.second)
            }
        }
        guard !forks.isEmpty else { return nil }
        let replies = after.legalMoves
        guard !replies.isEmpty, !replies.contains(where: { reply in
            // An en passant reply takes the advancing pawn off its square.
            if after.pieces[reply.to] == " " && after.captures(reply) { return true }
            return reply.to == move.to && after.exchangeResult(reply, minimum: 0) != .disproved
        }) else { return nil }
        return forks.first { canWinTargets(of: $0, replies: replies) }
    }

    private func canWinTargets(of shape: TacticalShape, replies: [Move]) -> Bool {
        func canTake(_ target: Int, on board: Position) -> Bool {
            board.legalMoves.contains {
                $0.from == shape.attacker && $0.to == target && board.winsExchange($0, minimum: 1)
            }
        }
        if let king = after.checkedKing {
            guard shape.first == king || shape.second == king else { return false }
            let target = shape.first == king ? shape.second : shape.first
            return replies.contains { reply in
                reply.from == king && reply.to != shape.attacker && canTake(target, on: after.playing(reply))
            }
        }
        guard shape.skill == .fork, let pass = after.afterPass else { return false }
        return canTake(shape.first, on: pass) && canTake(shape.second, on: pass)
    }
}
