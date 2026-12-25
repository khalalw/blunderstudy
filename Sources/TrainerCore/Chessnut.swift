import Foundation

/// A sensor reading can include lifted pieces. Turn, rights and history belong to the app.
public struct ChessnutPlacement: Equatable, Sendable {
    public let pieces: [Character]

    public init?(pieces: [Character]) {
        guard pieces.count == 64, pieces.allSatisfy(ChessnutProtocol.symbols.contains) else { return nil }
        self.pieces = pieces
    }

    public func oriented(_ side: BoardPerspective) -> Self {
        side == .white ? self : Self(pieces: pieces.reversed())!
    }

    /// A known position must match on all 64 squares. The result describes
    /// the sensor layout independently of the player and the side to move.
    public func matchingOrientation(for position: Position) -> BoardPerspective? {
        orientation(matching: position.pieces)
    }

    private func orientation(matching expected: some Collection<Character>) -> BoardPerspective? {
        let normal = pieces.elementsEqual(expected)
        let rotated = pieces.reversed().elementsEqual(expected)
        guard normal != rotated else { return nil }
        return normal ? .white : .black
    }

    /// A new diagram often makes sense both ways. Resolve it only if a
    /// reference matches or one rotation is impossible for either turn.
    public func diagramOrientation(matching draft: [Character]) -> BoardPerspective? {
        let current = orientation(matching: draft)
        if let start = matchingOrientation(for: Position()) {
            return current == nil || current == start ? start : nil
        }
        if let current {
            return oriented(current).admitsDiagram ? current : nil
        }
        let normal = admitsDiagram
        let rotated = oriented(.black).admitsDiagram
        guard normal != rotated else { return nil }
        return normal ? .white : .black
    }

    /// A suggestion for editable captures only. Both layouts must be legal
    /// and both armies must independently point to the same home ranks.
    public var likelyDiagramOrientation: BoardPerspective? {
        let rotated = oriented(.black)
        // A conflict between a draft and the standard start requires a choice.
        guard matchingOrientation(for: Position()) == nil,
              admitsDiagram, rotated.admitsDiagram else { return nil }
        if hasHomeFormation { return .white }
        if rotated.hasHomeFormation { return .black }
        return nil
    }

    private var hasHomeFormation: Bool {
        for white in [true, false] {
            var kingHome = false, backRankPiece = false
            var homePawns = 0, advancedPawns = 0, supportingPieces = 0
            for (square, piece) in pieces.enumerated() where piece != " " && piece.isUppercase == white {
                let rank = white ? square / 8 : 7 - square / 8
                switch piece.lowercased() {
                case "k": kingHome = rank < 2
                case "p":
                    if rank < 3 { homePawns += 1 }
                    if rank >= 5 { advancedPawns += 1 }
                default:
                    supportingPieces += 1
                    if rank == 0 { backRankPiece = true }
                }
            }
            // Avoid sparse endings. Require a clear excess of pawns on
            // ranks two and three over ranks six and seven for each side.
            guard kingHome, backRankPiece, supportingPieces >= 2,
                  homePawns >= 3, homePawns >= advancedPawns + 2 else { return false }
        }
        return true
    }

    private var admitsDiagram: Bool {
        guard var diagram = try? PositionDraft(diagram: pieces) else { return false }
        // The editor validates the kings and the rest of the pieces. These
        // trial settings never leave this temporary copy.
        for turn in BoardPerspective.allCases {
            diagram.turn = turn
            if (try? diagram.position()) != nil { return true }
        }
        return false
    }

    public func differences(from position: Position) -> Set<Int> {
        let board = position.pieces
        return Set(pieces.indices.filter { pieces[$0] != board[$0] })
    }

    /// Match the entire reading against legal outcomes, including captures and the promoted piece.
    public func move(from position: Position) -> Move? {
        guard let result = match(from: position), !result.rookFirst else { return nil }
        return result.move
    }

    public func isRookFirstCastle(from position: Position) -> Bool {
        match(from: position)?.rookFirst == true
    }

    private func match(from position: Position) -> (move: Move, rookFirst: Bool)? {
        let changed = differences(from: position)
        guard (2...4).contains(changed.count) else { return nil }
        let legal = position.legalMoves
        let matches = legal.filter {
            changed.contains($0.from) && changed.contains($0.to) &&
                pieces.elementsEqual(position.playing($0).pieces)
        }
        guard matches.count == 1, let move = matches.first else { return nil }

        // Sliding the rook first can look exactly like a legal rook move. Wait for
        // the king to join it, or let the player commit just the rook on screen.
        if position.pieces[move.from].lowercased() == "r" {
            for castle in legal where abs(castle.from - castle.to) == 2 &&
                position.pieces[castle.from].lowercased() == "k" {
                let castled = position.playing(castle).pieces
                if changed.allSatisfy({ castled[$0] == pieces[$0] }) { return (move, true) }
            }
        }
        return (move, false)
    }
}

/// Classic Air/Pro BLE commands. See https://github.com/chessnutech/Chessnut_eBoards
public enum ChessnutProtocol {
    public static let start = Data([0x21, 0x01, 0x00])
    /// Single test/check tone on compatible boards. This does not change the
    /// board's own sound settings. See [BLE evidence](../../docs/architecture.md#chessnut-sound).
    public static let beep = Data([0x0b, 0x04, 0x03, 0xe8, 0x00, 0xc8])
    fileprivate static let symbols = Array(" qkbpnRPrBNQK")

    /// Physical squares use a1 = 0. The board expects rank eight first, with h in bit zero.
    public static func lights(_ squares: Set<Int>) -> Data {
        var command = Data([0x0a, 0x08, 0, 0, 0, 0, 0, 0, 0, 0])
        for square in squares where (0..<64).contains(square) {
            let index = 63 - square
            command[2 + index / 8] |= 1 << (index % 8)
        }
        return command
    }
}

/// Use one decoder per connection, only on the board position characteristic.
public struct ChessnutDecoder: Sendable {
    private var pending: [UInt8] = []
    public private(set) var invalidReport = false

    public init() {}

    public mutating func receive(_ bytes: Data) -> [ChessnutPlacement] {
        invalidReport = false
        // A whole notification supersedes a fragment left behind by a lost packet.
        if let length = frameLength(bytes), bytes.count >= length { pending.removeAll() }
        pending.append(contentsOf: bytes)
        var stream = pending[...]
        var readings: [ChessnutPlacement] = []
        while stream.count >= 2 {
            guard let length = frameLength(stream) else {
                stream = stream.dropFirst()
                continue
            }
            guard stream.count >= length else { break }
            if let placement = decode(stream.dropFirst(2).prefix(32)) {
                readings.append(placement)
            } else {
                invalidReport = true
            }
            stream = stream.dropFirst(length)
        }
        pending = Array(stream)
        return readings
    }

    /// Type and payload length precede 32 piece bytes and zero, two or four status bytes.
    private func frameLength(_ bytes: some Collection<UInt8>) -> Int? {
        guard bytes.first == 0x01, let length = bytes.dropFirst().first,
              length == 0x20 || length == 0x22 || length == 0x24 else { return nil }
        return 2 + Int(length)
    }

    private func decode(_ payload: ArraySlice<UInt8>) -> ChessnutPlacement? {
        let symbols = ChessnutProtocol.symbols
        var pieces = [Character]()
        pieces.reserveCapacity(64)
        // The low nibble is h8, continuing backwards to the high nibble for a1.
        for byte in payload.reversed() {
            let high = Int(byte >> 4), low = Int(byte & 0x0f)
            guard high < symbols.count, low < symbols.count else { return nil }
            pieces.append(symbols[high])
            pieces.append(symbols[low])
        }
        return ChessnutPlacement(pieces: pieces)
    }
}
