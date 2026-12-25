/// Two independently searched continuations of the same move. Agreement
/// about a score doesn't imply agreement about a reply or a trade.
struct VerifiedVariation {
    let early: ExplanationLine
    let late: ExplanationLine
    let shared: [ExplanationLine.Step]
    var first: ExplanationLine.Step { shared[0] }
    var reply: ExplanationLine.Step? { shared.count >= 2 ? shared[1] : nil }

    init?(history: LabLine, early: [String], late: [String]) {
        guard early.first == late.first,
              let a = ExplanationLine(root: history.board, moves: early),
              let b = ExplanationLine(root: history.board, moves: late) else { return nil }
        for line in [a, b] {
            var replay = history
            for step in line.steps {
                guard !Task.isCancelled, replay.ended == nil, !replay.claimable else { return nil }
                replay.append(step.move)
            }
            guard !replay.claimable, replay.ended != .draw else { return nil }
        }
        self.early = a
        self.late = b
        shared = zip(a.steps, b.steps).prefix { $0.move == $1.move }.map(\.1)
    }

    func mates(forMover: Bool, within limit: Int = .max) -> Bool {
        [early, late].allSatisfy { line in
            line.steps.count <= limit && line.steps.count.isMultiple(of: 2) != forMover &&
            line.steps.last?.san.hasSuffix("#") == true
        }
    }

    /// Count the first settled trade, from the question position. A later
    /// refund in either variation cancels the claim, even on another square.
    var material: Int? {
        func amount(_ line: ExplanationLine) -> Int? {
            guard line.settledChange != nil else { return nil }
            guard let start = line.steps.firstIndex(where: { $0.change != 0 }) else {
                return line.settledChange
            }
            guard start < 8,
                  let end = line.steps.indices.dropFirst(start).prefix(12 - start).first(where: {
                      line.steps[$0].settled == true
                  }) else { return nil }
            let value = line.steps[end].change
            guard value == line.settledChange, line.steps[end...].allSatisfy({ step in
                if value == 0 { return step.change == 0 }
                return value > 0 ? step.change >= value : step.change <= value
            }) else { return nil }
            return value
        }
        guard let value = amount(early), amount(late) == value else { return nil }
        return value
    }
}

/// Read-only facts for one revealed turn. Keep the evidence local to the
/// caller. No grading, persistence or engine requests belong here.
struct MoveExplanation {
    let history: LabLine
    let best: VerifiedVariation
    let played: VerifiedVariation?
    let forcedMate: Bool
    let allowsMate: Bool
    let missesMate: Bool
    var root: Position { history.board }

    init?(history: LabLine, assessment: Assessment, ply: Int = 0, usePlayed: Bool = false) {
        guard !Task.isCancelled, assessment.stable, assessment.grade != nil, assessment.exactReview != true,
              assessment.scores?.usable != false, let witness = assessment.witness,
              assessment.best == witness.discovery, witness.best.first == assessment.best,
              assessment.bestLine.first == assessment.best, witness.played.first == assessment.playedLine.first,
              ply >= 0, ply.isMultiple(of: 2) else { return nil }
        if let pair = assessment.reviewEvidence {
            guard pair.valid, pair.early.best.mate?.signum() == pair.late.best.mate?.signum(),
                  pair.early.played.mate?.signum() == pair.late.played.mate?.signum() else { return nil }
        }
        let early = usePlayed ? witness.played : witness.best
        let late = usePlayed ? assessment.playedLine : assessment.bestLine
        guard late.indices.contains(ply), early.starts(with: late.prefix(ply + 1)),
              let prefix = history.board.replay(Array(late.prefix(ply))) else { return nil }
        var turn = history
        for step in prefix {
            guard turn.ended == nil, !turn.claimable else { return nil }
            turn.append(step.move)
        }
        guard let best = VerifiedVariation(history: turn, early: Array(early.dropFirst(ply)),
                                            late: Array(late.dropFirst(ply))) else { return nil }
        self.history = turn
        self.best = best
        if !usePlayed, assessment.grade == .miss, assessment.playedLine.starts(with: late.prefix(ply)),
           witness.played.starts(with: late.prefix(ply)), assessment.playedLine.indices.contains(ply),
           assessment.playedLine[ply] != late[ply] {
            guard let tried = VerifiedVariation(history: turn, early: Array(witness.played.dropFirst(ply)),
                                                  late: Array(assessment.playedLine.dropFirst(ply))) else { return nil }
            played = tried
        } else {
            played = nil
        }
        let scores = ply == 0 ? assessment.reviewEvidence?.late : nil
        forcedMate = (ply == 0 && assessment.puzzleFeedback == .allowsMate) || (scores?.played.mate ?? 0) < 0
        allowsMate = played != nil && (forcedMate || played?.mates(forMover: false) == true) &&
            (scores?.best.mate ?? 0) >= 0 && !best.mates(forMover: false)
        missesMate = played != nil && (scores?.played.mate ?? 0) <= 0 &&
            ![played?.early, played?.late].contains { line in
                guard let line else { return false }
                return !line.steps.count.isMultiple(of: 2) && line.steps.last?.san.hasSuffix("#") == true
            } && ((scores?.best.mate ?? 0) > 0 || best.mates(forMover: true))
    }

    // Retain the conservative gap in the original comparison window.
    // Both searches must support those same figures through the exchanges.
    var balances: (best: Int, played: Int)? {
        guard let played else { return nil }
        func totals(_ a: ExplanationLine, _ b: ExplanationLine) -> (Int, Int)? {
            guard min(a.steps.count, b.steps.count) >= 8 else { return nil }
            var smallest = Int.max
            var result = (0, 0)
            for i in 3...7 {
                let x = a.steps[i].change, y = b.steps[i].change
                guard x > y else { return nil }
                if x - y < smallest {
                    smallest = x - y
                    result = (x, y)
                }
            }
            // A pending recapture can erase a lead. A quiet continuation
            // can add to it, but cannot establish a gain missing at the break.
            func supports(_ line: ExplanationLine, _ value: Int) -> Bool {
                let window = line.steps.prefix(8)
                guard let end = window.lastIndex(where: { $0.settled == true }), end >= 3,
                      !window.dropFirst(end + 1).contains(where: { $0.target != nil || $0.move.promotion != nil }),
                      line.steps.last?.position.inCheck == false else { return false }
                let actual = window[end].change
                if value == 0 {
                    return actual == 0 && line.steps.dropFirst(8).allSatisfy { $0.change == 0 } &&
                        line.settledChange == 0
                }
                guard let final = line.settledChange, final.signum() == value.signum() else { return false }
                return value > 0 ? actual >= value && final >= value : actual <= value && final <= value
            }
            guard supports(a, result.0), supports(b, result.1),
                  let finalA = a.steps.last, let finalB = b.steps.last, finalA.change > finalB.change,
                  zip(a.steps.dropFirst(8), b.steps.dropFirst(8)).allSatisfy({ $0.change > $1.change })
            else { return nil }
            return result
        }
        guard let early = totals(best.early, played.early), let late = totals(best.late, played.late),
              early == late else { return nil }
        return late
    }

    var shape: (skill: Skill, tactic: TacticalOpportunity)? {
        for skill in [Skill.fork, .pin, .skewer] {
            if let tactic = TacticalOpportunity.confirmed(skill, history: history,
                early: best.early.steps.map { $0.move.uci }, late: best.late.steps.map { $0.move.uci }) {
                return (skill, tactic)
            }
        }
        return nil
    }

    var motifs: [TacticalFact] {
        let detector = TacticalLine(root: root, previous: history.boards.dropLast().last, previousMove: history.moves.last)
        let early = detector.facts(best.early.steps.prefix(7).map { $0.move.uci })
        guard !early.isEmpty else { return [] }
        return detector.facts(best.late.steps.prefix(7).map { $0.move.uci }).filter {
            $0.plies <= best.shared.count && early.contains($0)
        }
    }

    var hanging: Bool {
        root.takesHangingPiece(best.first.move, previous: history.boards.dropLast().last) &&
            (best.material ?? 0) > 0 && [best.early, best.late].allSatisfy { $0.steps.allSatisfy { $0.change > 0 } }
    }

    var opposition: Int? {
        LabLesson.Example.opposition(before: root, move: best.first.move, after: best.first.position)
    }

    /// A one-square win is a candidate only. The actual capture and a gain
    /// surviving the replies must appear in both lines.
    var created: ThreatMap.Threat? {
        guard best.shared.count >= 3, (best.material ?? 0) > 0 else { return nil }
        let follow = best.shared[2]
        guard let target = follow.target, (follow.gain ?? 0) > 0,
              [best.early, best.late].allSatisfy({ line in
                  line.steps.dropFirst(2).allSatisfy { $0.change > best.shared[1].change }
              }),
              best.shared[1].move.from != target, best.shared[1].move.to != target else { return nil }
        let map = ThreatMap(best.first.position, previous: root)
        guard !map.incomplete, !ThreatMap(root).incomplete else { return nil }
        return map.candidates.first { $0.isNew && $0.move == follow.move && $0.target == target }
    }

    enum Failure: String {
        case badTrade, failedRecapture, poisonedCapture, wrongPiece, wrongOrder
        case ignored, allowed, escape, defense, counterattack, emptyCheck, emptyCapture, tempo
    }

    var materialEdge: Bool {
        guard let actual = played?.material, let better = best.material else { return false }
        return better > actual
    }

    /// Both captures can give the same check and attack the same piece.
    /// Compare what is taken back on the next square, even if later play
    /// diverges too much to quote the final material balance.
    var followUpTrade: Int? {
        guard let played, let first = best.first.target, played.first.target == first,
              best.shared.count >= 4, played.shared.count >= 4,
              let square = best.shared[2].target, square != first,
              best.shared[3].change > played.shared[3].change else { return nil }
        for line in [best, played] {
            let steps = line.shared
            guard steps[1].change == steps[0].change, steps[1].move.to != square,
                  steps[2].move.from == steps[0].move.to, steps[2].target == square,
                  steps[2].move.to == square, steps[3].recapture,
                  steps.prefix(4).allSatisfy({ $0.move.promotion == nil }) else { return nil }
        }
        return square
    }

    var failure: Failure? {
        guard let played, let reply = played.reply else { return nil }
        let first = played.first
        let checkFirst = best.first.position.inCheck && !first.position.inCheck &&
            !best.first.position.legalMoves.contains(reply.move)
        if let target = first.target, target == best.first.target, first.move.from != best.first.move.from,
           materialEdge || balances != nil || checkFirst || followUpTrade != nil { return .wrongPiece }
        if best.shared.count >= 3, best.shared[2].move == first.move, let answer = best.reply,
           reply.move != answer.move, first.target != nil || first.position.inCheck,
           ![best.first.move.to, answer.move.to, answer.move.from].contains(first.move.to),
           best.first.position.inCheck || best.first.target != nil {
            return .wrongOrder
        }
        guard reply.move != best.reply?.move else { return nil }
        if checkFirst, reply.position.inCheck || reply.target != nil,
           best.first.target != nil || best.shared.count >= 3 && best.shared[2].target != nil { return .tempo }
        guard materialEdge, let answer = best.reply else { return nil }
        let loss = (played.material ?? 0) < 0
        let gain = (best.material ?? 0) > 0
        let before = ThreatMap(root)
        if loss, let target = first.target {
            if let prior = history.boards.dropLast().last, let last = history.moves.last,
               last.to == target, prior.captures(last) { return .failedRecapture }
            if !before.incomplete, before.candidates.contains(where: { $0.move == first.move }),
               (first.gain ?? 0) > 0 { return .poisonedCapture }
            if reply.recapture { return .badTrade }
        }
        if loss, let target = reply.target, answer.target != target, (reply.gain ?? 0) > 0 {
            let after = ThreatMap(first.position, previous: root)
            if !before.incomplete, !after.incomplete,
               let threat = after.candidates.first(where: { $0.move == reply.move }) {
                if threat.isNew { return .allowed }
                if before.candidates.contains(where: { $0.move == reply.move && $0.target == target }) {
                    return .ignored
                }
            }
        }
        if gain, let chance = missedCapture(before, first: first, reply: reply) { return chance }
        if reply.position.inCheck { return .counterattack }
        guard gain, played.material == 0 else { return nil }
        if first.position.inCheck { return .emptyCheck }
        if first.target != nil, reply.recapture, reply.change == 0 { return .emptyCapture }
        return nil
    }

    private func missedCapture(_ before: ThreatMap, first: ExplanationLine.Step, reply: ExplanationLine.Step) -> Failure? {
        if let target = best.first.target, !before.incomplete,
           before.candidates.contains(where: { $0.move == best.first.move }),
           first.target != target, first.position.pieces[target] == root.pieces[target] {
            let pending = ThreatMap(first.position)
            let after = ThreatMap(reply.position)
            if !pending.incomplete, pending.candidates.contains(where: { $0.move == best.first.move }),
               !after.incomplete, !reply.position.inCheck {
                if reply.move.from == target, !after.candidates.contains(where: { $0.target == reply.move.to }) {
                    return .escape
                }
                if after.inspect(target)?.defenders.contains(reply.move.to) == true,
                   !after.candidates.contains(where: { $0.target == target }) {
                    return .defense
                }
            }
        }
        return nil
    }
}

public extension Position {
    /// Match by position and move, never by searching the rendered text for
    /// notation. A hypothetical capture can also be the follow-up in a line.
    func conflicts(with refuted: Set<Move>, from root: Position, lines: [[String]]) -> Bool {
        for moves in lines {
            guard let steps = root.replay(moves) else { continue }
            for index in steps.indices where (index == 0 ? root : steps[index - 1].position) == self {
                if refuted.contains(steps[index].move) { return true }
                if steps.indices.contains(index + 1), refuted.contains(steps[index + 1].move) { return true }
            }
        }
        return false
    }
}
