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

    var pin: String? {
        guard !after.inCheck,
              let shape = TacticalShape.candidates(on: before, move: move, after: after).first(where: {
                  $0.skill == .pin && "KkQqRr".contains(after.pieces[$0.second]) &&
                      !after.canTakeAttacker($0.attacker, pinnedSquare: $0.first) &&
                      (!"Pp".contains(after.pieces[$0.first]) || $0.first % 8 != $0.second % 8)
              }),
              after.afterPass?.legalMoves.contains(Move(shape.attacker, shape.first)) == true else { return nil }
        return "\(san) pins \(name(shape.first)) to \(name(shape.second))."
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
