import Testing
import TrainerCore

struct ChessTests {
    private func perft(_ position: Position, depth: Int) -> Int {
        let moves = position.legalMoves
        guard depth > 1 else { return moves.count }
        return moves.reduce(0) { $0 + perft(position.playing($1), depth: depth - 1) }
    }

    // Reference counts from https://www.chessprogramming.org/Perft_Results
    @Test func initialPerft() {
        let position = Position()
        for (index, expected) in [20, 400, 8_902, 197_281].enumerated() {
            #expect(perft(position, depth: index + 1) == expected)
        }
    }

    @Test func kiwipetePerft() throws {
        let position = try Position(fen: "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1")
        for (index, expected) in [48, 2_039, 97_862].enumerated() {
            #expect(perft(position, depth: index + 1) == expected)
        }
    }

    @Test func enPassantPerft() throws {
        let position = try Position(fen: "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1")
        #expect(perft(position, depth: 4) == 43_238)
    }

    @Test func replayAndRoundTrip() throws {
        var position = Position()
        for text in "e4 e5 Nf3 Nc6 Bb5 a6 Ba4 Nf6 O-O Be7 Re1 b5".split(separator: " ") {
            let move = try #require(position.parse(String(text)))
            #expect(position.san(move) == String(text))
            #expect(position.parse(move.uci) == move)
            position = position.playing(move)
            #expect(try Position(fen: position.fen) == position)
        }
        #expect(position.fen == "r1bqk2r/2ppbppp/p1n2n2/1p2p3/B3P3/5N2/PPPP1PPP/RNBQR1K1 w kq b6 0 7")
    }

    @Test func enPassantRequiresKingSafety() throws {
        let pinned = try Position(fen: "8/8/8/r4pPK/8/8/8/4k3 w - f6 0 50")
        #expect(pinned.parse("gxf6") == nil)
        let free = try Position(fen: "8/8/8/5pPK/8/8/8/4k3 w - f6 0 50")
        let capture = try #require(free.parse("gxf6"))
        #expect(free.playing(capture).fen == "8/8/5P2/7K/8/8/8/4k3 b - - 0 50")
    }

    @Test func castlingThroughCheckAndRightsLoss() throws {
        let exposed = try Position(fen: "4kr2/8/8/8/8/8/8/R3K2R w KQ - 0 1")
        #expect(exposed.parse("O-O") == nil)
        let castle = try #require(exposed.parse("0-0-0"))
        #expect(exposed.playing(castle).fen == "4kr2/8/8/8/8/8/8/2KR3R b - - 1 1")

        let position = try Position(fen: "r3k2r/8/8/8/8/8/8/R3K2R b KQkq - 0 1")
        let capture = try #require(position.parse("Rxa1+"))
        #expect(position.playing(capture).fen == "4k2r/8/8/8/8/8/8/r3K2R w Kk - 0 2")
    }

    @Test func underpromotionAndStalemate() throws {
        let position = try Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1")
        #expect(position.parse("c7c8") == nil)
        #expect(position.legalMoves.filter { $0.promotion != nil }.count == 4)
        let queen = try #require(position.parse("c8=Q"))
        let stalemate = position.playing(queen)
        #expect(!stalemate.inCheck && stalemate.legalMoves.isEmpty)
        let rook = try #require(position.parse("c7c8r"))
        #expect(position.san(rook) == "c8=R")
        #expect(position.playing(rook).legalMoves.map(\.uci) == ["a7a6"])
    }

    @Test func checkmateAndIllegalNotation() throws {
        var position = Position()
        for move in ["f3", "e5", "g4"] {
            let parsed = try #require(position.parse(move))
            position = position.playing(parsed)
        }
        #expect(position.parse("Bb4#") == nil)
        #expect(position.parse("a6+") == nil)
        #expect(position.parse("e8e6") == nil)
        let mate = try #require(position.parse("Qh4#!"))
        #expect(position.san(mate) == "Qh4#")
        let end = position.playing(mate)
        #expect(end.inCheck && end.legalMoves.isEmpty)
    }

    @Test func disambiguatesLegalPiecesOnly() throws {
        let pinned = try Position(fen: "k3r3/8/8/8/8/8/4N3/1N2K3 w - - 0 1")
        #expect(pinned.parse("Nc3")?.uci == "b1c3")
        let crowded = try Position(fen: "k7/8/8/1N6/8/8/8/1N1NK3 w - - 0 1")
        #expect(crowded.parse("Nc3") == nil)
        #expect(crowded.parse("Nb1c3")?.uci == "b1c3")
        #expect(crowded.parse("N5c3")?.uci == "b5c3")
        #expect(crowded.parse("Ndc3")?.uci == "d1c3")
    }

    @Test func pinnedAttacksRemainGeometric() throws {
        let pinned = try Position(fen: "k3r3/8/8/8/8/2b5/4N3/4K3 w - - 0 1")
        #expect(pinned.attacked(18, by: .white))
        #expect(pinned.parse("Nxc3") == nil)
    }

    @Test func pawnAttacksBothColors() {
        let position = Position()
        #expect(position.attacked(16, by: .white))
        #expect(position.attacked(47, by: .black))
        #expect(!position.attacked(47, by: .white))
        #expect(!position.attacked(16, by: .black))
    }

    @Test func rejectsMalformedPositions() {
        for fen in [
            "8/8/8/8/8/8/8/8 w - - 0 1", "k7/8/8/8/8/8/8/4K3 w K - 0 1",
            "k7/8/8/8/8/8/8/4K3 w - f6 0 1", "k7/8/8/8/8/8/8/P3K3 w - - 0 1",
            "k7/8/8/8/8/8/8/4K3 x - - 0 1", "k7/8/8/8/8/8/8/4K3 w - - 0 0",
            "k7/8/8/8/8/8/8/4K3 w - - 0 -1", "k7/8/8/8/8/8/8/4K3 w - - 0 99999999999999999999",
            "k7/8/8/8/8/8/8/4K3 w - - 0", "k7/8/8/8/8/8/8/4K22 w - - 0 1",
            "8/8/8/8/8/8/3k4/4K3 w - - 0 1", "k7/8/8/8/8/8/8/Q3K3 w - - 0 1"
        ] {
            #expect(throws: Position.InvalidFEN.self) { try Position(fen: fen) }
        }
    }
}
