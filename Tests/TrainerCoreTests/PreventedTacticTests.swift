import Foundation
import Testing
@testable import TrainerCore

struct PreventedTacticTests {
    private func comment(_ fen: String, _ uci: String) throws -> MoveComment {
        let board = try Position(fen: fen)
        let move = try #require(board.parse(uci))
        return MoveComment(before: board, move: move, after: board.playing(move))
    }

    private func note(_ fen: String, _ uci: String) throws -> String? {
        try comment(fen, uci).prevention
    }

    @Test func pawnCanAnswerThePinOnEitherSide() throws {
        #expect(try note("2b3k1/8/8/8/8/5N2/7P/3Q2K1 w - - 0 1", "h2h3") ==
                "h3 guards g4, so the pawn can take a bishop trying to pin the knight on f3 to the queen on d1.")
        #expect(try note("3q2k1/7p/5n2/8/8/8/8/2B3K1 b - - 0 1", "h7h6") ==
                "h6 guards g5, so the pawn can take a bishop trying to pin the knight on f6 to the queen on d8.")
    }

    @Test func aPawnCanPrepareKnightDevelopmentBeforeThePinExists() throws {
        // Qd1 covers g4 now, but Nf3 would block the queen's defense.
        for (pgn, expected) in [
            ("1.e4 e5 2.Nc3 d6 3.h3 1/2-1/2",
             "h3 guards g4. If White plays Nf3, a pin with Bg4 would run into hxg4."),
            ("1.e4 e5 2.d3 h6 1/2-1/2",
             "h6 guards g5. If Black plays Nf6, a pin with Bg5 would run into hxg5."),
            ("1.d4 e5 2.a3 1/2-1/2",
             "a3 guards b4. If White plays Nc3, a pin with Bb4 would run into axb4.")
        ] {
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let ply = game.moves.count - 1
            #expect(PracticeLesson.line(from: game.positions[ply], moves: [game.moves[ply].uci]) == expected)
            #expect(game.reviewExplanation(at: ply, analysis: nil) == expected)
        }
    }

    @Test func preparationRequiresLegalDevelopmentAndAnActualPin() throws {
        // The e-pawn blocks the pin, the d-pawn blocks the bishop, or f3 is occupied.
        #expect(try note("2b3k1/8/8/8/8/8/4P2P/3QK1N1 w - - 0 1", "h2h3") == nil)
        #expect(try note("2b3k1/3p4/8/8/8/8/7P/3QK1N1 w - - 0 1", "h2h3") == nil)
        #expect(try note("2b3k1/8/8/8/8/5P2/7P/3QK1N1 w - - 0 1", "h2h3") == nil)
        // No target behind the knight, a pinned h-pawn, or a knight already guarding g4.
        #expect(try note("2b3k1/8/8/8/8/8/7P/4K1N1 w - - 0 1", "h2h3") == nil)
        #expect(try note("2b3kr/8/8/8/8/8/7P/3Q2NK w - - 0 1", "h2h3") == nil)
        #expect(try note("2b3k1/8/8/8/8/4N3/7P/3QK1N1 w - - 0 1", "h2h3") == nil)
        // Nf3 would simply lose the knight to the e-pawn.
        #expect(try note("2b3k1/8/8/8/4p3/8/7P/3QK1N1 w - - 0 1", "h2h3") == nil)
    }

    @Test func knightForkWasAvailableWithoutThePawnPush() throws {
        #expect(try note("7k/8/8/3n4/8/3R4/P1K5/8 w - - 0 1", "a2a3") ==
                "a3 guards b4, so the pawn can take a knight trying to fork the king on c2 and the rook on d3.")
        #expect(try note("8/p1k5/3r4/8/3N4/8/8/7K b - - 0 1", "a7a6") ==
                "a6 guards b5, so the pawn can take a knight trying to fork the king on c7 and the rook on d6.")
    }

    @Test func aQueenCannotSafelyGuardTheEntryAgainstABishop() throws {
        // Before the push, Qxg4 is legal but Bxg4 takes the queen.
        for (fen, move, expected) in [
            ("2b3k1/7p/5n2/8/8/8/7P/3Q2K1 w - - 0 1", "h2h3",
             "h3 keeps the knight on f6 from settling on g4. White can now answer Ng4 with hxg4."),
            ("3q2k1/7p/8/8/8/5N2/7P/2B3K1 b - - 0 1", "h7h6",
             "h6 keeps the knight on f3 from settling on g5. Black can now answer Ng5 with hxg5.")
        ] {
            let board = try Position(fen: fen)
            #expect(PracticeLesson.line(from: board, moves: [move]) == expected)
        }
    }

    @Test func knightEntryIsAFallbackForQuietOpeningMoves() throws {
        for (pgn, expected) in [
            // Ruy Lopez, Ponziani and Semi-Slav
            ("1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 4.Ba4 Nf6 5.O-O Be7 6.Re1 b5 7.Bb3 d6 8.c3 1/2-1/2",
             "c3 controls d4 and opens a diagonal for the bishop on b3."),
            ("1.e4 e5 2.Nf3 Nc6 3.c3 1/2-1/2", "c3 controls d4."),
            ("1.d4 d5 2.c4 e6 3.Nc3 Nf6 4.Nf3 c6 1/2-1/2", "c6 supports the pawn on d5."),
            // Najdorf. After ...Nc6 White could trade with Nxc6 instead of pinning.
            ("1.e4 c5 2.Nf3 d6 3.d4 cxd4 4.Nxd4 Nf6 5.Nc3 a6 1/2-1/2",
             "a6 keeps the knight on c3 from settling on b5. Black can now answer Ncb5 with axb5.")
        ] {
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let ply = game.moves.count - 1
            let board = game.positions[ply], move = game.moves[ply]
            let step = MoveComment(before: board, move: move, after: game.positions[ply + 1])
            #expect(step.prevention == nil)
            #expect(step.knightEntry != nil)
            #expect(PracticeLesson.line(from: board, moves: [move.uci]) == expected)
            #expect(game.reviewExplanation(at: ply, analysis: nil) == expected)
        }
    }

    @Test func attackingTheQueenNeverGetsAKnightEntryNote() throws {
        // g3 also covers f4 against ...Nf4.
        let step = try comment("6k1/7p/4n3/8/7q/8/6PP/K7 w - - 0 1", "g2g3")
        let attack = "g3 attacks the queen on h4."
        #expect(step.prevention == nil)
        #expect(step.knightEntry == nil)
        #expect(step.quietPurpose() == attack)
        #expect(step.quietPurpose(allowAttack: false) == nil)
        #expect(PracticeLesson.line(from: step.before, moves: [step.move.uci]) == attack)
    }

    @Test func knightEntryNeedsANewSafeCaptureOnAnAdvancedSquare() throws {
        #expect(try comment("6k1/8/2n5/8/8/8/P7/6K1 w - - 0 1", "a2a3").knightEntry ==
                "a3 keeps the knight on c6 from settling on b4. White can now answer Nb4 with axb4.")
        // The queen could already take, or the bishop could already trade.
        #expect(try comment("6k1/8/5n2/8/8/8/7P/3Q2K1 w - - 0 1", "h2h3").knightEntry == nil)
        #expect(try comment("2b3k1/8/5n2/8/8/5B2/7P/6K1 w - - 0 1", "h2h3").knightEntry == nil)
        // A pinned pawn, a pinned knight, and a jump on the knight’s own half.
        #expect(try comment("2b3kr/8/5n2/8/8/8/7P/3Q3K w - - 0 1", "h2h3").knightEntry == nil)
        #expect(try comment("5k2/8/5n2/8/8/8/7P/5RK1 w - - 0 1", "h2h3").knightEntry == nil)
        #expect(try comment("6k1/5n2/8/8/8/8/7P/6K1 w - - 0 1", "h2h4").knightEntry == nil)
    }

    @Test func takingTheKnightMustNotAllowMate() throws {
        let board = try Position(fen: "6k1/8/3b1n2/8/7q/8/5PPP/5RK1 w - - 0 1")
        let line = board.replay(["h2h3", "f6g4", "h3g4", "h4h2"])
        #expect(line?.last?.san == "Qh2#")
        #expect(try comment(board.fen, "h2h3").knightEntry == nil)
    }

    @Test func currentAndFuturePinsTakePriorityOverAKnightEntry() throws {
        for (fen, expected) in [
            ("2b3k1/7p/5n2/8/8/5N2/7P/3Q2K1 w - - 0 1",
             "h3 guards g4, so the pawn can take a bishop trying to pin the knight on f3 to the queen on d1."),
            ("2b3k1/7p/5n2/8/8/8/7P/3QK1N1 w - - 0 1",
             "h3 guards g4. If White plays Nf3, a pin with Bg4 would run into hxg4.")
        ] {
            let step = try comment(fen, "h2h3")
            #expect(step.knightEntry != nil)
            #expect(step.prevention == expected)
            #expect(step.quietPurpose() == expected)
        }
    }

    @Test func noPinIfTheBishopIsBlockedOrItselfPinned() throws {
        #expect(try note("2b3k1/3p4/8/8/8/5N2/7P/3Q2K1 w - - 0 1", "h2h3") == nil)
        #expect(try note("3q2k1/7p/5n2/8/8/8/8/r1B3K1 b - - 0 1", "h7h6") == nil)
    }

    @Test func pinnedPawnOrExistingDefenseDoesNotStopANewThreat() throws {
        #expect(try note("2b3kr/8/8/8/8/5N2/7P/3Q3K w - - 0 1", "h2h3") == nil)
        #expect(try note("8/p1k5/2pr4/8/3N4/8/8/7K b - - 0 1", "a7a6") == nil)
        #expect(try note("7k/8/8/8/8/8/p7/7K b - - 0 1", "a2a1q") == nil)
        #expect(try note("7k/8/8/8/8/p7/8/7K b - - 0 1", "a3a2") == nil)
    }
}
