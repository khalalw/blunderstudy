import CBlunderstudy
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
        guard !needsTables, !inCheck else { return nil }
        let result = st_recovery(native.state, quiet.wire, capture.wire, 1) { Task.isCancelled ? 1 : 0 }
        switch (ExchangeResult(rawValue: result.passed), ExchangeResult(rawValue: result.quiet)) {
        case (.disproved, _), (.proved, .proved): return nil
        case (.proved, .disproved): return .recoveryRemoved
        default: return .exchangeIncomplete
        }
    }

    /// Keep the caller's order on ties. Risk only prioritizes trials.
    func rankQuietMoves(_ moves: [Move], attacks: [Move], minimumGain: UInt8) -> [(move: Move, risk: Int)] {
        guard !attacks.isEmpty, !moves.isEmpty else { return moves.map { ($0, 3) } }
        var rows = moves.map { STQuiet(move: $0.wire, risk: 3) }
        let ok = st_quiet_risks(native.state, &rows, moves.count, attacks.map(\.wire), attacks.count, minimumGain) {
            Task.isCancelled ? 1 : 0
        }
        precondition(ok != 0, "Expected legal quiet moves")
        return rows.map { (move: Move($0.move), risk: Int($0.risk)) }.sorted { $0.risk < $1.risk }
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
