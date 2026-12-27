import CBlunderstudy
import Foundation

extension Move {
    init(_ m: STMove) {
        self.init(Int(m.from), Int(m.to), m.promotion == 0 ? nil : Character(UnicodeScalar(m.promotion)))
    }

    var wire: STMove {
        STMove(from: UInt8(from), to: UInt8(to), promotion: promotion?.asciiValue ?? 0)
    }
}

/// A value snapshot. No foreign allocations or callbacks survive a call.
struct RustBoard: Sendable {
    let state: STBoard

    init?(_ fen: String) {
        let frame = fen.withCString { st_load($0, fen.utf8.count) }
        guard frame.fullmove != 0 else { return nil }
        state = frame
    }

    init(_ state: STBoard) { self.state = state }

    var fen: String { text(st_fen) }
    var practiceKey: String { text(st_practice_key) }

    private func text(_ write: (STBoard, UnsafeMutablePointer<UInt8>?, Int) -> Int) -> String {
        var buffer = [UInt8](repeating: 0, count: 256)
        let n = buffer.withUnsafeMutableBufferPointer { write(state, $0.baseAddress, $0.count) }
        precondition((1...buffer.count).contains(n), "Invalid chess core position")
        return String(decoding: buffer.prefix(n), as: UTF8.self)
    }

    var moves: [Move] {
        var output = [STMove](repeating: STMove(), count: 256)
        let count = output.withUnsafeMutableBufferPointer { st_moves(state, $0.baseAddress, $0.count) }
        precondition(count >= 0, "Invalid chess core position")
        return output.prefix(Int(count)).map(Move.init)
    }

    func attacked(_ square: Int, by side: BoardPerspective) -> Bool {
        st_attacked(state, UInt8(square), side == .black ? 1 : 0) == 1
    }

    var firstMate: STStep? {
        let step = st_first_mate(state)
        return step.board.fullmove == 0 ? nil : step
    }

    func mateInTwo(only: Move? = nil) -> [Move]? {
        let line = st_mate_in_two(state, only?.wire ?? STMove()) { Task.isCancelled ? 1 : 0 }
        guard line.attack.from != line.attack.to else { return nil }
        return [Move(line.attack), Move(line.defense), Move(line.finish)]
    }

    func playing(_ move: Move) -> STStep? {
        let step = st_play(state, move.wire)
        return step.board.fullmove == 0 ? nil : step
    }

    func motifs(_ line: [Move], lastCapture: Int?) -> UInt32 {
        line.map(\.wire).withUnsafeBufferPointer {
            st_motifs(state, $0.baseAddress, $0.count, UInt8(lastCapture ?? 64))
        }
    }

    func newTargets(after previous: RustBoard) -> [Int] {
        Self.squares(in: st_targets(state, previous.state))
    }

    static func squares(in bits: UInt64) -> [Int] {
        var mask = bits
        var squares = [Int]()
        while mask != 0 {
            squares.append(mask.trailingZeroBitCount)
            mask &= mask - 1
        }
        return squares
    }

    struct InvalidPly: Error {
        let number: Int
    }

    func replay(_ tokens: [String], uci: Bool) throws -> [STStep] {
        if tokens.isEmpty { return [] }
        guard tokens.count <= 4096 else { throw InvalidPly(number: 1) }
        let line = tokens.joined(separator: " ")
        var output = [STStep](repeating: STStep(), count: tokens.count)
        let n = output.withUnsafeMutableBufferPointer { buffer in
            line.withCString { st_replay(state, $0, line.utf8.count, uci ? 1 : 0, buffer.baseAddress, buffer.count) }
        }
        guard Int(n) == tokens.count else { throw InvalidPly(number: max(1, -Int(n))) }
        return output
    }
}

extension STStep {
    var notation: String {
        withUnsafeBytes(of: san) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

extension STHit {
    var positionKey: Data {
        precondition((10...26).contains(length), "Invalid chess core key")
        return withUnsafeBytes(of: key) { Data($0.prefix(Int(length))) }
    }
}
