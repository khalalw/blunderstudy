/// A legal transition. Geometry describes the board, never a material payoff.
struct MoveComment {
    let before: Position
    let move: Move
    let after: Position
    /// Solutions and top-rated moves should explain what worked.
    var positiveOnly = false

    var san: String { before.san(move) }
    var piece: Character { before.pieces[move.from] }
    var role: String { TacticalOpportunity.role(piece) }
    var destination: String { squareName(move.to) }

    func name(_ square: Int) -> String {
        "the \(TacticalOpportunity.role(after.pieces[square])) on \(squareName(square))"
    }

    var pin: String? { pin(includingMateDefense: false) }

    func pin(includingMateDefense: Bool) -> String? {
        guard !after.inCheck else { return nil }
        for shape in TacticalShape.candidates(on: before, move: move, after: after)
            where shape.skill == .pin && "KkQqRr".contains(after.pieces[shape.second]) {
            if "Pp".contains(after.pieces[shape.first]),
               before.captures(move) || shape.first % 8 == shape.second % 8 { continue }
            guard !after.canTakeAttacker(shape.attacker, pinnedSquare: shape.first),
                  after.afterPass?.legalMoves.contains(Move(shape.attacker, shape.first)) == true else { continue }
            let action = "pins \(name(shape.first)) to \(name(shape.second))."
            if shape.attacker != move.to { return "After \(san), \(name(shape.attacker)) \(action)" }
            if includingMateDefense, let stop = preventsMate { return "\(stop.dropLast()) and \(action)" }
            return "\(san) \(action)"
        }
        return nil
    }

    var activity: String? {
        if "Pp".contains(piece), let choice = CenterChoice(before),
           let change = choice.pawnChange(move, on: before, after: after) {
            let file = squareName(move.from).prefix(1)
            switch change {
            case .open: return "\(san) opens the \(file)-file."
            case .halfOpen: return "\(san) leaves the \(file)-file half-open for \(before.turn == .white ? "White" : "Black")."
            case .blocked(let next): return "The pawns on \(destination) and \(squareName(next)) block each other."
            }
        }
        switch before.activity(move) {
        case "Occupy the center":
            return "\(san) occupies the center."
        case "Activate the king":
            return "\(san) brings the king closer to the center."
        case "Centralize" where (2...5).contains(move.to % 8) && (2...5).contains(move.to / 8):
            return "\(san) brings the \(role) closer to the center."
        default: return nil
        }
    }
}
