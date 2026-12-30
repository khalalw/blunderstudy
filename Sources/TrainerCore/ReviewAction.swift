extension Game {
    static let quietMove = "A quiet move."

    func reviewAction(at index: Int, analysis: GameAnalysis?, refuted: Set<Move> = []) -> String {
        ReviewAction(game: self, index: index, result: analysis?.reportMove(at: index)?.assessment)
            .text(refuted: refuted, mark: quality(at: index, analysis: analysis))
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

    func text(refuted: Set<Move> = [], mark: MoveQuality? = nil) -> String {
        let note = MoveComment(before: before, move: move, after: after, positiveOnly: mark?.positiveComment == true)
        let action = observation(note, refuted: refuted)
        return alternative == nil ? note.captureLead(action) : action
    }

    private func observation(_ note: MoveComment, refuted: Set<Move>) -> String {
        let piece = note.piece
        let role = note.role
        if san.hasSuffix("#") { return note.checkmate ?? "\(san) is checkmate." }
        if alternative == nil, after.labEnding, after.deadMaterial || after.legalMoves.isEmpty,
           let ending = note.endingIdea { return ending }
        let facts = proof
        let describeStructure = alternative == nil && (result == nil || result?.best == move.uci)
        let allowBoardFacts = result.map {
            $0.exactReview != true && $0.trainingGrade != .miss && $0.playedLine.first == move.uci &&
                $0.mateOpportunity == nil && $0.reviewEvidence?.early.played.mate == nil &&
                $0.reviewEvidence?.late.played.mate == nil
        } ?? true
        if alternative == nil, refuted.isEmpty {
            if let facts, let reason = note.winningIdea(facts) { return reason }
            if let played = gameSequence { return played }
            let captures = if let facts { facts.best.forkCaptures(at: 2) } else { [Move]() }
            if let attack = note.doubleAttack(followedBy: nil, forkCaptures: captures) { return attack }
            if before.captures(move), let pin = note.pin { return pin }
            if facts == nil, let trap = note.trappedPiece() { return trap }
            if let idea = note.openingIdea { return idea }
            // An inconclusive search can still leave a legal board observation.
            // In that case only the recorded game can supply a continuation.
            if facts == nil, allowBoardFacts {
                let replies = game.moves.indices.dropFirst(index + 1).prefix(3).map { (game.moves[$0], game.san[$0]) }
                if let idea = note.pinIdea(following: replies, inGame: true) { return idea }
            }
        } else if alternative != nil, refuted.isEmpty, let facts, !facts.best.mates(forMover: true),
                  let reason = note.pinIdea(in: facts.best) {
            return note.captureLead(reason)
        }
        let opening = alternative == nil && refuted.isEmpty && index < 20 && game.positions.first == Position()
            ? Array(game.moves.prefix(index)) : nil
        // An incomplete search can withhold a variation, but it cannot
        // invalidate a mate in one demonstrated by a legal reply.
        if alternative == nil, move.promotion == nil {
            let describeCapture = before.captures(move) && ("RrQq".contains(before.pieces[move.to]) || evenTrade)
            if !describeCapture, let attack = threat(refuted: refuted) { return attack }
            if !describeCapture, result != nil, allowBoardFacts,
               let observation = ReviewAction(game: game, index: index, result: nil).threat(refuted: refuted) {
                return observation
            }
            if !before.captures(move), let save = note.preventsMate ?? defense { return save }
            if before.captures(move), let opening, let chase = note.openingPrinciple(history: opening) {
                return chase
            }
            if !describeCapture, let pin = note.pin { return pin }
        }
        let promotion = move.promotion.map { " and promotes to a \(TacticalOpportunity.role($0))" } ?? ""
        if before.captures(move) {
            if describeStructure, game.moves.dropFirst(index + 1).first?.to != move.to,
               facts?.best.reply?.recapture != true, let change = note.captureStructure { return change }
            let suffix = before.pieces[move.to] == " " ? " en passant" : ""
            let victim = suffix.isEmpty ? TacticalOpportunity.role(before.pieces[move.to]) : "pawn"
            if index > 0, game.moves[index - 1].to == move.to,
               game.positions[index - 1].captures(game.moves[index - 1]) {
                if victim == "queen", alternative == nil {
                    return "\(san) takes the queen in return\(promotion)."
                }
                return sentence("takes back the \(victim)\(promotion).")
            }
            if move.promotion == nil {
                let line = facts?.best
                let amount = line?.puzzleMaterial
                if let line, (line.first.gain ?? 0) > 0, let amount, amount > 0 {
                    if amount == line.first.change { return sentence("wins a \(victim)\(suffix).") }
                    return sentence("wins material by taking the \(victim)\(suffix).")
                }
                if alternative == nil, "NnBb".contains(piece), "NnBb".contains(before.pieces[move.to]),
                   role != victim, let reply = game.moves.dropFirst(index + 1).first, reply.to == move.to {
                    let side = after.turn == .white ? "White" : "Black"
                    return "\(san) takes the \(victim). \(side) took the \(role) back with \(after.san(reply))."
                }
                if (line?.reply?.recapture == true && line?.reply?.change == 0 && amount == 0) ||
                    (alternative == nil && evenTrade) {
                    return sentence(role == victim ? "trades \(role)s\(suffix)." : "trades a \(role) for a \(victim).")
                }
                if let check = note.uncoveredCheck { return alternative == nil ? check : note.captureLead(check) }
            }
            if alternative == nil, move.promotion == nil, suffix.isEmpty, victim == "pawn", "Pp".contains(piece),
               let observation = note.activity { return observation }
            return sentence("takes the \(victim)\(suffix)\(promotion).")
        }
        if move.promotion != nil, alternative == nil, let ending = note.endingIdea { return ending }
        if let promoted = move.promotion { return sentence("promotes to a \(TacticalOpportunity.role(promoted)).") }
        if alternative != nil, let save = defense { return save }
        if san.hasPrefix("O-O") { return sentence(move.to > move.from ? "castles kingside." : "castles queenside.") }
        if alternative != nil, let threat = threat(refuted: refuted) { return threat }
        if after.inCheck { return note.uncoveredCheck ?? sentence("gives check.") }
        if alternative == nil {
            // An off-square recapture can refund the whole attack in the saved line.
            let refund = facts?.best.shared.dropFirst(3).first
            let capture = facts?.best.shared.dropFirst(2).first
            let refunded = capture?.move.from == move.to && capture?.target != nil &&
                refund?.target != nil && (refund?.change ?? 0) <= 0
            let reply = game.moves.dropFirst(index + 1).first
            if refuted.isEmpty,
               let plan = note.quietPurpose(allowAttack: !refunded, reviewingGame: true, playedReply: reply,
                                            describeStructure: describeStructure, opening: opening),
               !repeated(plan) {
                return plan
            }
            if let activity = note.activity, !repeated(activity) { return activity }
        }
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
            guard !current.candidates.contains(where: { $0.target == target }) else { continue }
            // The move can block this capture or add a legal recapture against it.
            let capture = after.captureFact(danger.move)
            if capture == nil || capture?.recapturers.contains(move.to) == true {
                return sentence("protects the \(TacticalOpportunity.role(before.pieces[target])) on \(squareName(target)).")
            }
        }
        return nil
    }
}
