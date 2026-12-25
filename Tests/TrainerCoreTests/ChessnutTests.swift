import Foundation
import Testing
import TrainerCore

struct ChessnutTests {
    // Synthetic initial array, packed in board order from h8 through a1.
    private let initial: [UInt8] = [
        0x58, 0x23, 0x31, 0x85, 0x44, 0x44, 0x44, 0x44,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0x77, 0x77, 0x77, 0x77, 0xa6, 0xc9, 0x9b, 0x6a
    ]

    private func reading(_ position: Position) throws -> ChessnutPlacement {
        try #require(ChessnutPlacement(pieces: Array(position.pieces)))
    }

    @Test func commandsUsePhysicalSquares() {
        #expect(ChessnutProtocol.start == Data([0x21, 1, 0]))
        #expect(ChessnutProtocol.lights([]) == Data([10, 8, 0, 0, 0, 0, 0, 0, 0, 0]))
        // h8, e4, a1. Additional out-of-range indices are ignored.
        #expect(ChessnutProtocol.lights([-1, 63, 28, 0, 64]) == Data([10, 8, 1, 0, 0, 0, 8, 0, 0, 128]))
        #expect(ChessnutProtocol.lights(Set(0..<64)) == Data([10, 8] + Array(repeating: 255, count: 8)))
    }

    @Test func allSplitPointsAndReportLengths() throws {
        let expected = try reading(Position())
        for length in [32, 34, 36] {
            let frame = Data([1, UInt8(length)] + initial + Array(repeating: 0xff, count: length - 32))
            for split in 0..<frame.count {
                var decoder = ChessnutDecoder()
                let partial = decoder.receive(frame.prefix(split))
                #expect(partial.isEmpty)
                let complete = decoder.receive(frame.dropFirst(split))
                #expect(complete == [expected])
            }
        }
    }

    @Test func consecutiveUpdatesAndOrientation() throws {
        var decoder = ChessnutDecoder()
        let first = Data([1, 0x24] + initial + [0, 0, 0, 0])
        var lifted = first
        lifted[27] = 0x07 // e2 empty
        var landed = lifted
        landed[19] = 0x70 // pawn on e4
        let board = Position()
        let readings = decoder.receive(first + lifted + landed)
        try #require(readings.count == 3)
        #expect(readings[0].oriented(.white).differences(from: board).isEmpty)
        #expect(readings[0].move(from: board) == nil)
        #expect(readings[1].differences(from: board) == [12])
        #expect(readings[1].move(from: board) == nil)
        #expect(readings[2].differences(from: board) == [12, 28])
        #expect(readings[2].move(from: board)?.uci == "e2e4")
        let rotated = readings[2].oriented(.black)
        #expect(rotated.pieces[35] == "P")
        #expect(rotated.pieces[51] == " ")
        #expect(rotated.move(from: board) == nil)
        #expect(rotated.oriented(.black) == readings[2])
    }

    @Test func invalidReadingsAndDroppedFragments() throws {
        let first = Data([1, 0x22] + initial + [0, 0])
        var malformed = first
        malformed[3] = 0xd0
        var invalidLow = first
        invalidLow[33] = 0x0f
        var decoder = ChessnutDecoder()
        let noise = decoder.receive(Data([0x2a, 2, 90, 0, 1, 0xff]) + malformed + invalidLow)
        #expect(noise.isEmpty)
        #expect(decoder.invalidReport)
        let truncated = decoder.receive(first.prefix(20))
        #expect(truncated.isEmpty)
        #expect(!decoder.invalidReport)
        let valid = decoder.receive(first)
        let expected = try reading(Position())
        #expect(valid == [expected])
        #expect(ChessnutPlacement(pieces: []) == nil)
        #expect(ChessnutPlacement(pieces: Array(repeating: "?", count: 64)) == nil)
        #expect(ChessnutPlacement(pieces: Array(repeating: " ", count: 64)) != nil)
    }

    @Test func capturesEnPassantAndPromotion() throws {
        for (fen, uci, changes) in [
            ("4k3/8/8/3p4/4P3/8/8/4K3 w - - 0 1", "e4d5", 2),
            ("8/8/8/5pPK/8/8/8/4k3 w - f6 0 50", "g5f6", 3),
            ("r6k/1P6/8/8/8/8/8/4K3 w - - 0 1", "b7a8n", 2),
            ("4k3/8/8/8/8/8/7p/K7 b - - 0 1", "h2h1q", 2)
        ] {
            let board = try Position(fen: fen)
            let move = try #require(board.legalMoves.first { $0.uci == uci })
            let after = try reading(board.playing(move))
            #expect(after.move(from: board) == move)
            #expect(after.differences(from: board).count == changes)
            var partial = after.pieces
            if move.promotion != nil {
                partial[move.to] = board.pieces[move.from]
            } else if changes == 3 {
                partial[37] = "p" // captured pawn still on f5
            } else {
                partial[move.to] = " " // both pieces lifted
            }
            let interim = try #require(ChessnutPlacement(pieces: partial))
            #expect(interim.move(from: board) == nil)
        }
    }

    @Test func castleRequiresBothPiecesAndLegalRights() throws {
        for turn in ["w", "b"] {
            let rank = turn == "w" ? "1" : "8"
            let fen = "r3k2r/8/8/8/8/8/8/R3K2R " + turn
            let allowed = try Position(fen: fen + " KQkq - 0 1")
            let noRights = try Position(fen: fen + " - - 0 1")
            for (rook, landing, king) in [("h", "f", "g"), ("a", "d", "c")] {
                let rookUCI = rook + rank + landing + rank
                let castleUCI = "e" + rank + king + rank
                let rookMove = try #require(allowed.legalMoves.first { $0.uci == rookUCI })
                let castle = try #require(allowed.legalMoves.first { $0.uci == castleUCI })
                let partial = try reading(allowed.playing(rookMove))
                #expect(partial.move(from: allowed) == nil)
                #expect(partial.isRookFirstCastle(from: allowed))
                #expect(partial.move(from: noRights) == rookMove)
                #expect(!partial.isRookFirstCastle(from: noRights))
                let complete = try reading(allowed.playing(castle))
                #expect(complete.move(from: allowed) == castle)
                #expect(!complete.isRookFirstCastle(from: allowed))
                #expect(complete.move(from: noRights) == nil)
            }
        }
    }

    @Test func illegalOrUnrelatedEditsNeverBecomeMoves() throws {
        let board = try Position(fen: "k3r3/8/8/8/8/8/4N3/1N2K3 w - - 0 1")
        var pieces = Array(board.pieces)
        pieces[12] = " "
        pieces[29] = "N" // e2 to f4 exposes the king
        let pinned = try #require(ChessnutPlacement(pieces: pieces))
        #expect(pinned.move(from: board) == nil)
        let legal = try #require(board.legalMoves.first)
        var extra = Array(board.playing(legal).pieces)
        extra[56] = " "
        let incomplete = try #require(ChessnutPlacement(pieces: extra))
        #expect(incomplete.move(from: board) == nil)
    }
}
