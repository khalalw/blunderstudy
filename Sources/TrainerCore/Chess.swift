import Foundation
import CBlunderstudy

func squareName(_ square: Int) -> String {
    "\(UnicodeScalar(97 + square % 8)!)\(1 + square / 8)"
}

/// Only positions create moves. In particular a promotion is never inferred from a destination.
public struct Move: Hashable, Sendable {
    public let from: Int
    public let to: Int
    public let promotion: Character?

    init(_ from: Int, _ to: Int, _ promotion: Character? = nil) {
        self.from = from
        self.to = to
        self.promotion = promotion
    }

    public var uci: String {
        squareName(from) + squareName(to) + (promotion.map(String.init) ?? "")
    }
}

/// Read the ASCII squares directly from the value returned by the chess core.
public struct BoardPieces: RandomAccessCollection, Equatable, Sendable {
    fileprivate let board: STBoard
    public var startIndex: Int { 0 }
    public var endIndex: Int { 64 }

    public subscript(square: Int) -> Character {
        precondition(indices.contains(square))
        return Swift.withUnsafeBytes(of: board.pieces) { Character(UnicodeScalar($0[square])) }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        Swift.withUnsafeBytes(of: lhs.board.pieces) { a in
            Swift.withUnsafeBytes(of: rhs.board.pieces) { a.elementsEqual($0) }
        }
    }
}

/// A bounded search of the legal exchanges on a single occupied square.
enum ExchangeResult: UInt8, Sendable {
    case incomplete = 0, proved = 1, disproved = 2
}

/// Standard chess, indexed a1...h8. A position has no game history or implied draw claim.
public struct Position: Equatable, Sendable {
    let native: RustBoard
    public var pieces: BoardPieces { BoardPieces(board: native.state) }
    public let turn: BoardPerspective
    public var fullmoveNumber: Int { Int(native.state.fullmove) }
    var reversibleCount: Int { Int(native.state.halfmove) }
    public var inCheck: Bool { native.state.check != 0 }
    package var hasMateInOne: Bool { native.firstMate != nil }
    public var legalMoves: [Move] { native.moves }
    public var fen: String { native.fen }
    var referenceKey: Data { st_key(native.state).positionKey }

    private static let start = RustBoard("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1")!
    public init() { self.init(Self.start.state) }

    init(_ frame: STBoard) {
        native = RustBoard(frame)
        turn = frame.black == 0 ? .white : .black
    }

    public static func == (lhs: Position, rhs: Position) -> Bool {
        let a = lhs.native.state, b = rhs.native.state
        return lhs.turn == rhs.turn && a.ep == b.ep && a.rights == b.rights &&
            a.halfmove == b.halfmove && a.fullmove == b.fullmove && lhs.pieces == rhs.pieces
    }

    public enum InvalidFEN: LocalizedError {
        case placement, side, castling, enPassant, counters, illegalCheck

        public var errorDescription: String? {
            switch self {
            case .placement: "Invalid or unsupported standard chess position."
            case .side: "Invalid side to move."
            case .castling: "Invalid castling rights."
            case .enPassant: "Invalid en passant target."
            case .counters: "Invalid FEN move counters."
            case .illegalCheck: "The side that just moved is in check."
            }
        }
    }

    public init(fen: String) throws {
        // Normalize whitespace and legacy zero-padded counters. The core
        // checks the full standard FEN, including rights and king safety.
        guard fen.utf8.count <= 256, fen.utf8.allSatisfy({ $0 < 128 }) else { throw InvalidFEN.placement }
        let parts = fen.split(whereSeparator: \.isWhitespace)
        guard parts.count == 6 else { throw InvalidFEN.placement }
        guard parts[1] == "w" || parts[1] == "b" else { throw InvalidFEN.side }
        guard parts[4].allSatisfy(\.isNumber), parts[5].allSatisfy(\.isNumber),
              let half = Int32(parts[4]), let full = Int32(parts[5]), full > 0 else { throw InvalidFEN.counters }
        let normalized = parts.prefix(4).joined(separator: " ") + " \(half) \(full)"
        guard let board = RustBoard(normalized) else { throw InvalidFEN.placement }
        self.init(board.state)
    }

    public func attacked(_ target: Int, by side: BoardPerspective) -> Bool {
        pieces.indices.contains(target) && native.attacked(target, by: side)
    }

    /// A hypothetical pass expires en passant. It is never a game move.
    var afterPass: Position? {
        let next = st_pass(native.state)
        return next.fullmove == 0 ? nil : Position(next)
    }

    func legalThreats(to square: Int) -> [Move] {
        afterPass?.legalMoves.filter { $0.to == square } ?? []
    }

    func immediateThreats(to square: Int) -> [Move] {
        guard let board = afterPass else { return [] }
        return board.legalMoves.filter { capture in
            capture.to == square && !board.playing(capture).legalMoves.contains { $0.to == square }
        }
    }

    func exchangeThreats(to square: Int, minimum: UInt8 = 3) -> [Move] {
        guard let board = afterPass else { return [] }
        return board.legalMoves.filter { $0.to == square && board.winsExchange($0, minimum: minimum) }
    }

    var deadMaterial: Bool { st_dead_material(native.state) == 1 }

    func balance(for side: BoardPerspective) -> Int {
        let white = withUnsafeBytes(of: native.state.pieces) { pieces in
            var total = 0
            for piece in pieces {
                switch piece {
                case UInt8(ascii: "P"): total += 1
                case UInt8(ascii: "N"), UInt8(ascii: "B"): total += 3
                case UInt8(ascii: "R"): total += 5
                case UInt8(ascii: "Q"): total += 9
                case UInt8(ascii: "p"): total -= 1
                case UInt8(ascii: "n"), UInt8(ascii: "b"): total -= 3
                case UInt8(ascii: "r"): total -= 5
                case UInt8(ascii: "q"): total -= 9
                default: break
                }
            }
            return total
        }
        return side == .white ? white : -white
    }

    func showsSacrifice(_ moves: [String]) -> Bool {
        guard moves.count >= 3, let line = try? native.replay(moves, uci: true) else { return false }
        return line.map(\.move).withUnsafeBufferPointer {
            st_sacrifice(native.state, $0.baseAddress, $0.count) == 1
        }
    }

    func exchangeResult(_ capture: Move, minimum: UInt8 = 3) -> ExchangeResult {
        guard !Task.isCancelled else { return .incomplete }
        let result = st_exchange_at_least(native.state, capture.wire, minimum)
        return ExchangeResult(rawValue: result) ?? .incomplete
    }

    /// Preserve the original positive-only screen for existing grades and saved evidence.
    func winsExchange(_ capture: Move, minimum: UInt8 = 3) -> Bool {
        exchangeResult(capture, minimum: minimum) == .proved
    }

    /// The caller supplies a legal move from this position.
    public func playing(_ move: Move) -> Position {
        guard let step = native.playing(move) else { preconditionFailure("Expected a legal move") }
        return Position(step.board)
    }

    public func san(_ move: Move) -> String {
        native.playing(move)?.notation ?? move.uci
    }

    public func parse(_ text: String) -> Move? {
        guard text.utf8.count <= 128 else { return nil }
        var token = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "0", with: "O")
        while token.last == "!" || token.last == "?" { token.removeLast() }
        guard let step = try? native.replay([token], uci: false).first else { return nil }
        return Move(step.move)
    }
}
