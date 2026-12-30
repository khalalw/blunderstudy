import Foundation
import Testing
@testable import TrainerCore

struct QuietCommentTests {
    private func comment(_ fen: String, _ uci: String) throws -> MoveComment {
        let board = try Position(fen: fen)
        let move = try #require(board.parse(uci))
        return MoveComment(before: board, move: move, after: board.playing(move))
    }

    @Test func immediateMateMustActuallyBeStopped() throws {
        for (fen, safe, other, mate) in [
            ("rnbqkbnr/pppp1ppp/8/4p3/6P1/5P2/PPPPP2P/RNBQKBNR w KQkq - 0 3", "e2e4", "a2a3", "Qh4#"),
            ("rnbqkbnr/ppppp2p/5p2/6p1/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 3", "e7e5", "a7a6", "Qh5#")
        ] {
            let stop = try comment(fen, safe)
            #expect(stop.preventsMate?.contains(mate) == true)
            #expect(try comment(fen, other).preventsMate == nil)
            #expect(try comment(fen, other).quietPurpose(reviewingGame: true)?.contains(mate) == true)
            #expect(stop.quietPurpose(reviewingGame: true)?.contains(mate) != true)
            #expect(PracticeLesson.line(from: stop.before, moves: [safe]) == stop.preventsMate)
        }
    }

    @Test(arguments: [
        ("6k1/5ppp/8/8/8/8/5PPP/1N4K1", "h3 gives the king room on h2."),
        ("6k1/5ppp/8/8/6p1/8/5PPP/1N4K1", "h3 challenges the pawn on g4."),
        ("4r1k1/5ppp/8/8/8/8/5PPP/6K1", "h3 stops the threat of Re1#."),
        ("6k1/5ppp/3b4/8/8/8/5PPP/1N4K1", nil as String?)
    ])
    func aNewKingExitIsOnlyAFallback(_ pieces: String, _ expected: String?) throws {
        let pgn = """
        [SetUp "1"]
        [FEN "\(pieces) w - - 0 1"]

        1.h3 1/2-1/2
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        #expect(PracticeLesson.line(from: game.positions[0], moves: ["h2h3"]) == expected)
        let review = expected ?? Game.quietMove
        #expect(game.reviewExplanation(at: 0, analysis: nil) == review)
        #expect(game.reviewNote(at: 0, analysis: nil, inReport: true)?.text == review)
    }

    @Test func theExitStillRequiresAnEligibleStructureNote() throws {
        let step = try comment("6k1/5ppp/8/8/8/8/5PPP/1N4K1 w - - 0 1", "h2h3")
        #expect(step.quietPurpose(describeStructure: false) == nil)
        let pawns = try comment("6k1/5ppp/8/8/8/8/5PPP/6K1 w - - 0 1", "h2h3")
        #expect(pawns.quietPurpose() == nil)
    }

    @Test func newDefendersMustBeAbleToRecapture() throws {
        for (fen, good, other) in [
            ("4k3/8/8/2b5/3P4/8/8/4K1N1 w - - 0 1", "g1f3", "g1h3"),
            ("4k1n1/8/8/3p4/2B5/8/8/4K3 b - - 0 1", "g8f6", "g8h6")
        ] {
            let note = try comment(fen, good)
            #expect(note.protection?.contains("defends the pawn") == true)
            #expect(try comment(fen, other).protection == nil)
        }
        let pinned = try comment("4kr2/8/8/2b5/3P4/8/8/5KN1 w - - 0 1", "g1f3")
        #expect(pinned.protection == nil)
        // Only ...Bxe4 clears the diagonal for Bxe4. ...Nxe4 leaves d5 occupied.
        let diagonal = try comment("7k/3B4/5n2/3b4/4P3/8/8/K7 w - - 0 1", "d7c6")
        #expect(diagonal.protection == "Bc6 defends the pawn on e4 against the bishop on d5.")
    }

    @Test func aFreshAttackNeedsALegalFollowUp() throws {
        for (fen, attack, other) in [
            ("4k3/8/3q4/8/8/6N1/K7/8 w - - 0 1", "g3e4", "g3h5"),
            ("8/k7/6n1/8/8/3Q4/8/4K3 b - - 0 1", "g6e5", "g6h4")
        ] {
            #expect(try comment(fen, attack).freshAttack?.contains("attacks the queen") == true)
            #expect(try comment(fen, other).freshAttack == nil)
        }
    }

    @Test func movingOutOfAnEvenTradeIsNotAnEscape() throws {
        for (defended, loose, move) in [
            ("7k/8/8/5b2/8/8/8/RN5K w - - 0 1", "7k/8/8/5b2/8/8/8/1N5K w - - 0 1", "b1c3"),
            ("rn5k/8/8/8/5B2/8/8/7K b - - 0 1", "1n5k/8/8/8/5B2/8/8/7K b - - 0 1", "b8c6")
        ] {
            #expect(try comment(defended, move).protection == nil)
            #expect(try comment(loose, move).protection?.contains("moves the knight away") == true)
        }
    }

    @Test func anOutpostOutranksAnIncidentalFileNearTheKing() throws {
        for (fen, move, square) in [
            ("2r3k1/8/8/8/4P3/2N5/2PP4/2K5 w - - 0 1", "c3d5", "e4"),
            ("2k5/2pp4/2n5/4p3/8/8/8/2R3K1 b - - 0 1", "c6d4", "e5")
        ] {
            let step = try comment(fen, move)
            let expected = "\(step.san) puts the knight on an outpost supported by the pawn on \(square)."
            #expect(step.quietPurpose() == expected)
            let pgn = """
            [SetUp "1"]
            [FEN "\(fen)"]

            \(step.before.turn == .white ? "1." : "1...")\(step.san) 1/2-1/2
            """
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            #expect(game.reviewNote(at: 0, analysis: nil, inReport: true)?.text == expected)
            #expect(game.reviewExplanation(at: 0, analysis: nil) == expected)
        }
    }

    @Test func aCaptureOnTheDestinationRequiresAnExposedPiece() throws {
        for (fen, exposed, safe) in [
            ("7k/8/8/1p6/8/8/2P5/7K w - - 0 1", "c2c4", "c2c3"),
            ("7k/2p5/8/8/1P6/8/8/7K b - - 0 1", "c7c5", "c7c6")
        ] {
            let step = try comment(fen, exposed)
            let capture = try #require(step.after.legalMoves.first(where: { $0.to == step.move.to }))
            #expect(step.quietPurpose(playedReply: capture)?.contains("In the game") == true)
            #expect(step.quietPurpose()?.contains("In the game") != true)
            #expect(try comment(fen, safe).quietPurpose(playedReply: capture)?.contains("In the game") != true)
        }
    }

    @Test func noHypotheticalGrabOfABaitedKnight() throws {
        let lure = try comment("r4r2/p1pn1kpQ/1p1b1p1p/3b3q/8/1P1B1N2/PB3PPP/R3R1K1 w - - 2 20", "f3h4")
        #expect(PracticeLesson.line(from: lure.before, moves: ["f3h4"]) ==
                "After Nh4, taking the knight with Qxh4 allows Bg6#.")
        let noMate = try comment("r4r2/p1pn1kpQ/1p1b1p1p/3b3q/8/1P3N2/PB3PPP/R3R1K1 w - - 2 20", "f3h4")
        #expect(noMate.matingReplyToCapture == nil)
        let pawn = try Position(fen: "8/1p1k4/8/p1p5/P4P2/5K2/5P2/8 b - - 1 43")
        let line = ["b7b5", "a4b5", "a5a4"]
        #expect(PracticeLesson.line(from: pawn, moves: line)?.contains("After axb5, a4") == true)
        #expect(PracticeLesson.line(from: pawn, moves: [line[0]])?.contains("axb5") != true)
    }

    @Test func repeatingTheSameManeuverDoesNotRepeatThePlan() throws {
        let pgn = """
        [SetUp "1"]
        [FEN "6k1/8/8/8/8/8/P7/R5K1 w - - 0 1"]

        1.Rd1 Kh8 2.Ra1 Kg8 3.Rd1 1/2-1/2
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        #expect(game.reviewExplanation(at: 0, analysis: nil)?.contains("open d-file") == true)
        #expect(game.reviewExplanation(at: 4, analysis: nil)?.contains("open d-file") == false)
    }
}
