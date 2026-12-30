import Foundation
import Testing
@testable import TrainerCore

struct KingLineCommentTests {
    private func line(_ fen: String, _ uci: String) throws -> String? {
        let position = try Position(fen: fen)
        let move = try #require(position.parse(uci))
        return MoveComment(before: position, move: move, after: position.playing(move)).kingLine
    }

    @Test func aClearedFileCanHelpEitherSide() throws {
        #expect(try line("6k1/5p2/8/8/5N2/8/8/K4R2 w - - 0 1", "f4d3") ==
                "Nd3 lets White’s rook on f1 attack the pawn on f7 beside Black’s king.")
        #expect(try line("k4r2/8/8/5n2/8/8/5P2/6K1 b - - 0 1", "f5d6") ==
                "Nd6 lets Black’s rook on f8 attack the pawn on f2 beside White’s king.")
        // Kxf2 answers a lone rook. Against doubled rooks Nd3 guards f2,
        // while Nh5 leaves it open to Rxf2.
        #expect(try line("k4r2/8/8/8/5N2/8/5P2/6K1 w - - 0 1", "f4h5") == nil)
        #expect(try line("k4r2/5r2/8/8/5N2/8/5P2/6K1 w - - 0 1", "f4d3") == nil)
        #expect(try line("k4r2/5r2/8/8/5N2/8/5P2/6K1 w - - 0 1", "f4h5") ==
                "Nh5 lets Black’s rook on f7 attack the pawn on f2 beside White’s king.")
        #expect(try line("6k1/5p2/8/5n2/8/8/8/K4R2 b - - 0 1", "f5h4") == nil)
        #expect(try line("6k1/5p2/8/5n2/8/8/5R2/K4R2 b - - 0 1", "f5d6") == nil)
        #expect(try line("6k1/5p2/8/5n2/8/8/5R2/K4R2 b - - 0 1", "f5h4") ==
                "Nh4 lets White’s rook on f2 attack the pawn on f7 beside Black’s king.")
    }

    @Test func aSecondPieceCanJoinAnAttackBesideTheKing() throws {
        let pgn = """
        [SetUp "1"]
        [FEN "6k1/5p2/8/8/2B2N2/8/8/K4R2 w - - 0 1"]

        1.Nd3 1/2-1/2
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        // The bishop already attacks f7. Nd3 clears the rook's file.
        #expect(game.positions[0].attackers(to: 53, by: .white).map(squareName) == ["c4"])
        #expect(game.positions[1].attackers(to: 53, by: .white).map(squareName) == ["f1", "c4"])
        #expect(PracticeLesson.line(from: game.positions[0], moves: ["f4d3"]) ==
                "After Nd3, White’s rook on f1 attacks the pawn on f7 beside Black’s king.")
        #expect(game.reviewExplanation(at: 0, analysis: nil) ==
                "Nd3 lets White’s rook on f1 attack the pawn on f7 beside Black’s king.")
    }

    @Test func directAimNamesTheTargetWithoutRepeatingThePiece() throws {
        #expect(try line("6k1/7p/8/8/8/8/8/K4B2 w - - 0 1", "f1d3") ==
                "Bd3 aims at h7, next to Black’s king.")
        #expect(try line("k4b2/8/8/8/8/8/7P/6K1 b - - 0 1", "f8d6") ==
                "Bd6 aims at h2, next to White’s king.")
        #expect(try line("6k1/7p/6p1/8/8/8/8/K4B2 w - - 0 1", "f1d3") == nil)
        #expect(try line("k4b2/8/8/8/8/6P1/7P/6K1 b - - 0 1", "f8d6") == nil)
    }

    @Test func aDiagonalMustRemoveARealKingMove() throws {
        #expect(try line("8/6k1/8/8/8/4N3/8/K1B5 w - - 0 1", "e3c4") ==
                "Nc4 lets White’s bishop on c1 deny h6 to Black’s king.")
        #expect(try line("k1b5/8/4n3/8/8/8/6K1/8 b - - 0 1", "e6c5") ==
                "Nc5 lets Black’s bishop on c8 deny h3 to White’s king.")
        // A second knight already covers the only relevant square.
        #expect(try line("8/6k1/8/8/6N1/4N3/8/K1B5 w - - 0 1", "e3c4") == nil)
        #expect(try line("k1b5/8/4n3/6n1/8/8/6K1/8 b - - 0 1", "e6c5") == nil)
    }

    @Test func noRestrictionWhenTheSliderCanBeTakenOrAnotherExitOpens() throws {
        #expect(try line("r2b1n2/8/8/3k4/8/8/7P/Q4K2 w - - 1 63", "a1a4") == nil)
        #expect(try line("2k3rr/1ppq2p1/p3n2B/3p3q/2Np2p1/8/PPP2PPP/R3R1K1 w - - 2 24", "h6g5") == nil)
    }

    @Test func blockedPinnedAndUnchangedLinesAreSilent() throws {
        #expect(try line("6k1/5p2/5P2/8/5N2/8/8/K4R2 w - - 0 1", "f4d3") == nil)
        #expect(try line("k4r2/8/8/5n2/8/5p2/5P2/6K1 b - - 0 1", "f5d6") == nil)
        #expect(try line("6k1/5p2/8/8/5N2/8/8/r4RK1 w - - 0 1", "f4d3") == nil)
        #expect(try line("6k1/5p2/8/8/8/8/8/K4R2 w - - 0 1", "f1f3") == nil)
    }

    @Test func shieldAndCastlingChangesHaveTheirOwnComments() throws {
        #expect(try line("8/1k6/8/8/8/8/4P3/4KB2 w - - 0 1", "e2e3") == nil)
        #expect(try line("6k1/5p2/8/8/8/8/8/4K2R w K - 0 1", "h1f1") == nil)
        #expect(try line("6k1/5p2/8/8/8/8/8/4K2R w - - 0 1", "h1f1") ==
                "Rf1 aims at f7, next to Black’s king.")
    }
}
