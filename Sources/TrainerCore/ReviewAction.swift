extension Game {
    static let quietMove = "A quiet move."

    func reviewAction(at index: Int, analysis: GameAnalysis?, refuted: Set<Move> = []) -> String {
        ReviewAction(game: self, index: index, result: analysis?.reportMove(at: index)?.assessment)
            .text(refuted: refuted)
    }
}

/// Both choices share the position and history before the decision. Only the
/// played move can use the following move in the game as evidence.
struct ReviewAction {
    let game: Game
    let index: Int
    let result: Assessment?
    var alternative: (move: Move, facts: MoveExplanation?)? = nil

    var move: Move { alternative?.move ?? game.moves[index] }
    var before: Position { game.positions[index] }
    var after: Position { alternative.map { before.playing($0.move) } ?? game.positions[index + 1] }
    var san: String { alternative.map { before.san($0.move) } ?? game.san[index] }

    func sentence(_ action: String) -> String {
        if alternative != nil { return "\(san) \(action)" }
        return action.prefix(1).uppercased() + action.dropFirst()
    }

    func text(refuted: Set<Move> = []) -> String {
        let piece = before.pieces[move.from]
        let role = TacticalOpportunity.role(piece)
        if san.hasSuffix("#") { return alternative == nil ? "Checkmate." : "\(san) is checkmate." }

        let promotion = move.promotion.map { " and promotes to a \(TacticalOpportunity.role($0))" } ?? ""
        if before.captures(move) {
            let suffix = before.pieces[move.to] == " " ? " en passant" : ""
            let victim = suffix.isEmpty ? TacticalOpportunity.role(before.pieces[move.to]) : "pawn"
            if index > 0, game.moves[index - 1].to == move.to,
               game.positions[index - 1].captures(game.moves[index - 1]) {
                let target = alternative == nil ? "on \(squareName(move.to))" : "the \(victim)"
                return sentence("takes back \(target)\(promotion).")
            }
            if move.promotion == nil {
                let line = proof?.best
                let amount = line?.puzzleMaterial
                if let line, (line.first.gain ?? 0) > 0, let amount, amount > 0 {
                    if amount == line.first.change { return sentence("wins a \(victim)\(suffix).") }
                    return sentence("wins material by taking the \(victim)\(suffix).")
                }
                if (line?.reply?.recapture == true && line?.reply?.change == 0 && amount == 0) ||
                    (result == nil && alternative == nil && evenTrade) {
                    return sentence(role == victim ? "trades \(role)s\(suffix)." : "trades a \(role) for a \(victim).")
                }
            }
            return sentence("takes the \(victim)\(suffix)\(promotion).")
        }
        if let promoted = move.promotion { return sentence("promotes to a \(TacticalOpportunity.role(promoted)).") }
        if let save = defense { return save }
        if san.hasPrefix("O-O") { return sentence(move.to > move.from ? "castles kingside." : "castles queenside.") }
        if let threat = threat(refuted: refuted) { return threat }
        if after.inCheck { return sentence("gives check.") }
        let file = move.from % 8
        if move.from / 8 == (before.turn == .white ? 0 : 7),
           ("Nn".contains(piece) && [1, 6].contains(file)) || ("Bb".contains(piece) && [2, 5].contains(file)),
           !game.moves.prefix(index).contains(where: { $0.from == move.from || $0.to == move.from }) {
            return sentence("develops the \(role).")
        }
        return alternative == nil ? Game.quietMove : "\(san) was better."
    }

    var proof: MoveExplanation? {
        if let alternative {
            guard (result?.reviewEvidence?.late.best.mate ?? 0) >= 0 else { return nil }
            return alternative.facts
        }
        guard let result, result.playedLine.first == move.uci, result.scores?.usable == true,
              (result.reviewEvidence?.late.played.mate ?? 0) >= 0,
              let history = try? LabLine(start: game.positions[0], moves: Array(game.moves.prefix(index))),
              history.intendedClaims.isEmpty else { return nil }
        return MoveExplanation(history: history, assessment: result, usePlayed: true)
    }

    private var evenTrade: Bool {
        guard game.moves.indices.contains(index + 1), game.moves[index + 1].to == move.to,
              let trade = ExplanationLine(root: before, moves: game.moves[index...index + 1].map(\.uci))
        else { return false }
        return trade.steps[1].recapture && trade.steps[0].gain == 0 && trade.settledChange == 0
    }

    private var defense: String? {
        let prior = ThreatMap(before)
        let dangers = prior.candidates.filter { before.pieces[$0.target].isUppercase == (before.turn == .white) }
        guard !prior.incomplete, !dangers.isEmpty || before.checkedKing == move.from else { return nil }
        let after = self.after
        let current = ThreatMap(after)
        guard !current.incomplete else { return nil }
        let attacker = before.checkedKing == move.from ? prior.inspect(move.from)?.attackers.first :
            dangers.first { $0.target == move.from }?.move.from
        if let attacker, !current.candidates.contains(where: { $0.target == move.to }),
           current.inspect(move.to)?.attackers.contains(attacker) == false {
            let role = TacticalOpportunity.role(before.pieces[move.from])
            let source = TacticalOpportunity.role(before.pieces[attacker])
            return sentence("moves the \(role) away from the \(squareName(attacker)) \(source).")
        }
        for danger in dangers where danger.target != move.from && !after.inCheck {
            let target = danger.target
            if !current.candidates.contains(where: { $0.target == target }), let info = current.inspect(target),
               info.defenders.contains(move.to) || !info.attackers.contains(danger.move.from) {
                return sentence("protects the \(TacticalOpportunity.role(before.pieces[target])) on \(squareName(target)).")
            }
        }
        return nil
    }
}
