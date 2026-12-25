extension Game {
    static let quietMove = "A quiet move."

    /// One observable event from the completed game. Only saved continuations
    /// can turn a capture into a claimed gain or a material attack into a threat.
    func reviewAction(at index: Int, analysis: GameAnalysis?, refuted: Set<Move> = []) -> String {
        let move = moves[index]
        let before = positions[index], after = positions[index + 1]
        let piece = before.pieces[move.from]
        let role = TacticalOpportunity.role(piece)
        if san[index].hasSuffix("#") { return "Checkmate." }

        let capture = before.captures(move)
        let promotion = move.promotion.map { " and promotes to a \(TacticalOpportunity.role($0))" } ?? ""
        if capture, index > 0, moves[index - 1].to == move.to, positions[index - 1].captures(moves[index - 1]) {
            return "Takes back on \(squareName(move.to))\(promotion)."
        }
        if capture {
            let suffix = before.pieces[move.to] == " " ? " en passant" : ""
            let victim = suffix.isEmpty ? TacticalOpportunity.role(before.pieces[move.to]) : "pawn"
            if move.promotion == nil {
                let line = playedProof(at: index, analysis: analysis)?.best
                let amount = line?.puzzleMaterial
                if let line, (line.first.gain ?? 0) > 0, let amount, amount > 0 {
                    if amount == line.first.change { return "Wins a \(victim)\(suffix)." }
                    return "Wins material by taking the \(victim)\(suffix)."
                }
                if (line?.reply?.recapture == true && line?.reply?.change == 0 && amount == 0) ||
                    (analysis?.reportMove(at: index) == nil && evenTrade(at: index)) {
                    return role == victim ? "Trades \(role)s\(suffix)." : "Trades a \(role) for a \(victim)."
                }
            }
            return "Takes the \(victim)\(suffix)\(promotion)."
        }
        if let promoted = move.promotion { return "Promotes to a \(TacticalOpportunity.role(promoted))." }
        if let save = defense(at: index) { return save }
        if san[index].hasPrefix("O-O") { return move.to > move.from ? "Castles kingside." : "Castles queenside." }
        if let threat = reviewThreat(at: index, analysis: analysis, refuted: refuted) { return threat }
        if after.inCheck { return "Gives check." }
        let file = move.from % 8
        if move.from / 8 == (before.turn == .white ? 0 : 7),
           ("Nn".contains(piece) && [1, 6].contains(file)) || ("Bb".contains(piece) && [2, 5].contains(file)),
           !moves.prefix(index).contains(where: { $0.from == move.from || $0.to == move.from }) {
            return "Develops the \(role)."
        }
        return Self.quietMove
    }

    func playedProof(at index: Int, analysis: GameAnalysis?) -> MoveExplanation? {
        guard let result = analysis?.reportMove(at: index)?.assessment,
              result.playedLine.first == moves[index].uci, result.scores?.usable == true,
              (result.reviewEvidence?.late.played.mate ?? 0) >= 0,
              let history = try? LabLine(start: positions[0], moves: Array(moves.prefix(index))),
              history.intendedClaims.isEmpty else { return nil }
        return MoveExplanation(history: history, assessment: result, usePlayed: true)
    }

    private func evenTrade(at index: Int) -> Bool {
        // Without analysis, describe only an exchange actually completed on the board.
        guard moves.indices.contains(index + 1), moves[index + 1].to == moves[index].to,
              let trade = ExplanationLine(root: positions[index], moves: moves[index...index + 1].map(\.uci))
        else { return false }
        return trade.steps[1].recapture && trade.steps[0].gain == 0 && trade.settledChange == 0
    }

    private func defense(at index: Int) -> String? {
        let move = moves[index], before = positions[index], after = positions[index + 1]
        let prior = ThreatMap(before)
        let dangers = prior.candidates.filter { before.pieces[$0.target].isUppercase == (before.turn == .white) }
        guard !prior.incomplete, !dangers.isEmpty || before.checkedKing == move.from else { return nil }
        let current = ThreatMap(after)
        guard !current.incomplete else { return nil }
        let attacker = before.checkedKing == move.from ? prior.inspect(move.from)?.attackers.first :
            dangers.first { $0.target == move.from }?.move.from
        if let attacker, !current.candidates.contains(where: { $0.target == move.to }),
           current.inspect(move.to)?.attackers.contains(attacker) == false {
            let role = TacticalOpportunity.role(before.pieces[move.from])
            let source = TacticalOpportunity.role(before.pieces[attacker])
            return "Moves the \(role) away from the \(squareName(attacker)) \(source)."
        }
        for danger in dangers where danger.target != move.from && !after.inCheck {
            let target = danger.target
            if !current.candidates.contains(where: { $0.target == target }), let info = current.inspect(target),
               info.defenders.contains(move.to) || !info.attackers.contains(danger.move.from) {
                return "Protects the \(TacticalOpportunity.role(before.pieces[target])) on \(squareName(target))."
            }
        }
        return nil
    }
}
