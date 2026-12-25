/// One immutable lookup for the playable position, shared by pointer and keyboard input.
/// Squares are canonical (a1 = 0), independent of the displayed perspective.
public struct BoardInput: Sendable {
    public enum Target: Sendable { case quiet, capture }
    public enum Result: Sendable, Equatable {
        case select(Int?)
        case play(Move)
        case promote([Move])
    }

    private let pieces: BoardPieces
    private let turn: BoardPerspective
    private let moves: [Int: [Move]]

    public init(_ position: Position) {
        pieces = position.pieces
        turn = position.turn
        moves = Dictionary(grouping: position.legalMoves, by: \.from)
    }

    public func owns(_ square: Int) -> Bool {
        pieces.indices.contains(square) && pieces[square] != " " && pieces[square].isUppercase == (turn == .white)
    }

    /// A press on a destination should not hide the previously selected piece's hints.
    public func source(pressed: Int?, selected: Int?) -> Int? {
        if let pressed, owns(pressed) { return pressed }
        return selected
    }

    public func targets(from source: Int?) -> [Int: Target] {
        guard let source, let options = moves[source] else { return [:] }
        var result: [Int: Target] = [:]
        for move in options {
            let pawnCapture = pieces[source].lowercased() == "p" && source % 8 != move.to % 8
            result[move.to] = pieces[move.to] != " " || pawnCapture ? .capture : .quiet
        }
        return result
    }

    public func release(from start: Int, to end: Int?, selected: Int?, dragged: Bool,
                        onIllegal: () -> Void = {}) -> Result {
        guard let end, pieces.indices.contains(end) else { return .select(nil) }
        let source: Int
        if dragged && start != end {
            guard owns(start) else { return .select(selected) }
            source = start
        } else {
            if owns(start) { return .select(start == selected ? nil : start) }
            guard let selected else { return .select(nil) }
            source = selected
        }
        let destination = dragged ? end : start
        let choices = moves[source]?.filter { $0.to == destination } ?? []
        guard let move = choices.first else {
            onIllegal()
            return .select(dragged ? source : nil)
        }
        return choices.count > 1 ? .promote(choices) : .play(move)
    }
}

/// Anchor the queen on the destination and extend the other legal choices
/// toward the center, even when the moving side is displayed at the top.
public struct PromotionStrip: Sendable {
    public let moves: [Move]
    public let anchor: Int
    public let start: Int

    public init?(_ choices: [Move], side: BoardPerspective) {
        guard let first = choices.first, choices.count == 4,
              choices.allSatisfy({ $0.to == first.to && $0.from == first.from }),
              first.to / 8 == 0 || first.to / 8 == 7 else { return nil }
        let ordered = "qrbn".compactMap { piece in choices.first { $0.promotion == piece } }
        guard ordered.count == 4 else { return nil }
        anchor = side.cell(for: first.to)
        start = anchor < 8 ? anchor : anchor - 24
        moves = anchor < 8 ? ordered : Array(ordered.reversed())
    }

    public func cell(for move: Move) -> Int? {
        moves.firstIndex(of: move).map { start + $0 * 8 }
    }

    public func move(at cell: Int) -> Move? {
        guard cell >= start, cell % 8 == start % 8, moves.indices.contains((cell - start) / 8) else { return nil }
        return moves[(cell - start) / 8]
    }
}
