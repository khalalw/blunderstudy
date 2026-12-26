extension MoveExplanation {
    private static func points(_ amount: Int) -> String {
        abs(amount) == 1 ? "1 point" : "\(abs(amount)) points"
    }

    func immediatePayoff(_ tactic: TacticalOpportunity, includingFirst: Bool) -> String? {
        let line = best.late.steps
        guard tactic.capture == 2, line.count >= 3, let target = line[2].target else { return nil }
        let piece = TacticalOpportunity.role(line[1].position.pieces[target])
        let start = includingFirst ? "\(line[0].san) " : ""
        return "After \(start)\(line[1].san), \(line[2].san) takes the \(piece)."
    }

    private func tacticText(payoff: Bool, visiblePlies: Int = .max) -> String? {
        if let (_, tactic) = payoff ? reviewShape : shape {
            guard payoff, visiblePlies >= 3, let finish = immediatePayoff(tactic, includingFirst: false)
            else { return tactic.practiceIdea }
            return "\(tactic.practiceIdea) \(finish)"
        }
        if let fact = motifs.first(where: { $0.plies <= visiblePlies }) {
            if payoff, fact.motif == .trap {
                return fact.text.split(separator: ".").prefix(2).joined(separator: ".") + "."
            }
            guard !payoff, let first = fact.text.firstIndex(of: ".") else { return fact.text }
            return String(fact.text[...first])
        }
        if let threat = payoff ? reviewAttack : created {
            let piece = TacticalOpportunity.role(best.first.position.pieces[threat.target])
            let start = "\(best.first.san) attacks the \(piece) on \(squareName(threat.target))."
            return payoff && visiblePlies >= 3 ? "\(start) After \(best.shared[1].san), \(best.shared[2].san) takes it." : start
        }
        return nil
    }

    private var captureText: String? {
        guard let target = best.first.target, hanging else { return nil }
        let piece = TacticalOpportunity.role(root.pieces[target])
        let take = "\(best.first.san) takes the \(piece)"
        let map = ThreatMap(root)
        if !map.incomplete, let inspection = map.inspect(target), inspection.defenders.isEmpty,
           let pinned = inspection.pinned.first(where: { square in
               root.pieces[square].isUppercase == root.pieces[target].isUppercase && square != target
           }) {
            return "\(take) while the \(TacticalOpportunity.role(root.pieces[pinned])) on \(squareName(pinned)) is pinned."
        }
        return "\(take) without allowing an immediate recapture."
    }

    private var oppositionText: String? {
        guard let square = opposition else { return nil }
        return "\(best.first.san) takes the opposition across \(squareName(square))."
    }

    /// Name the move in the variation being shown. "In this line" keeps a
    /// replayed finish distinct from a search score proving forced mate.
    var puzzle: String? { puzzle(through: best.late.steps.count) }

    /// Retain the full searches to rule out a later refund, but never quote
    /// a reply or a finish beyond the displayed puzzle.
    func puzzle(through visiblePlies: Int) -> String? {
        guard !Task.isCancelled, visiblePlies > 0 else { return nil }
        let move = best.first.san
        if best.late.steps.count <= visiblePlies, best.mates(forMover: true), let finish = best.late.steps.last {
            if best.late.steps.count == 1 { return "\(move) is checkmate." }
            return "In this line, \(move) sets up mate with \(finish.san)."
        }
        if let idea = tacticText(payoff: true, visiblePlies: visiblePlies) ?? captureText { return idea }
        if let value = best.puzzleMaterial, value > 0,
           best.late.steps.prefix(visiblePlies).contains(where: { $0.change == value && $0.settled == true }) {
            if visiblePlies >= 2, let reply = best.reply, reply.recapture {
                return "\(move) trades on \(squareName(best.first.move.to)). After \(reply.san), the line nets \(Self.points(value))."
            }
            if best.first.change == value, let target = best.first.target, best.first.move.promotion == nil {
                let piece = TacticalOpportunity.role(root.pieces[target])
                return "\(move) takes the \(piece) for a net gain of \(Self.points(value))."
            }
        }
        return oppositionText
    }

    private func refutation(_ reason: Failure, played: VerifiedVariation, comparing: Bool) -> String? {
        guard let reply = played.reply else { return nil }
        let move = played.first.san
        let other = reply.san
        let target = reply.target.map { TacticalOpportunity.role(played.first.position.pieces[$0]) }
        switch reason {
        case .wrongPiece:
            if materialEdge, let value = played.material, value != 0 {
                if !comparing {
                    guard value < 0 else { return nil }
                    return "After \(move) \(other), the trade loses material."
                }
                let result = value < 0 ? "costs" : "nets"
                return "After \(move) \(other), the line \(result) \(Self.points(value))."
            }
            return "\(move) allows \(other)."
        case .tempo:
            if let target { return "\(move) allows \(other), taking the \(target)." }
            return "\(move) allows \(other) with check."
        case .wrongOrder:
            return "\(move) allows \(other)."
        case .failedRecapture:
            return "Taking back with \(move) allows \(other)."
        case .badTrade:
            guard let amount = played.material else { return nil }
            return "After \(move) \(other), the trade costs \(comparing ? Self.points(amount) : "material")."
        case .poisonedCapture:
            guard let value = played.material else { return nil }
            return "\(move) takes on \(squareName(played.first.move.to)), but after \(other) the line loses \(comparing ? Self.points(value) : "material")."
        case .ignored:
            return "\(move) leaves the \(target ?? "piece") under attack, allowing \(other)."
        case .allowed:
            return "\(move) exposes the \(target ?? "piece") to \(other)."
        case .escape:
            let piece = TacticalOpportunity.role(played.first.position.pieces[reply.move.from])
            return "\(move) gives the \(piece) time to escape with \(other)."
        case .defense:
            return "After \(move), \(other) defends \(squareName(best.first.move.to))."
        case .counterattack:
            return "\(move) allows \(other) with check."
        case .emptyCheck:
            return "\(other) answers \(move) without losing material."
        case .emptyCapture:
            return "After \(move) \(other), the trade is even."
        }
    }

    private func solutionText(_ reason: Failure?, comparing: Bool) -> String? {
        let move = best.first.san
        if reason == .wrongOrder {
            return "Play \(move) first, then \(best.shared[2].san) after \(best.shared[1].san)."
        }
        if let (_, tactic) = shape, !sharedTactic { return tactic.practiceIdea }
        if reason == .tempo || reason == .wrongPiece && best.first.position.inCheck && played?.first.position.inCheck == false {
            if let target = best.first.target {
                return "\(move) takes the \(TacticalOpportunity.role(root.pieces[target])) with check."
            }
            if best.shared.count >= 3 {
                return "\(move) gives check and sets up \(best.shared[2].san) after \(best.shared[1].san)."
            }
        }
        if reason == .wrongPiece {
            let piece = TacticalOpportunity.role(root.pieces[best.first.move.from])
            if materialEdge, let amount = best.material, amount > 0 {
                if !comparing {
                    guard best.keepsMaterialGain(forMover: true) else { return "\(move) takes with the \(piece) instead." }
                    return "\(move) takes with the \(piece) and wins material."
                }
                return "\(move) takes with the \(piece) and nets \(Self.points(amount))."
            }
            if materialEdge, let amount = best.material, amount < 0 {
                if !comparing { return "\(move) takes with the \(piece) and loses less material." }
                return "\(move) takes with the \(piece) and costs only \(Self.points(amount))."
            }
            return "\(move) takes with the \(piece) instead."
        }
        if !sharedTactic, let idea = tacticText(payoff: false) { return idea }
        if materialEdge, let take = captureText { return take }
        if materialEdge, let amount = best.material, amount > 0 {
            if !comparing { return best.keepsMaterialGain(forMover: true) ? "\(move) wins material." : nil }
            if best.shared.count >= 3, best.shared[2].change == amount, best.shared[2].target != nil {
                return "\(move) \(best.shared[1].san) \(best.shared[2].san) nets \(Self.points(amount)) in this line."
            }
            return "The line after \(move) gains \(Self.points(amount))."
        }
        if materialEdge, let played, let reply = played.reply, (played.material ?? 0) < 0,
           comparing || reply.target == nil || played.losesToCapture,
           !best.first.position.legalMoves.contains(reply.move) {
            return "\(move) prevents \(reply.san)."
        }
        if materialEdge, best.material == 0 {
            return "\(move) keeps the material balance unchanged."
        }
        if let tried = played?.first, LabLesson.Example.opposition(before: root, move: tried.move, after: tried.position) != nil {
            return nil
        }
        return oppositionText
    }

    private var sharedTactic: Bool {
        guard let played else { return false }
        if let (skill, _) = shape {
            return TacticalShape.candidates(on: root, move: played.first.move, after: played.first.position)
                .contains { $0.skill == skill }
        }
        if let motif = motifs.first?.motif {
            let screen = TacticalLine(root: root, previous: history.boards.dropLast().last, previousMove: history.moves.last)
            return [played.early, played.late].contains { line in
                screen.facts(line.steps.prefix(7).map { $0.move.uci }).contains { $0.motif == motif }
            }
        }
        return !materialEdge
    }

    /// Name what the agreed reply takes. Only name the price of that
    /// capture when both searches also show the same immediate recapture.
    private func pieceLoss(_ tried: VerifiedVariation) -> String? {
        guard let reply = tried.reply, let target = reply.target,
              let gain = reply.gain, gain >= 2 else { return nil }
        let piece = TacticalOpportunity.role(tried.first.position.pieces[target])
        let start = "\(tried.first.san) allows \(reply.san)"
        // Agreement on a capture survives a later refund. Agreement on
        // a net loss requires both settled balances.
        let loss = materialEdge && (tried.material ?? 0) <= -2
        let capture = loss ? "\(start), losing the \(piece)." : "\(start), which takes the \(piece)."
        if best.reply?.move == reply.move {
            guard best.shared.count >= 3, best.shared[2].recapture,
                  tried.shared.count >= 3, !tried.shared[2].recapture,
                  !reply.position.legalMoves.contains(where: { $0.to == reply.move.to }) else { return nil }
            return "\(capture) After \(best.first.san) \(reply.san), \(best.shared[2].san) takes back."
        }
        guard tried.first.target == nil, !best.first.position.legalMoves.contains(reply.move),
              materialEdge || tried.material == nil || best.material == nil else { return nil }
        if loss, tried.shared.count >= 3, tried.shared[2].recapture,
           let amount = tried.material, amount <= -2, tried.shared[2].change == amount {
            let cost = TacticalOpportunity.role(reply.position.pieces[reply.move.to])
            return "\(start), winning the \(piece) for a \(cost)."
        }
        guard !reply.position.legalMoves.contains(where: { $0.to == reply.move.to }) else { return nil }
        return capture
    }

    private func totals(_ amounts: (best: Int, played: Int), move: String, solution: String) -> String {
        if amounts.played > 0 {
            return "\(move) wins \(Self.points(amounts.played)). \(solution) wins \(amounts.best)."
        }
        func describe(_ value: Int, units: Bool) -> String {
            guard value != 0 else { return "even" }
            let points = units ? Self.points(value) : String(abs(value))
            return "\(points) \(value > 0 ? "up" : "down")"
        }
        let a = describe(amounts.played, units: true)
        let b = describe(amounts.best, units: amounts.played == 0)
        return "\(move) comes out \(a). \(solution) comes out \(b)."
    }

    private func contrast(comparing: Bool) -> String? {
        guard !Task.isCancelled, let played else { return nil }
        let move = played.first.san, solution = best.first.san
        if allowsMate {
            if !forcedMate, played.reply?.san.hasSuffix("#") != true {
                return "The line after \(move) ends in checkmate for the opponent."
            }
            guard let reply = played.reply else { return "\(move) allows forced mate." }
            return reply.san.hasSuffix("#") ? "\(move) allows \(reply.san)." :
                "\(move) allows forced mate starting with \(reply.san)."
        }
        if missesMate {
            guard !comparing || best.mates(forMover: true, within: 9) else { return nil }
            if best.first.san.hasSuffix("#") {
                return comparing ? "\(solution) is checkmate. \(move) isn't." : "\(move) misses checkmate with \(solution)."
            }
            return comparing ? "\(solution) leads to mate. \(move) doesn't." : "\(move) misses a mating line starting with \(solution)."
        }
        if let fork = allowedFork {
            let idea = shape.flatMap { sharedTactic ? nil : $0.tactic.practiceIdea }
            return [fork.reason, fork.escape, idea].compactMap { $0 }.joined(separator: " ")
        }
        // An agreed capturing reply can be an even trade, an unfinished
        // exchange or a temporary gain. Do not cite it as the refutation.
        if !comparing, played.reply?.target != nil, !played.losesToCapture {
            return solutionText(failure, comparing: false)
        }
        let reason = failure
        if reason == .wrongPiece, let square = followUpTrade {
            let target = TacticalOpportunity.role(root.pieces[square])
            func trade(_ line: VerifiedVariation) -> String {
                let piece = TacticalOpportunity.role(root.pieces[line.first.move.from])
                let exchange = piece == target ? "trades \(piece)s" : "gives up a \(piece) for the \(target)"
                return "After \(line.first.san) \(line.shared[1].san), \(line.shared[2].san) \(exchange)."
            }
            return "\(trade(played)) \(trade(best))"
        }
        let trade = reason == .badTrade || reason == .failedRecapture || reason == .poisonedCapture
        let loss = pieceLoss(played)
        if let loss, !comparing || reason == .wrongPiece { return loss }
        let tactic = shape != nil && !sharedTactic
        if comparing, !tactic, !trade, reason != .wrongOrder, let balances,
           materialEdge || balances.played > 0 {
            return totals(balances, move: move, solution: solution)
        }
        var cost = reason.flatMap { refutation($0, played: played, comparing: comparing) }
        if cost == nil, let loss { return loss }
        if cost == nil, materialEdge, let amount = played.material, amount <= -2 {
            let start = played.reply.map { "\(move) \($0.san)" } ?? move
            cost = "The line after \(start) loses \(comparing ? Self.points(amount) : "material")."
        }
        let benefit = solutionText(reason, comparing: comparing)
        if let cost { return [cost, benefit].compactMap { $0 }.joined(separator: " ") }
        guard let benefit else { return nil }
        if let reply = played.reply, reply.move != best.reply?.move,
           !best.first.position.legalMoves.contains(reply.move) {
            return "\(move) allows \(reply.san). \(benefit)"
        }
        if comparing, let (skill, tactic) = shape, !sharedTactic,
           let finish = immediatePayoff(tactic, includingFirst: true) {
            return "\(move) misses the \(skill.rawValue.lowercased()). \(finish)"
        }
        return benefit
    }

    var review: String? { contrast(comparing: false) }
    var comparison: String? { contrast(comparing: true) }
}
