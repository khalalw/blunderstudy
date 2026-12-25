import Foundation

extension MaterialSearch {
    /// A mate score alone cannot replace evidence of a material loss.
    /// Require both comparisons to show a clear loss and both continuations
    /// to reach checkmate. The preview still checks the capture and defense.
    func hasVerifiedMatingLoss(on board: Position, after move: Move) -> Bool {
        guard adverseMate, assessment.stable, assessment.grade == .miss,
              let scores = assessment.scores, scores.usable, scores.loss > 10,
              earlierPlayed.first == move.uci, assessment.playedLine.first == move.uci else { return false }
        let after = board.playing(move)
        return after.isMatingLine(Array(earlierPlayed.dropFirst())) &&
            after.isMatingLine(Array(assessment.playedLine.dropFirst()))
    }
}

extension Position {
    /// Called only for a verified legal quiet move and the same legal capture
    /// on both branches. Did the quiet move itself prevent a compensating trade?
    func recoveryStop(after quiet: Move, capture: Move) -> PreviewStop? {
        guard !needsTables, !inCheck, let passed = afterPass else { return nil }
        let floor = balance(for: turn) - 1
        func recovery(_ taken: Position) -> ExchangeResult {
            guard let minimum = UInt8(exactly: floor - taken.balance(for: turn)), minimum > 0 else {
                return .incomplete
            }
            for reply in taken.legalMoves where reply.to != capture.to && taken.captures(reply) {
                let result = taken.exchangeResult(reply, minimum: minimum)
                if result != .disproved { return result }
            }
            return .disproved
        }
        switch recovery(passed.playing(capture)) {
        case .incomplete: return .exchangeIncomplete
        case .disproved: return nil
        case .proved: break
        }
        switch recovery(playing(quiet).playing(capture)) {
        case .incomplete: return .exchangeIncomplete
        case .disproved: return .recoveryRemoved
        case .proved: return nil
        }
    }

    /// Order only already eligible moves. Look for an immediate recovery
    /// anywhere on the board, including counterplay away from the target.
    /// This is a search priority, never a substitute for either engine line.
    func rankQuietMoves(_ moves: [Move], attacks: [Move], minimumGain: UInt8) -> [(move: Move, risk: Int)] {
        let ceiling = balance(for: turn) - Int(minimumGain)
        func risk(after taken: Position) -> Int {
            var recapturable = false
            for reply in taken.legalMoves where taken.captures(reply) || reply.promotion != nil {
                let next = taken.playing(reply)
                guard next.balance(for: turn) > ceiling else { continue }
                guard reply.promotion == nil, next.legalMoves.contains(where: { recapture in
                    recapture.to == reply.to && recapture.promotion == nil &&
                        next.playing(recapture).balance(for: turn) <= ceiling
                }) else { return 2 }
                recapturable = true
            }
            return recapturable ? 1 : 0
        }
        return moves.map { move in
            let after = playing(move)
            let risks = after.legalMoves.compactMap { capture -> Int? in
                guard attacks.contains(capture), after.exchangeResult(capture, minimum: minimumGain) == .proved
                else { return nil }
                return risk(after: after.playing(capture))
            }
            return (move: move, risk: risks.min() ?? 3)
        }.sorted { $0.risk < $1.risk }
    }
}

extension MaterialProbe {
    /// Preserve the first two v2 searches. For a supplemental trial prefer a
    /// different source on ties, then the existing development and UCI order.
    func thirdQuiet() -> Move? {
        guard let first = neglect, let second = alternate else { return nil }
        return nextQuiet(excluding: [first, second])
    }

    func nextQuiet(excluding tried: Set<Move>) -> Move? {
        guard let target = targets.first else { return nil }
        let remaining = quietCandidates.filter { !tried.contains($0) }
        guard !remaining.isEmpty else { return nil }
        let sources = Set(tried.map(\.from))
        let other = remaining.filter { !sources.contains($0.from) }
        let same = remaining.filter { sources.contains($0.from) }
        return board.rankQuietMoves(other + same,
            attacks: board.exchangeThreats(to: target, minimum: minimumGain), minimumGain: minimumGain).first?.move
    }

    /// An inferior capture after a defense can leave the target apparently
    /// loose. Show the actual answer to that capture, never an unrelated PV.
    /// The caller already established a decisive loss for the capturing side.
    func refutation(_ check: MaterialSearch, witness: MaterialSearch, defense: Move,
                    capture: Move, history: LabLine) -> [String]? {
        guard let target = targets.first, target == capture.to, check.decisiveLoss, !check.bestHasMate,
              let answer = check.earlierPlayed.dropFirst().first,
              check.assessment.playedLine.dropFirst().first == answer else { return nil }
        let floor = board.balance(for: board.turn) - 1
        let forced = [check.earlierPlayed, check.assessment.playedLine].map { [defense.uci] + $0 }
        for line in forced {
            // Replaying the forced reply also checks for *another* untested
            // profitable capture on the target. Withhold if one remains.
            guard line.count >= 6, line[1] == capture.uci,
                  defenseProblem(line, target: target, preview: true) == nil,
                  let steps = board.replay(line),
                  steps.dropFirst(2).allSatisfy({ $0.position.balance(for: board.turn) >= floor }) else { return nil }
        }
        let childBest = [check.earlierBest, check.assessment.bestLine].map { [defense.uci] + $0 }
        for line in [witness.earlierBest, witness.assessment.bestLine] + childBest {
            guard line.count >= 6, history.supportsProof(line, defense: true, revision: revision),
                  case let .unanswered(move, reply) = defenseProblem(line, target: target, preview: true),
                  move == defense, reply == capture else { return nil }
        }
        return forced.last
    }

    /// Compare the surviving attack from the attacker's perspective. The
    /// engine status alone cannot establish whether the material came back.
    func captureStatus(_ search: MaterialSearch?, defense: Move, capture: Move, history: LabLine) -> PreviewStop {
        guard let search, search.assessment.stable, !search.adverseMate, search.matingLine == nil,
              search.earlierBest.first == search.assessment.best,
              search.assessment.bestLine.first == search.assessment.best else { return .captureUnclear }
        let ceiling = board.balance(for: board.turn) - Int(minimumGain)
        for line in [search.earlierBest, search.assessment.bestLine, search.earlierPlayed, search.assessment.playedLine] {
            let full = [defense.uci] + line
            guard full.count >= 6,
                  history.supportsProof(full, defense: true, revision: revision >= 15 ? revision : MaterialReview.previousVersion),
                  board.replay(full)?.last?.position.legalMoves.isEmpty == false else { return .captureUnclear }
        }
        for line in [search.earlierPlayed, search.assessment.playedLine] {
            guard line.first == capture.uci, let steps = board.replay([defense.uci] + line),
                  steps[1].position.balance(for: board.turn) <= ceiling else { return .captureUnclear }
            if search.decisiveLoss {
                guard steps.dropFirst(2).allSatisfy({ $0.position.balance(for: board.turn) > ceiling }) else {
                    return .captureUnclear
                }
            } else if !search.sound || !steps.dropFirst().allSatisfy({ $0.position.balance(for: board.turn) <= ceiling }) {
                return .captureUnclear
            }
        }
        return search.decisiveLoss ? .captureRefuted : .captureStands
    }
}
