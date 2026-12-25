import CBlunderstudy

/// A legal replay with local board facts. Search agreement and draw history
/// belong to the caller. A single-square gain alone is never a verified win.
struct ExplanationLine: Sendable {
    struct Step: Sendable {
        let move: Move
        let san: String
        let position: Position
        /// Victim square before the move. May differ from the landing square.
        let target: Int?
        let recapture: Bool
        /// Exchange gain for the capturing side, nil if unknown or no capture.
        let gain: Int?
        /// Cumulative material change for the root mover.
        let change: Int
        let settled: Bool?
    }

    let root: Position
    let steps: [Step]

    var settledChange: Int? {
        guard let last = steps.last, last.settled == true else { return nil }
        return last.change
    }

    /// Only a settled position can set the amount. Subsequent captures
    /// can be temporary, so compare settled balances to that first one.
    func firstTrade(played: Bool) -> Int? {
        guard let start = steps.firstIndex(where: { $0.target != nil || $0.move.promotion != nil })
        else { return settledChange }
        guard let end = steps.indices.dropFirst(start).first(where: { steps[$0].settled == true }),
              !steps[start...end].contains(where: { $0.settled == nil }) else { return nil }
        let amount = steps[end].change
        func holds(_ change: Int) -> Bool {
            played ? change <= amount + 1 : change >= amount - 1
        }
        let replies = steps.dropFirst(end + 1).prefix(6)
        for reply in replies {
            guard let settled = reply.settled else { return nil }
            if settled && !holds(reply.change) { return nil }
        }
        // A delayed recapture can still be pending at the boundary. A check
        // elsewhere is no reason to discard an already settled exchange.
        if let last = replies.last, last.settled == false,
           let landing = steps[start..<replies.endIndex].last(where: { $0.target != nil || $0.move.promotion != nil })?.move.to {
            guard holds(last.change) else { return nil }
            let board = last.position
            for move in board.legalMoves where move.to == landing && board.captures(move) {
                let after = board.playing(move).balance(for: root.turn) - root.balance(for: root.turn)
                if !holds(after) { return nil }
            }
        }
        return amount
    }

    init?(root: Position, moves: [String]) {
        guard !Task.isCancelled, (1...4096).contains(moves.count),
              moves.allSatisfy({ (4...5).contains($0.utf8.count) }) else { return nil }
        let line = moves.joined(separator: " ")
        var rows = [STPlyFact](repeating: STPlyFact(), count: moves.count)
        let count = rows.withUnsafeMutableBufferPointer { output in
            line.withCString { st_explain(root.native.state, $0, line.utf8.count, output.baseAddress, output.count) }
        }
        guard count == moves.count, !Task.isCancelled else { return nil }
        self.root = root
        steps = rows.map { row in
            Step(move: Move(row.step.move), san: row.step.notation, position: Position(row.step.board),
                 target: row.target == 64 ? nil : Int(row.target), recapture: row.recapture == 1,
                 gain: row.gain == .min ? nil : Int(row.gain), change: Int(row.change),
                 settled: row.settled == 0 ? nil : row.settled == 1)
        }
    }
}
