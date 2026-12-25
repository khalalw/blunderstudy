import Testing
import TrainerCore

struct TimeoutMateTests {
    @Test func materialIsSideSpecificAndAllowsCooperation() throws {
        for (fen, white, black) in [
            // A bare king, single minor or bishops restricted to one color.
            ("7k/8/8/8/8/8/8/K7 w - - 0 1", false, false),
            ("7k/8/8/8/8/8/8/KB6 w - - 0 1", false, false),
            ("7k/8/8/8/8/8/8/KN6 w - - 0 1", false, false),
            ("b6k/8/8/8/8/8/8/KB6 w - - 0 1", false, false),
            ("6rk/8/8/8/8/8/8/KB6 w - - 0 1", false, true),
            ("6qk/8/8/8/8/8/8/KN6 w - - 0 1", false, true),
            // Two knights can mate with help, as can a single minor if
            // opposing pieces can block an escape square.
            ("7k/8/8/8/8/8/8/KNN5 w - - 0 1", true, false),
            ("1b5k/8/8/8/8/8/8/KB6 w - - 0 1", true, true),
            ("6rk/8/8/8/8/8/8/KN6 w - - 0 1", true, true),
            ("7k/7p/8/8/8/8/8/KB6 w - - 0 1", true, true)
        ] {
            let position = try Position(fen: fen)
            #expect(position.canPossiblyMate(.white) == white)
            #expect(position.canPossiblyMate(.black) == black)
        }
    }

    @Test func forcedCaptureAndBlockedPawnWallAreDraws() throws {
        let forced = try Position(fen: "k7/R1K5/8/8/8/8/8/8 b - - 0 1")
        #expect(forced.legalMoves.count == 1)
        #expect(!forced.canPossiblyMate(.white))

        // All gaps are guarded and neither king can pass or attack a pawn.
        let wall = try Position(fen: "7k/8/8/p1p1p1p1/P1P1P1P1/8/8/K7 w - - 0 1")
        #expect(!wall.canPossiblyMate(.white))
        #expect(!wall.canPossiblyMate(.black))
    }

    @Test func mateTakesPriorityOverTheAutomaticDraw() throws {
        let mateInOne = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 149 100")
        #expect(mateInOne.canPossiblyMate(.white))
        let mateBeforeLastPly = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 148 100")
        #expect(mateBeforeLastPly.canPossiblyMate(.white))
        let onlyQuietMoves = try Position(fen: "k7/8/1K6/8/8/8/8/7R b - - 149 100")
        #expect(!onlyQuietMoves.canPossiblyMate(.white))
    }

    @Test func automaticDrawLeavesTooFewMovesEvenWithAQueen() throws {
        let noTime = try Position(fen: "8/8/5k2/8/2Q5/8/8/K7 b - - 146 100")
        #expect(!noTime.canPossiblyMate(.white))
        // Black's pawn can restart the count and allow a later mate.
        let reset = try Position(fen: "8/p7/5k2/8/2Q5/8/8/K7 w - - 148 100")
        #expect(reset.canPossiblyMate(.white))
    }
}
