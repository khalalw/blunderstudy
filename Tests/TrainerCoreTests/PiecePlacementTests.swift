import Foundation
import Testing
@testable import TrainerCore

struct PiecePlacementTests {
    private func note(_ fen: String, _ uci: String) throws -> String? {
        let before = try Position(fen: fen)
        let move = try #require(before.parse(uci))
        return MoveComment(before: before, move: move, after: before.playing(move)).placement
    }

    @Test(arguments: [
        ("7k/8/8/8/8/8/8/R5K1 w - - 0 1", "a1e1", "Re1 puts the rook on the open e-file."),
        ("r5k1/8/8/8/8/8/4P3/7K b - - 0 1", "a8e8", "Re8 puts the rook on the half-open e-file."),
        ("6k1/8/8/8/8/8/6K1/R2B3R w - - 0 1", "d1e2", "Be2 connects the rooks on a1 and h1."),
        ("r3k2r/8/8/8/8/8/8/2K5 b k - 0 1", "e8g8", "O-O connects the rooks on a8 and f8."),
        ("7k/8/8/8/8/4R3/8/R5K1 w - - 0 1", "a1e1", "Rae1 doubles the rooks on the open e-file."),
        ("q5k1/8/4r3/8/8/8/4P3/6K1 b - - 0 1", "a8e8", "Qe8 lines up the rook and queen on the half-open e-file."),
        ("7k/5R2/8/8/8/8/8/R5K1 w - - 0 1", "a1a7", "Raa7 brings the rook to the seventh rank and connects the rooks on a7 and f7."),
        ("r5k1/8/8/8/8/8/8/7K b - - 0 1", "a8a2", "Ra2 brings the rook to the second rank."),
        ("7k/R7/8/8/8/8/8/6K1 w - - 0 1", "a7d7", "Rd7 keeps the rook on the seventh rank and shifts it to the open d-file."),
        ("7k/8/8/8/2P5/2N5/8/6K1 w - - 0 1", "c3d5", "Nd5 puts the knight on an outpost supported by the pawn on c4."),
        ("6k1/8/2n5/2p5/8/8/8/7K b - - 0 1", "c6d4", "Nd4 puts the knight on an outpost supported by the pawn on c5.")
    ])
    func newPlacement(_ fen: String, _ move: String, _ expected: String) throws {
        #expect(try note(fen, move) == expected)
    }

    @Test(arguments: [
        ("6k1/5ppp/3p4/8/8/8/3R1PPP/4R1K1 w - - 0 1", "e1d1",
         "Red1 doubles the rooks against the pawn on d6."),
        ("4r1k1/5ppp/r7/8/8/4P3/5PPP/6K1 b - - 0 1", "a6e6",
         "Rae6 doubles the rooks against the pawn on e3."),
        // The bishop blocks the front rook's path to d6.
        ("6k1/8/3p4/8/3B4/8/3R4/4R1K1 w - - 0 1", "e1d1",
         "Red1 doubles the rooks on the half-open d-file."),
        // The rook on a2 pins the front rook to the king on e2.
        ("6k1/8/3p4/8/8/8/r2RK3/4R3 w - - 0 1", "e1d1",
         "Rd1 doubles the rooks on the half-open d-file."),
        // White's own pawn behind the rooks keeps the file closed.
        ("6k1/8/3p4/8/3R4/4R3/3P4/6K1 w - - 0 1", "e3d3",
         "Red3 doubles the rooks on the d-file.")
    ])
    func completedDoubling(_ fen: String, _ move: String, _ expected: String) throws {
        #expect(try note(fen, move) == expected)
    }

    @Test(arguments: [
        ("6k1/5ppp/3p4/8/8/8/5PPP/3RR1K1 w - - 0 1", "d1d2",
         "Rd2 clears d1 for the rook on e1, preparing to double against the pawn on d6."),
        ("r3r1k1/5ppp/8/8/8/4P3/5PPP/6K1 b - - 0 1", "e8e6",
         "Re6 clears e8 for the rook on a8, preparing to double against the pawn on e3."),
        ("r3r1k1/5ppp/8/8/8/8/5PPP/6K1 b - - 0 1", "e8e6",
         "Re6 clears e8 for the rook on a8, preparing to double on the open e-file.")
    ])
    func preparingToDouble(_ fen: String, _ move: String, _ expected: String) throws {
        let board = try Position(fen: fen)
        #expect(PracticeLesson.line(from: board, moves: [move]) == expected)
    }

    @Test func reviewNamesTheNearestPawnEvenWhenDefended() throws {
        let pgn = """
        [SetUp "1"]
        [FEN "6k1/3p1ppp/3p2r1/8/8/8/5PPP/3RR1K1 w - - 0 1"]

        1.Rd2 1/2-1/2
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        #expect(game.reviewExplanation(at: 0, analysis: nil) ==
                "Rd2 clears d1 for the rook on e1, preparing to double against the pawn on d6.")
    }

    @Test(arguments: [
        "6k1/8/3p4/8/3B4/8/8/3RR1K1 w - - 0 1", // Bishop blocks the file
        "k7/8/2Np4/8/8/8/8/1Q1RR1K1 w - - 0 1" // Only ...d5 is legal
    ])
    func doublingWithoutAnAccessibleTarget(_ fen: String) throws {
        #expect(try note(fen, "d1d2") ==
                "Rd2 clears d1 for the rook on e1, preparing to double on the half-open d-file.")
    }

    @Test func aPinOrAPawnBehindTheRooksRulesOutNamingThePawn() throws {
        #expect(try note("6k1/8/3p4/8/8/8/r3K3/2RR4 w - - 0 1", "d1d2") ==
                "Rd2 clears d1 for the rook on c1, preparing to double on the half-open d-file.")
        #expect(try note("6k1/8/8/8/8/3RR3/3p4/6K1 w - - 0 1", "d3d4") ==
                "Rd4 clears d3 for the rook on e3, preparing to double on the half-open d-file.")
    }

    @Test(arguments: [
        ("6k1/8/8/8/8/8/8/R1BR2K1 w - - 0 1", "d1d2"), // Blocked partner
        ("4r1k1/8/8/8/8/8/3RR3/4K3 w - - 0 1", "d2d3"), // Pinned partner
        ("4r1k1/8/8/8/8/8/8/3RR1K1 w - - 0 1", "d1d2"), // Hanging partner
        ("6k1/8/8/8/8/4n3/8/3RR1K1 w - - 0 1", "d1d2"), // ...Nxd1 would win the exchange
        ("k7/8/2N5/8/8/6p1/8/1Q1RRK2 w - - 0 1", "d1d2"), // Only ...g2+ is legal
        ("k7/8/2N5/8/8/4p3/8/1Q1RR1K1 w - - 0 1", "d1d3"), // Forced ...e2 makes Red1 lose to ...exd1=Q+
        ("6k1/8/8/8/3P4/8/8/3RR1K1 w - - 0 1", "d1d2"), // Own pawn on file
        ("6k1/8/8/8/8/8/3RR3/6K1 w - - 0 1", "d2d1"), // Retreat
        ("7k/8/8/8/8/8/4P3/R5K1 w - - 0 1", "a1e1"),
        ("r5k1/3p4/8/8/8/8/8/7K b - - 0 1", "a8d8"),
        ("6k1/8/8/8/8/8/6K1/R1BB3R w - - 0 1", "d1e2"),
        ("6k1/8/8/8/8/8/1P4K1/R6R w - - 0 1", "a1b1"),
        ("7k/8/8/8/8/5n2/8/R6K w - - 0 1", "a1e1"),
        ("r5k1/8/8/8/8/8/8/1K6 b - - 0 1", "a8a2"),
        ("7k/8/8/8/8/2N5/8/6K1 w - - 0 1", "c3d5"),
        ("7k/4p3/8/8/2P5/2N5/8/6K1 w - - 0 1", "c3d5"),
        ("2r4k/8/8/8/2P5/2N5/8/2K5 w - - 0 1", "c3d5"),
        ("6k1/8/2n5/2p5/8/8/4P3/7K b - - 0 1", "c6d4")
    ])
    func noNewPlacement(_ fen: String, _ move: String) throws {
        #expect(try note(fen, move) == nil)
    }
}
