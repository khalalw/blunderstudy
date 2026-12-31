/// A material description, independent of when a game reaches the endgame.
/// Kings and pawns are allowed in every type.
public enum EndgameType: String, CaseIterable, Sendable {
    case pawn = "Pawn", rook = "Rook", minor = "Minor-piece"
    case queen = "Queen", heavy = "Heavy-piece", mixed = "Mixed-material"
}

extension Position {
    public var endgameType: EndgameType {
        var queen = false, rook = false, minor = false
        for piece in pieces {
            switch piece {
            case "Q", "q": queen = true
            case "R", "r": rook = true
            case "B", "b", "N", "n": minor = true
            default: continue
            }
        }
        if minor { return queen || rook ? .mixed : .minor }
        if queen { return rook ? .heavy : .queen }
        return rook ? .rook : .pawn
    }
}

extension SkillReport {
    /// Partition the full group after disputes and player corrections have been
    /// applied. A recommendation may include only the first visit to each board.
    public var endgamesByType: [EndgameType: SkillSummary] {
        let rows = groups.first { $0.id == .end }?.examples ?? []
        return Dictionary(grouping: rows) { $0.moment.position.endgameType }
            .mapValues { SkillSummary(.end, $0) }
    }
}
