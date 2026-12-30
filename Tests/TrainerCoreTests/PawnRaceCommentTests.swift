import Testing
@testable import TrainerCore

struct PawnRaceCommentTests {
    @Test func gettingToTheBreakFirstChangesWhosePawnIsPassed() throws {
        let black = try Position(fen: "8/8/1p6/6k1/1P6/P7/8/4K3 b - - 0 1")
        #expect(PracticeLesson.line(from: black, moves: ["b6b5"]) ==
                "Only b5 covers a4. After a4, bxa4 gives Black a passed pawn. " +
                "If White plays a4 first, b5 allows a5, giving White a passed pawn instead.")
        let white = try Position(fen: "4k3/8/p7/1p6/6K1/1P6/8/8 w - - 0 1")
        #expect(PracticeLesson.line(from: white, moves: ["b3b4"]) ==
                "Only b4 covers a5. After a5, bxa5 gives White a passed pawn. " +
                "If Black plays a5 first, b4 allows a4, giving Black a passed pawn instead.")
        // Kb5 would also cover a4.
        let nearby = try Position(fen: "8/8/1p6/8/1Pk5/P7/8/4K3 b - - 0 1")
        #expect(PracticeLesson.line(from: nearby, moves: ["b6b5"])?.hasPrefix("b5 covers a4.") == true)
    }

    @Test(arguments: [
        ("8/8/1p6/6k1/1PP5/P7/8/4K3", "c4b5", 1),
        ("8/8/Kp6/6k1/1P6/P7/8/8", "a6b5", 1),
        ("8/1p6/8/2P3k1/1P6/P7/8/4K3", "c5b6", 1), // En passant.
        ("8/8/1pp5/6k1/1PP5/P7/8/4K3", "c4b5", 0) // ...cxb5 trades evenly.
    ])
    func winningTheBlockingPawnRefutesTheTimingNote(_ setup: String, _ reply: String, _ gain: Int) throws {
        let board = try Position(fen: "\(setup) b - - 0 1")
        let move = try #require(board.parse("b5"))
        let after = board.playing(move)
        let take = try #require(after.parse(reply))
        #expect(after.captureFact(take)?.gain == gain)
        let idea = MoveComment(before: board, move: move, after: after).pawnBreakTiming
        #expect((idea != nil) == (gain == 0))
    }

    @Test func bothMoveOrdersMustProduceAPasser() throws {
        for fen in [
            "8/8/pp6/6k1/1P6/P7/8/4K3 b - - 0 1", // a5 would still be blocked.
            "8/8/1p6/6k1/1P6/P7/1P6/4K3 b - - 0 1", // b2 keeps a4 from being passed.
            "8/8/1p6/6k1/1P6/PP6/8/4K3 b - - 0 1" // b3 can recapture on a4.
        ] {
            let board = try Position(fen: fen)
            let move = try #require(board.parse("b5"))
            let note = MoveComment(before: board, move: move, after: board.playing(move))
            #expect(note.pawnBreakTiming == nil)
        }
    }

    private func note(_ fen: String, _ uci: String) throws -> String? {
        let board = try Position(fen: fen)
        let move = try #require(board.parse(uci))
        return MoveComment(before: board, move: move, after: board.playing(move)).pawnRace
    }

    @Test func outsideTheSquareInBothDirections() throws {
        #expect(try note("8/4k3/8/P7/8/8/8/7K w - - 0 1", "a5a6") ==
                "a6 leaves the king on e7 too far away to catch the pawn if it advances straight to a8 in 2 pushes.")
        #expect(try note("k7/8/8/8/7p/8/3K4/8 b - - 0 1", "h4h3") ==
                "h3 leaves the king on d2 too far away to catch the pawn if it advances straight to h1 in 2 pushes.")
    }

    @Test func theKingCanTakeThePromotedPiece() throws {
        #expect(try note("8/2k5/P7/8/8/8/8/7K w - - 0 1", "a6a7")?.contains("capture the new queen") == true)
        #expect(try note("k7/8/8/8/8/7p/5K2/8 b - - 0 1", "h3h2")?.contains("capture the new queen") == true)
        #expect(try note("k7/8/P7/8/8/8/8/7K w - - 0 1", "a6a7")?.contains("immediately") == true)
    }

    @Test func sideToMoveAndDoubleStepAffectTheRace() throws {
        #expect(try note("8/5k2/8/8/8/8/P7/7K b - - 0 1", "f7g7")?.contains("5 pushes") == true)
        #expect(try note("8/6k1/8/8/8/8/P6K/8 w - - 0 1", "h2h1")?.contains("too far") == false)
    }

    @Test func kingSupportBlockersAndStalemates() throws {
        #expect(try note("2k5/8/PK6/8/8/8/8/8 w - - 0 1", "a6a7") == nil)
        #expect(try note("7k/K7/8/P7/8/8/8/8 w - - 0 1", "a5a6") == nil)
        #expect(try note("k7/8/PK6/8/8/8/8/8 w - - 0 1", "a6a7") == nil)
        // After Ka7, c8=Q leaves Black stalemated.
        #expect(try note("8/2P5/k1K5/8/8/8/8/8 b - - 0 1", "a6a7") == nil)
        #expect(try note("7k/8/8/P7/8/8/7p/7K w - - 0 1", "a5a6") == nil)
    }
}
