/// Two independently searched continuations of the same move. Agreement
/// about a score doesn't imply agreement about a reply or a trade.
struct VerifiedVariation {
    let early: ExplanationLine
    let late: ExplanationLine
    let shared: [ExplanationLine.Step]
    let material: Int?
    var first: ExplanationLine.Step { shared[0] }
    var reply: ExplanationLine.Step? { shared.count >= 2 ? shared[1] : nil }

    init?(history: LabLine, early: [String], late: [String], played: Bool = false) {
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
        material = Self.agreedAmount(a.firstTrade(played: played), b.firstTrade(played: played))
        shared = zip(a.steps, b.steps).prefix { $0.move == $1.move }.map(\.1)
    }

    static func agreedAmount(_ early: Int?, _ late: Int?) -> Int? {
        guard let early, let late, abs(early - late) <= 1 else { return nil }
        return abs(early) < abs(late) ? early : late
    }

    /// A local gain can be returned later, even after the first exchange
    /// window. The amounts can differ but the gain must survive in both lines.
    func keepsMaterialGain(forMover: Bool) -> Bool {
        let sign = forMover ? 1 : -1
        return [early, late].allSatisfy { line in
            guard let amount = line.firstTrade(played: !forMover), amount * sign > 0,
                  let start = line.steps.firstIndex(where: { $0.change != 0 }),
                  let end = line.steps.last, end.change * sign > 0 else { return false }
            return !line.steps[start...].contains { $0.settled == true && $0.change * sign <= 0 }
        }
    }

    /// Use the local exchange at the capture. The net balance can include
    /// unrelated material taken before the fork.
    func forkCaptures(at index: Int) -> [Move]? {
        var captures = [Move]()
        for line in [early, late] {
            guard line.steps.indices.contains(index), line.steps[index].target != nil,
                  (line.steps[index].gain ?? 0) > 0 else { return nil }
            captures.append(line.steps[index].move)
        }
        return captures
    }

    var losesToCapture: Bool {
        guard let reply, reply.target != nil, (reply.gain ?? 0) > 0 else { return false }
        return keepsMaterialGain(forMover: false)
    }

    func mates(forMover: Bool, within limit: Int = .max) -> Bool {
        [early, late].allSatisfy { line in
            line.steps.count <= limit && line.steps.count.isMultiple(of: 2) != forMover &&
            line.steps.last?.san.hasSuffix("#") == true
        }
    }

    /// Puzzle feedback retains its original full-line proof, including
    /// refunds after the shorter review window.
    var puzzleMaterial: Int? {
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

    init?(history: LabLine, assessment: Assessment, ply: Int = 0, usePlayed: Bool = false,
          reviewingMistake: Bool = false) {
        // GameAnalysis has already graded a reviewed mistake. Practice and
        // comparison still require their own verified verdict.
        let verified = assessment.stable && assessment.grade != nil && assessment.scores?.usable != false
        guard !Task.isCancelled, verified || (reviewingMistake && assessment.hasTrainingScores),
              assessment.exactReview != true, let witness = assessment.witness,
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
        if !usePlayed, reviewingMistake || assessment.grade == .miss,
           assessment.playedLine.starts(with: late.prefix(ply)),
           witness.played.starts(with: late.prefix(ply)), assessment.playedLine.indices.contains(ply),
           assessment.playedLine[ply] != late[ply] {
            guard let tried = VerifiedVariation(history: turn, early: Array(witness.played.dropFirst(ply)),
                                                  late: Array(assessment.playedLine.dropFirst(ply)), played: true) else { return nil }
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

    /// The searches can save different pieces, but the same attacker
    /// must take one of the original targets on its next turn.
    var allowedFork: (reason: String, escape: String?)? {
        guard !Task.isCancelled, !allowsMate, !missesMate, let played, let reply = played.reply,
              [best.early, best.late].allSatisfy({ $0.steps.count >= 2 && $0.steps[1].move != reply.move })
        else { return nil }
        let attack = MoveComment(before: played.first.position, move: reply.move, after: reply.position)
        guard let captures = played.forkCaptures(at: 3),
              let fork = attack.directFork(captures: captures) else { return nil }
        let targets = "\(attack.name(fork.first)) and \(attack.name(fork.second))"
        let reason = "\(played.first.san) allows \(reply.san), forking \(targets)."
        let better = best.first
        let square = better.move.from == played.first.move.from ? played.first.move.to : better.move.from
        guard square == fork.first || square == fork.second,
              better.position.legalMoves.contains(reply.move) else { return (reason, nil) }
        // Moving a target can leave a different pair under attack.
        let retry = TacticalShape.candidates(on: better.position, move: reply.move,
            after: better.position.playing(reply.move), includeExisting: true)
        guard !retry.contains(where: { $0.skill == .fork && $0.attacker == reply.move.to }) else { return (reason, nil) }
        let piece = TacticalOpportunity.role(root.pieces[better.move.from])
        return (reason, "\(better.san) moves the \(piece) away first.")
    }

    var balances: (best: Int, played: Int)? {
        guard let actual = played?.material, let better = best.material, better > actual else { return nil }
        return (better, actual)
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
            (best.puzzleMaterial ?? 0) > 0 && [best.early, best.late].allSatisfy { $0.steps.allSatisfy { $0.change > 0 } }
    }

    var opposition: Int? {
        LabLesson.Example.opposition(before: root, move: best.first.move, after: best.first.position)
    }

    /// A one-square win is a candidate only. The actual capture and a gain
    /// surviving the replies must appear in both lines.
    var created: ThreatMap.Threat? {
        guard best.shared.count >= 3, (best.puzzleMaterial ?? 0) > 0 else { return nil }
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
        guard let balances else { return false }
        return balances.best - balances.played >= 2
    }

    /// Both captures can give the same check and attack the same piece.
    /// Compare what is taken back on the next square, even if later play
    /// diverges too much to quote the final material balance.
    var followUpTrade: Int? {
        guard let played, let first = best.first.target, played.first.target == first,
              best.shared.count >= 4, played.shared.count >= 4,
              let square = best.shared[2].target, square != first,
              best.shared[3].change - played.shared[3].change >= 2 else { return nil }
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
           materialEdge || checkFirst || followUpTrade != nil { return .wrongPiece }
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
