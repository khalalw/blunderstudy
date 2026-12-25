import Foundation

/// Only an editor can contain an incomplete board. Rust validates the final position.
public struct PositionDraft: Sendable {
    private static let symbols = " KQRBNPkqrbnp"
    public private(set) var pieces = Array(repeating: Character(" "), count: 64)
    public var turn: BoardPerspective = .white {
        didSet { if turn != oldValue { enPassant = "-" } }
    }
    public var castling = Set<Character>()
    public var enPassant = "-"
    public var halfmove = 0
    public var fullmove = 1

    public init(_ initial: Position? = nil) {
        guard let initial else { return }
        pieces = Array(initial.pieces)
        turn = initial.turn
        let fields = initial.fen.split(separator: " ")
        castling = Set(fields[2].filter { $0 != "-" })
        enPassant = String(fields[3])
        halfmove = initial.reversibleCount
        fullmove = initial.fullmoveNumber
    }

    /// A diagram supplies only the pieces, in a1...h8 order. Start with fresh
    /// move settings and keep even incomplete placements available for correction.
    public init(diagram: [Character]) throws {
        guard diagram.count == 64, diagram.allSatisfy({ Self.symbols.contains($0) }) else {
            throw Position.InvalidFEN.placement
        }
        pieces = diagram
    }

    public mutating func load(_ fen: String) throws {
        self = try Self(Position(fen: fen))
    }

    /// Home squares rule rights out. Only a known history can establish them.
    public var possibleCastling: Set<Character> { Set("KQkq".filter(canCastle)) }

    public func canCastle(_ right: Character) -> Bool {
        switch right {
        case "K": pieces[4] == "K" && pieces[7] == "R"
        case "Q": pieces[4] == "K" && pieces[0] == "R"
        case "k": pieces[60] == "k" && pieces[63] == "r"
        case "q": pieces[60] == "k" && pieces[56] == "r"
        default: false
        }
    }

    public mutating func place(_ piece: Character, at square: Int) {
        guard pieces.indices.contains(square), Self.symbols.contains(piece), pieces[square] != piece else { return }
        if (piece == "K" || piece == "k"), let previous = pieces.firstIndex(of: piece) {
            pieces[previous] = " "
        }
        pieces[square] = piece
        castling = castling.filter(canCastle)
        enPassant = "-"
        halfmove = 0
    }

    public var fen: String {
        let ranks = (0..<8).reversed().map { rank -> String in
            var row = ""
            var empty = 0
            for piece in pieces[(rank * 8)..<(rank * 8 + 8)] {
                if piece == " " { empty += 1; continue }
                if empty > 0 { row += String(empty); empty = 0 }
                row.append(piece)
            }
            return empty == 0 ? row : row + String(empty)
        }
        let rights = "KQkq".filter(castling.contains)
        return [ranks.joined(separator: "/"), turn == .white ? "w" : "b", rights.isEmpty ? "-" : rights,
                enPassant, String(halfmove), String(fullmove)].joined(separator: " ")
    }

    private enum SetupError: String, LocalizedError {
        case king = "Place one king of each color."
        case adjacent = "Kings must be at least one square apart."
        case pawn = "Pawns can’t start on the first or eighth rank."
        case count = "Each side can have up to 16 pieces, including at most 8 pawns."
        case invalid = "Check the piece placement and whose turn it is. The other king can’t be in check."
        var errorDescription: String? { rawValue }
    }

    public func position() throws -> Position {
        guard let white = pieces.firstIndex(of: "K"), white == pieces.lastIndex(of: "K"),
              let black = pieces.firstIndex(of: "k"), black == pieces.lastIndex(of: "k") else {
            throw SetupError.king
        }
        guard abs(white / 8 - black / 8) > 1 || abs(white % 8 - black % 8) > 1 else { throw SetupError.adjacent }
        for square in pieces.indices where square < 8 || square >= 56 {
            if pieces[square] == "P" || pieces[square] == "p" { throw SetupError.pawn }
        }
        for pawn: Character in ["P", "p"] {
            if pieces.filter({ $0 == pawn }).count > 8 ||
                pieces.filter({ $0 != " " && $0.isUppercase == pawn.isUppercase }).count > 16 {
                throw SetupError.count
            }
        }
        guard castling.allSatisfy(canCastle) else { throw Position.InvalidFEN.castling }
        guard halfmove >= 0, fullmove > 0, halfmove <= Int32.max, fullmove <= Int32.max else {
            throw Position.InvalidFEN.counters
        }
        do { return try Position(fen: fen) }
        catch {
            if enPassant != "-" { throw Position.InvalidFEN.enPassant }
            throw SetupError.invalid
        }
    }
}
