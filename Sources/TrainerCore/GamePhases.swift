/// Boundaries index the replayed boards, starting with the actual initial position.
/// Adapted from Lichess scalachess 18.1.1 (MIT, see THIRD_PARTY_NOTICES.md).
/// https://github.com/lichess-org/scalachess/blob/18.1.1/core/src/main/scala/Divider.scala
public struct GamePhases: Sendable, Equatable {
    public let middlegameStart: Int?
    public let endgameStart: Int?
    /// The first board outside the opening. Nil if the game ended during the opening.
    package var openingEnd: Int? { middlegameStart ?? endgameStart }

    // Raw values identify the rule saved with practice turns and collection proofs.
    enum Rule: Int {
        case sixPieces = 3
        case keepQueensAndRooks = 4
        static let current = Self.keepQueensAndRooks
    }

    init(_ positions: [Position], rule: Rule = .current) {
        var middle: Int?
        var end: Int?
        for (ply, board) in positions.enumerated() {
            let phase = Self.phase(board, reachedMiddle: middle != nil, rule: rule)
            if phase == .end {
                end = ply
                break
            }
            if phase == .middle, middle == nil { middle = ply }
        }
        middlegameStart = middle
        endgameStart = end
    }

    /// Move i is chosen on board i. Its result appears on board i + 1.
    public func at(_ ply: Int) -> Skill {
        if let endgameStart, ply >= endgameStart { return .end }
        if let middlegameStart, ply >= middlegameStart { return .middle }
        return .opening
    }

    private static func phase(_ board: Position, reachedMiddle: Bool, rule: Rule) -> Skill {
        withUnsafeBytes(of: board.native.state.pieces) { pieces in
            var white: UInt64 = 0, black: UInt64 = 0
            var majorsAndMinors = 0
            for square in pieces.indices {
                let piece = pieces[square]
                switch piece {
                case UInt8(ascii: " "): continue
                case UInt8(ascii: "P"), UInt8(ascii: "p"), UInt8(ascii: "K"), UInt8(ascii: "k"): break
                default:
                    majorsAndMinors += 1
                    if reachedMiddle && majorsAndMinors > 6 { return .middle }
                }
                if piece >= UInt8(ascii: "a") { black |= 1 << square }
                else { white |= 1 << square }
            }
            // At exactly six, keep the middlegame while both sides have a queen
            // and two rooks. Promotions can make the rook counts asymmetric.
            if majorsAndMinors == 6, rule == .keepQueensAndRooks,
               pieces.contains(UInt8(ascii: "Q")), pieces.contains(UInt8(ascii: "q")),
               pieces.count(where: { $0 == UInt8(ascii: "R") }) == 2,
               pieces.count(where: { $0 == UInt8(ascii: "r") }) == 2 { return .middle }
            if majorsAndMinors <= 6 { return .end }
            if majorsAndMinors <= 10 || (white & 0xff).nonzeroBitCount < 4 || (black >> 56).nonzeroBitCount < 4 {
                return .middle
            }

            // Slide a 2×2 window over all 49 regions, including kings and pawns.
            var mixedness = 0
            for rank in 1...7 {
                for file in 0..<7 {
                    let region = UInt64(0x0303) << (8 * (rank - 1) + file)
                    mixedness += score(rank: rank, white: (white & region).nonzeroBitCount,
                                       black: (black & region).nonzeroBitCount)
                    if mixedness > 150 { return .middle }
                }
            }
            return .opening
        }
    }

    private static func score(rank: Int, white: Int, black: Int) -> Int {
        switch (white, black) {
        case (0, 1): 1 + rank
        case (0, 2): rank < 6 ? 8 - rank : 0
        case (0, 3), (0, 4): rank < 7 ? 10 - rank : 0
        case (1, 0): 9 - rank
        case (1, 1): 5 + abs(4 - rank)
        case (1, 2): 11 - rank
        case (1, 3): 12 - rank
        case (2, 0): rank > 2 ? rank : 0
        case (2, 1): 3 + rank
        case (2, 2): 7
        case (3, 0), (4, 0): rank > 1 ? 2 + rank : 0
        case (3, 1): 4 + rank
        default: 0
        }
    }
}
