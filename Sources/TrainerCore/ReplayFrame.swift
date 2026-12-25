/// A point in a recorded game or a checked variation, indexed by half-move.
public struct ReplayFrame: Equatable, Sendable {
    public let position: Position
    public let ply: Int
    public let lastMove: Move?

    public init(position: Position, ply: Int, lastMove: Move?) {
        self.position = position
        self.ply = ply
        self.lastMove = lastMove
    }

    public struct Slide: Sendable {
        public let piece: Character
        public let from: Int
        public let to: Int
    }

    public struct Transition: Sendable {
        public let slides: [Slide]
        public let captured: (piece: Character, square: Int)?
        public let backwards: Bool

        /// The final board is already in place beneath the moving pieces.
        public func covers(_ square: Int) -> Bool {
            slides.contains { $0.to == square } || (backwards && captured?.square == square)
        }
    }

    public func transition(to next: Self) -> Transition? {
        let backwards = next.ply < ply
        let (before, after) = backwards ? (next, self) : (self, next)
        guard after.ply - before.ply == 1, let move = after.lastMove,
              before.position.legalMoves.contains(move),
              before.position.playing(move) == after.position else { return nil }

        let pieces = before.position.pieces
        func slide(_ from: Int, _ to: Int) -> Slide {
            // A promoting pawn changes identity only on the promotion square.
            Slide(piece: pieces[from], from: backwards ? to : from, to: backwards ? from : to)
        }
        var slides = [slide(move.from, move.to)]
        let piece = pieces[move.from].lowercased()
        if piece == "k", abs(move.to - move.from) == 2 {
            let rook = move.from / 8 * 8 + (move.to > move.from ? 7 : 0)
            slides.insert(slide(rook, (move.from + move.to) / 2), at: 0)
        }
        let enPassant = piece == "p" && pieces[move.to] == " " && move.from % 8 != move.to % 8
        let square = enPassant ? move.from / 8 * 8 + move.to % 8 : move.to
        let captured = pieces[square] == " " ? nil : (pieces[square], square)
        return Transition(slides: slides, captured: captured, backwards: backwards)
    }
}
