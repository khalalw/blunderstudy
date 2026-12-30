import Foundation

/// Both scores are rooted before the decision, from the mover's perspective.
/// These bands affect wording only. Require the same transition at both budgets.
enum ReviewBalance: String {
    case worse, equal, slight = "slightly better", clear = "clearly better", winning

    init(centipawns: Int) {
        switch centipawns {
        case 300...: self = .winning
        case 125...: self = .clear
        case 50...: self = .slight
        case (-49)...: self = .equal
        default: self = .worse
        }
    }

    // Older saved searches have only 2W + D. Use broad bands on that scale
    // directly, without converting the expected score back to centipawns.
    init(expected: Int) {
        switch expected {
        case 1900...: self = .winning
        case 1500...: self = .clear
        case 1150...: self = .slight
        case 851...: self = .equal
        default: self = .worse
        }
    }
}

extension Assessment {
    func reviewChange(mine: Bool) -> String? {
        guard let scores, hasTrainingScores ? trainingGrade == .miss : stable && scores.usable else { return nil }
        let before, after: ReviewBalance
        if let pair = reviewEvidence {
            guard pair.valid, !pair.playedWasBest,
                  let a = pair.early.best.centipawns, let b = pair.late.best.centipawns,
                  let c = pair.early.played.centipawns, let d = pair.late.played.centipawns,
                  a > c, b > d, ReviewBalance(centipawns: a) == ReviewBalance(centipawns: b),
                  ReviewBalance(centipawns: c) == ReviewBalance(centipawns: d) else { return nil }
            before = ReviewBalance(centipawns: a)
            after = ReviewBalance(centipawns: c)
        } else {
            guard scores.loss > 0, ReviewBalance(expected: scores.earlyBest) == ReviewBalance(expected: scores.best),
                  ReviewBalance(expected: scores.earlyPlayed) == ReviewBalance(expected: scores.played)
            else { return nil }
            before = ReviewBalance(expected: scores.best)
            after = ReviewBalance(expected: scores.played)
        }
        guard before != after else { return nil }
        let start = before == .equal ? "The position was equal" :
            (mine ? "You were " : "Your opponent was ") + before.rawValue
        let subject = mine ? "you’re" : (before == .equal ? "your opponent is" : "they’re")
        if before == .winning, after == .clear || after == .slight {
            let edge = after == .clear ? "a clear advantage" : "a small edge"
            return mine ? "Your winning position slipped to \(edge)." : "Your opponent’s winning position slipped to \(edge)."
        }
        let end = after == .equal ? "the position is equal" : "\(subject) \(after.rawValue)"
        return "\(start), but now \(end)."
    }

    /// Later moves can diverge or reach a draw while both budgets still
    /// support this particular reply. Recheck just the agreed legal prefix.
    func reviewReply(at board: Position) -> ExplanationLine.Step? {
        guard let witness, witness.discovery == best, playedLine.count >= 2,
              witness.played.starts(with: playedLine.prefix(2)) else { return nil }
        return ExplanationLine(root: board, moves: Array(playedLine.prefix(2)))?.steps.last
    }

    /// Do not imply a precise balance when the two evaluations disagree.
    func reviewBalance(mine: Bool) -> String? {
        guard let scores, scores.usable else { return nil }
        let first, last: Int
        let band: (Int) -> ReviewBalance
        if let pair = reviewEvidence {
            guard pair.valid, let a = pair.early.played.centipawns, let b = pair.late.played.centipawns else { return nil }
            first = a
            last = b
            band = { ReviewBalance(centipawns: $0) }
        } else {
            first = scores.earlyPlayed - 1000
            last = scores.played - 1000
            band = { ReviewBalance(expected: 1000 + $0) }
        }
        if band(first) == .equal, band(last) == .equal { return "The position stays about even." }
        guard first.signum() == last.signum(), band(abs(first)) == band(abs(last)) else { return nil }
        let ahead = (first > 0) == mine
        switch band(abs(first)) {
        case .slight: return ahead ? "You have a small edge." : "Your opponent has a small edge."
        case .clear: return ahead ? "You have a clear advantage." : "Your opponent has a clear advantage."
        case .winning: return ahead ? "You’re winning." : "Your opponent is winning."
        default: return nil
        }
    }
}

/// Keep the fallback for a refuted threat and the optional exchange lesson
/// tied to the same decision as the main commentary.
public struct ReviewNote: Sendable {
    public let text: String
    public let score: String?
    public let exchangeLesson: AttackLesson?

    init(_ text: String, score: String? = nil, exchangeLesson: AttackLesson? = nil) {
        self.text = text
        self.score = score
        self.exchangeLesson = exchangeLesson
    }
}

extension Assessment {
    fileprivate func generalLoss(mine: Bool) -> String? {
        guard hasTrainingScores || scores?.usable != false else { return nil }
        let who = mine ? "your" : "your opponent’s"
        let loss = reviewEvidence?.loss ?? scores?.loss ?? 0
        return "This made \(who) position \(loss >= 20 ? "much " : "")worse."
    }
}

/// A description of a graded decision. Never change a grade or the stored severity badge.
public enum MissedChance: String, Sendable {
    case win = "Missed win"
    case mate = "Missed mate"
    case draw = "Missed draw"
}

private extension GameAnalysis {
    /// Exact endgame results are described only after the table comparison is re-probed.
    func reviewedMiss(at index: Int) -> ReviewEvidence? {
        guard !hasEnding(at: index), mixed?[index]?.qualified?.exact != true, episode(at: index)?.exact != true,
              grade(at: index) == .miss, let result = reportMove(at: index)?.assessment,
              result.exactReview != true, result.scores?.usable == true, result.witness != nil,
              let pair = result.reviewEvidence, pair.valid, !pair.playedWasBest else { return nil }
        return pair
    }
}

extension Game {
    public func missedChance(at index: Int, analysis: GameAnalysis?) -> MissedChance? {
        guard !Task.isCancelled, moves.indices.contains(index), let analysis, analysis.gameID == (legacyKey ?? id),
              let pair = analysis.reviewedMiss(at: index), let result = analysis.reportMove(at: index)?.assessment,
              result.best != moves[index].uci, let better = positions[index].parse(result.best) else { return nil }
        // Only the reversible prefix can affect the draw history.
        let start = max(0, index - positions[index].reversibleCount)
        guard var line = try? LabLine(start: positions[start], moves: Array(moves[start..<index])),
              line.ended == nil else { return nil }
        let claim = line.claimable || !line.intendedClaims.isEmpty
        let checks = [pair.early, pair.late]
        if !claim, checks.allSatisfy({ ($0.best.mate ?? 0) > 0 && $0.played.mate == nil }) {
            // A stalemate ends the played line, so a normal variation cannot
            // verify it. Mate in one can be checked on the board itself.
            if positions[index].san(better).hasSuffix("#") ||
                MoveExplanation(history: line, assessment: result, reviewingMistake: true)?.missesMate == true {
                return .mate
            }
        }
        line.append(better)
        if !claim, !line.claimable, line.ended != .draw,
           checks.allSatisfy({ ReviewBalance(centipawns: $0.best.centipawns ?? 0) == .winning }),
           let first = pair.early.played.centipawns, let second = pair.late.played.centipawns,
           first < 50, ReviewBalance(centipawns: first) == ReviewBalance(centipawns: second) {
            return .win
        }

        // An evaluation close to zero alone cannot establish a drawing resource.
        guard checks.allSatisfy({ check in
            guard let best = check.best.centipawns, ReviewBalance(centipawns: best) == .equal else { return false }
            return (check.played.mate ?? 0) < 0 || (check.played.centipawns ?? 0) <= -300
        }) else { return nil }
        return claim || line.ended == .draw ? .draw : nil
    }

    /// The previous mover's losing score and this mover's winning score refer to
    /// the same board. Attribute the opportunity only if it was new on that move.
    private func winningChance(at index: Int, analysis: GameAnalysis, mine: Bool) -> String? {
        guard index > 0, let previous = analysis.reviewedMiss(at: index - 1),
              [previous.early, previous.late].allSatisfy({ check in
                  guard let best = check.best.centipawns, let played = check.played.centipawns else { return false }
                  return best >= -49 && played <= -300
              }), missedChance(at: index, analysis: analysis) == .win else { return nil }
        let move = san[index - 1]
        return mine ? "With \(move), your opponent gave you a winning position." :
            "With \(move), you gave your opponent a winning position."
    }

    func mistakeExplanation(at index: Int, result: Assessment, mine: Bool, inReport: Bool,
                            analysis: GameAnalysis) -> ReviewNote? {
        guard result.playedLine.first == moves[index].uci, result.best != moves[index].uci,
              let better = positions[index].parse(result.best) else { return nil }
        let history = try? LabLine(start: positions[0], moves: Array(moves.prefix(index)))
        if let history, history.claimable || !history.intendedClaims.isEmpty {
            return ReviewNote("A draw claim was available here.")
        }
        let after = positions[index + 1]
        if !after.inCheck, after.legalMoves.isEmpty, positions[index].san(better).hasSuffix("#"),
           missedChance(at: index, analysis: analysis) == .mate {
            return ReviewNote("\(san[index]) stalemates. \(positions[index].san(better)) was checkmate.")
        }
        if let history, history.board.labEnding, missedChance(at: index, analysis: analysis) == .draw {
            return ReviewNote("\(positions[index].san(better)) would have drawn immediately.")
        }
        let opportunity = winningChance(at: index, analysis: analysis, mine: mine)
        let change = opportunity ?? result.reviewChange(mine: mine)
        let score = change ?? result.generalLoss(mine: mine)
        let previous = index > 0 ? positions[index - 1] : nil
        let lesson = inReport ? result.exchangeLesson(at: positions[index], previous: previous) : nil
        let facts = history.flatMap { MoveExplanation(history: $0, assessment: result, reviewingMistake: true) }
        let alternative = positions[index].san(better)
        var text: String
        if let reason = facts?.mistakeReason {
            text = reason
        } else {
            let action = ReviewAction(game: self, index: index, result: result, alternative: (better, facts)).text()
            let named = "\(alternative) was better."
            let step = MoveComment(before: positions[index], move: moves[index], after: positions[index + 1])
            if let capture = step.alternativeCapture(better, action: action) {
                text = capture
            } else if action != named, action.hasPrefix(alternative + " "), !action.hasSuffix(" gives check.") {
                let why = action.dropFirst(alternative.count + 1)
                if why.hasPrefix("develops the "), index < 20, positions.first == Position(),
                   "Pp".contains(positions[index].pieces[moves[index].from]),
                   let purpose = step.pawnPurpose {
                    let role = TacticalOpportunity.role(positions[index].pieces[better.from])
                    text = "\(purpose) \(alternative) was better, bringing the \(role) into play immediately."
                } else if change != nil, !positions[index].captures(moves[index]) {
                    text = "The better move, \(alternative), \(why)"
                } else {
                    text = "\(named) It \(why)"
                }
            } else if let reply = result.reviewReply(at: positions[index]), history != nil {
                if reply.san == alternative {
                    let side = positions[index].turn == .white ? "White" : "Black"
                    text = "After \(san[index]), \(mine ? "your opponent" : "you") can play \(reply.san). Playing \(alternative) first was better for \(side)."
                } else if reply.target != nil {
                    // A bare reply can be one half of a trade. Show an
                    // agreed recapture or leave out the unresolved exchange.
                    if let tried = facts?.played, tried.first.target == nil, tried.shared.count >= 3,
                       tried.shared[2].recapture, tried.shared[2].change == 0,
                       tried.shared[2].settled == true {
                        let side = positions[index].turn == .white ? "White" : "Black"
                        text = "After \(san[index]) \(reply.san), \(side) can take back with \(tried.shared[2].san). \(named)"
                    } else {
                        text = named
                    }
                } else {
                    text = "After \(san[index]), \(mine ? "your opponent" : "you") can play \(reply.san). \(named)"
                }
            } else {
                text = [named, score].compactMap { $0 }.joined(separator: " ")
            }
        }
        if let opportunity, !text.hasSuffix(opportunity) {
            text += " \(opportunity)"
        } else if let change, !positions[index].captures(moves[index]), !text.contains(". ") {
            text += " \(change)"
        }
        return ReviewNote(text, score: score, exchangeLesson: lesson)
    }
}

extension VerifiedVariation {
    /// Quoting an exact price requires both searches to reach it and keep it.
    /// A temporary capture, an unresolved reply or a later refund is insufficient.
    var retainedAmount: Int? {
        guard let amount = material, amount != 0, keepsMaterialGain(forMover: amount > 0),
              [early, late].allSatisfy({ line in
                  guard line.settledChange != nil,
                        let first = line.steps.firstIndex(where: { $0.change != 0 }),
                        let end = line.steps.indices.dropFirst(first).first(where: { line.steps[$0].settled == true }),
                        line.steps[end].change == amount else { return false }
                  return line.steps[end...].allSatisfy {
                      $0.settled == false || ($0.settled == true && (amount < 0 ? $0.change <= amount : $0.change >= amount))
                  }
              }) else { return nil }
        return amount
    }

    var shortLine: String { shared.prefix(3).map(\.san).joined(separator: " ") }

    /// Name the exchange separately from the exact final material count.
    /// Both lines must take back the same attacker and retain most of the loss.
    var exchangeLoss: String? {
        guard let reply, let square = reply.target, (reply.gain ?? 0) > 0,
              first.target == nil, first.move.promotion == nil, reply.move.promotion == nil,
              [early, late].allSatisfy({ $0.keepsExchange(after: reply) }) else { return nil }
        let loss = TacticalOpportunity.role(first.position.pieces[square])
        let refund = TacticalOpportunity.role(reply.position.pieces[reply.move.to])
        return "\(first.san) allows \(reply.san), winning the \(loss) for a \(refund)."
    }

    var price: String? {
        if let exchangeLoss { return exchangeLoss }
        guard let value = retainedAmount, value < 0, let reply else { return nil }
        let start = first.san
        if let target = reply.target, reply.change == value, first.target == nil, first.move.promotion == nil,
           reply.move.promotion == nil, (reply.gain ?? 0) > 0,
           !reply.position.legalMoves.contains(where: { $0.to == reply.move.to && reply.position.captures($0) }) {
            let piece = TacticalOpportunity.role(first.position.pieces[target])
            return "\(start) allows \(reply.san), losing the \(piece) on \(squareName(target))."
        }
        let cost = value == -1 ? "a pawn’s worth of material" : "\(-value) points of material"
        if first.target != nil, reply.recapture, reply.change == value, let target = reply.target {
            let piece = TacticalOpportunity.role(first.position.pieces[target])
            return "\(start) allows \(reply.san) to take the \(piece) back, costing \(cost) in this line."
        }
        if let target = reply.target, first.target == nil {
            let victim = TacticalOpportunity.role(first.position.pieces[target])
            return "After \(start), \(reply.san) takes the \(victim) and the line costs \(cost)."
        }
        guard shared.prefix(3).last?.change == value else { return nil }
        return "The exchange after \(shortLine) costs \(cost)."
    }
}

private extension ExplanationLine {
    func keepsExchange(after reply: Step) -> Bool {
        guard steps.count >= 3, let last = steps.last else { return false }
        var take = 2
        if !steps[take].recapture {
            // A check or an even trade can interrupt the recapture. Verify
            // that the original attacker is still on the landing square.
            guard steps.count >= 5, steps[2].position.inCheck || steps[3].recapture,
                  steps[3].change == reply.change, steps[3].move.from != reply.move.to,
                  steps[2].move.promotion == nil, steps[3].move.promotion == nil else { return false }
            take = 4
        }
        let recapture = steps[take]
        // Changes are from the losing side's perspective. Require more than
        // half the deficit at the end, even beyond the first trade window.
        guard recapture.target == reply.move.to, recapture.move.promotion == nil,
              recapture.change < 0, last.change * 2 < recapture.change else { return false }
        let settled = steps[take...].lazy.filter { $0.settled == true }
        return !settled.isEmpty && settled.allSatisfy { $0.change * 2 < recapture.change }
    }
}

extension MoveExplanation {
    func reviewMotif(_ fact: TacticalFact) -> String {
        guard fact.motif == .deflection, best.shared.count >= 3, let reply = best.reply else { return fact.text }
        let defender = TacticalOpportunity.role(best.first.position.pieces[reply.move.from])
        let origin = squareName(reply.move.from)
        return "After \(best.first.san), \(reply.san) moves the \(defender) away from \(origin), so it can’t take back after \(best.shared[2].san)."
    }

    /// Keep Compare's verdict and wording independent of the game annotation.
    var mistakeReason: String? {
        guard let tried = played else { return nil }
        let better = best.first.san
        let move = tried.first.san
        if allowsMate {
            if let reply = tried.reply, reply.san.hasSuffix("#") { return "\(move) allows \(reply.san). \(better) was better." }
            let mate = forcedMate ? "forced mate" : "a mating line"
            let start = tried.reply.map { " starting with \($0.san)" } ?? ""
            return "\(move) allows \(mate)\(start). \(better) was better."
        }
        if missesMate {
            if better.hasSuffix("#") { return "\(move) misses checkmate. The better move was \(better)." }
            return "\(move) misses a mating line. The better continuation starts with \(best.shortLine)."
        }
        if let reply = tried.reply, let same = best.reply, reply.move == same.move, reply.target != nil,
           best.shared.count >= 3, best.shared[2].recapture, tried.shared.count >= 3, !tried.shared[2].recapture,
           !reply.position.legalMoves.contains(where: { $0.to == reply.move.to }) {
            return "\(move) allows \(reply.san). \(better) was better because \(best.shared[2].san) can answer \(same.san)."
        }
        let cost: String?
        if let fork = allowedFork {
            cost = fork.reason
        } else if materialEdge {
            cost = tried.price
        } else if let reply = tried.reply, let target = reply.target, best.reply?.target != target,
                  !best.first.position.legalMoves.contains(reply.move) {
            cost = tried.exchangeLoss
        } else {
            cost = nil
        }
        if let tactic = reviewShape?.tactic {
            return [cost, "\(better) was better because it \(tactic.action)"].compactMap { $0 }.joined(separator: " ")
        }
        if let cost { return "\(cost) \(better) was better." }
        if let fact = motifs.first(where: { $0.motif != .offer }) {
            if fact.motif == .discovery, best.shared.count >= 3 {
                let reply = best.shared[1], follow = best.shared[2]
                let piece = TacticalOpportunity.role(reply.position.pieces[follow.move.from])
                return "\(better) was better because it clears \(squareName(best.first.move.from)). " +
                    "After \(reply.san), the \(piece) on \(squareName(follow.move.from)) can play \(follow.san)."
            }
            return "\(better) was better. \(reviewMotif(fact))"
        }
        if let exposedKing {
            return "\(exposedKing) \(better) was better because it keeps the pawn on \(squareName(tried.first.move.from))."
        }
        if failure == .wrongOrder, best.shared.count >= 3 {
            return "Playing \(better) first was better. After \(best.shared[1].san), the line continues with \(best.shared[2].san)."
        }
        // A check, escape or new defender can explain the timing even
        // when a longer material calculation would be inconclusive.
        if let reply = tried.reply {
            let answer = reply.san
            if failure == .escape, let square = best.first.target, reply.move.from == square {
                return "\(move) lets the \(TacticalOpportunity.role(root.pieces[square])) escape with \(answer). \(better) was better."
            }
            if failure == .defense {
                return "After \(move), \(answer) defends \(squareName(best.first.move.to)). \(better) was better."
            }
            if let target = best.first.target, best.first.position.inCheck, !tried.first.position.inCheck,
               !best.first.position.legalMoves.contains(reply.move), failure == .tempo || failure == .wrongPiece {
                return "\(move) allows \(answer). \(better) was better because it takes the \(TacticalOpportunity.role(root.pieces[target])) with check."
            }
            if let target = reply.target, tried.losesToCapture, best.reply?.target != target,
               !best.first.position.legalMoves.contains(reply.move) {
                guard !reply.position.legalMoves.contains(where: { $0.to == reply.move.to }) else { return nil }
                let piece = TacticalOpportunity.role(tried.first.position.pieces[target])
                return "After \(move), \(answer) takes the \(piece) on \(squareName(target)). \(better) was better."
            }
        }
        if let capture = reviewAttack {
            let piece = TacticalOpportunity.role(best.first.position.pieces[capture.target])
            return "\(better) was better because it attacks the \(piece) on \(squareName(capture.target))."
        }
        if materialEdge, let value = best.retainedAmount, value > 0, best.shared.count > 1,
           best.shared.prefix(3).last?.change == value {
            return "\(better) was better. The line starting with \(best.shortLine) gains \(value) \(value == 1 ? "point" : "points") of material."
        }
        return nil
    }
}
