import Testing
@testable import TrainerCore

struct PreventedTacticTests {
    private func note(_ fen: String, _ uci: String) throws -> String? {
        let board = try Position(fen: fen)
        let move = try #require(board.parse(uci))
        return MoveComment(before: board, move: move, after: board.playing(move)).prevention
    }

    @Test func pawnCanAnswerThePinOnEitherSide() throws {
        #expect(try note("2b3k1/8/8/8/8/5N2/7P/3Q2K1 w - - 0 1", "h2h3") ==
                "h3 guards g4, so the pawn can take a bishop trying to pin the knight on f3 to the queen on d1.")
        #expect(try note("3q2k1/7p/5n2/8/8/8/8/2B3K1 b - - 0 1", "h7h6") ==
                "h6 guards g5, so the pawn can take a bishop trying to pin the knight on f6 to the queen on d8.")
    }

    @Test func knightForkWasAvailableWithoutThePawnPush() throws {
        #expect(try note("7k/8/8/3n4/8/3R4/P1K5/8 w - - 0 1", "a2a3") ==
                "a3 guards b4, so the pawn can take a knight trying to fork the king on c2 and the rook on d3.")
        #expect(try note("8/p1k5/3r4/8/3N4/8/8/7K b - - 0 1", "a7a6") ==
                "a6 guards b5, so the pawn can take a knight trying to fork the king on c7 and the rook on d6.")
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
