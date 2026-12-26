import Testing
@testable import TrainerCore

struct PawnRaceCommentTests {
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
