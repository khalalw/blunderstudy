/// A local comparison for an already played or explicitly revealed line.
/// This never determines whether a position was an opportunity or a move was sound.
public struct AttackLesson: Sendable {
    public enum Kind: String, Sendable {
        case existingThreat, abandonedDefender, movedIntoDanger, newlyProfitable, unknown
    }

    public let kind: Kind
    public let capture: Move
    /// The legal reply to the hypothetical capture before the defender moved.
    public let recapture: Move?
    public var target: Int { capture.to }
    public let detail: String

    public var title: String {
        switch kind {
        case .existingThreat: "Existing threat"
        case .abandonedDefender: "Defender moved away"
        case .movedIntoDanger: "Moved into danger"
        case .newlyProfitable: "Same attackers, new material gain"
        case .unknown: "Unclear exchange"
        }
    }

    /// Use just the first two plies. An illegal line, a different kind of
    /// target or a refuted gain supplies no lesson. Missing proof stays unknown.
    public init?(position: Position, previous: Position? = nil, line: [String]) {
        let steps = position.replayForDisplay(Array(line.prefix(2)))
        guard steps.count == 2, !Task.isCancelled else { return nil }
        let move = steps[0].move, after = steps[0].position, reply = steps[1].move
        let target = reply.to, victim = after.pieces[target]
        let names = ["q": "queen", "r": "rook", "b": "bishop", "n": "knight"]
        guard let name = names[victim.lowercased()] else { return nil }
        let result = after.exchangeResult(reply, minimum: 2)
        guard result != .disproved else { return nil }
        capture = reply
        let square = squareName(target)
        let taking = "\(steps[1].san) from \(squareName(reply.from))"
        let played = steps[0].san
        if result == .proved, move.to == target, move.promotion == nil {
            kind = .movedIntoDanger
            recapture = nil
            detail = "\(played) puts the \(name) on \(square). \(taking) gains at least two points in exchanges there."
            return
        }
        // A pass is only a local test. Require the same attacker, target and
        // legal capture, including the promotion choice, on both boards.
        if result == .proved, position.pieces[target] == victim, !position.inCheck,
           let passed = position.afterPass, passed.legalMoves.contains(reply) {
            switch passed.exchangeResult(reply, minimum: 2) {
            case .proved:
                recapture = nil
                let threat = "\(passed.san(reply)) from \(squareName(reply.from))"
                if let previous, let last = Self.changedExchange(previous, position, passed, reply) {
                    kind = .newlyProfitable
                    detail = "After \(previous.san(last)), \(threat) gained at least two points on \(square). No new legal attacker joined in."
                } else {
                    kind = .existingThreat
                    detail = "Even before \(played), \(threat) could gain at least two points by trading on \(square)."
                }
                return
            case .disproved:
                let replies = passed.playing(reply).legalMoves.filter { $0.to == target }
                if replies.count == 1, let defense = replies.first, defense.from == move.from,
                   !steps[1].position.legalMoves.contains(where: { $0.to == target }) {
                    kind = .abandonedDefender
                    recapture = defense
                    let piece = position.pieces[move.from].lowercased()
                    let defender = names[piece] ?? (piece == "p" ? "pawn" : "king")
                    detail = "The \(defender) on \(squareName(move.from)) could recapture on \(square). After \(played), \(taking) takes the \(name) with no immediate recapture."
                    return
                }
            case .incomplete: break
            }
        }
        kind = .unknown
        recapture = nil
        detail = "The exchange comparison is inconclusive."
    }

    // Do not attribute the change to the opponent's move unless the target,
    // legal attackers and actual transition are all verified. No attacker
    // could previously achieve the same two-point gain on this square.
    private static func changedExchange(_ before: Position, _ position: Position,
                                        _ passed: Position, _ reply: Move) -> Move? {
        let target = reply.to
        guard before.turn == passed.turn, before.pieces[target] == position.pieces[target] else { return nil }
        let old = before.legalMoves.filter { $0.to == target }
        guard old.contains(reply), Set(old) == Set(passed.legalMoves.filter { $0.to == target }),
              old.allSatisfy({ before.exchangeResult($0, minimum: 2) == .disproved }) else { return nil }
        return before.legalMoves.first { before.playing($0) == position }
    }
}

extension Assessment {
    /// An explanation belongs to a completed game. Require the *same* capture
    /// at both budgets, even if both searches agree on the grade.
    public func exchangeLesson(for decision: Decision) -> AttackLesson? {
        guard stable, grade == .miss, mateOpportunity == nil, let witness,
              reviewEvidence?.early.played.mate == nil, reviewEvidence?.late.played.mate == nil,
              playedLine.count >= 2, playedLine.first == decision.example.uci,
              witness.played.prefix(2).elementsEqual(playedLine.prefix(2)),
              let lesson = AttackLesson(position: decision.position, previous: decision.previous, line: playedLine),
              lesson.kind != .unknown else { return nil }
        return lesson
    }
}
