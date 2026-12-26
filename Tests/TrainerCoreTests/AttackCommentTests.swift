import Testing
@testable import TrainerCore

struct AttackCommentTests {
    private func comment(_ fen: String, _ uci: String) throws -> String? {
        let board = try Position(fen: fen)
        let move = try #require(board.parse(uci))
        return MoveComment(before: board, move: move, after: board.playing(move)).doubleAttack
    }

    @Test func operaGameChecksAndAttacksTheQueenWithoutPromisingAWin() throws {
        let fen = "4kb1r/p2r1ppp/4qn2/1B2p1B1/4P3/1Q6/PPP2PPP/2KR4 w k - 2 15"
        #expect(try comment(fen, "b5d7") == "Bxd7+ forks the king on e8 and the queen on e6.")
    }

    @Test func directAndUncoveredSkewers() throws {
        #expect(try comment("8/8/4R3/8/8/4K3/8/5r1k b - - 0 1", "f1e1") ==
                "Re1+ skewers the king on e3 with the rook on e6 behind it.")
        #expect(try comment("q7/8/k7/8/8/8/N6K/R7 w - - 0 1", "a2c3") ==
                "After Nc3+, the rook on a1 skewers the king on a6 with the queen on a8 behind it.")
    }

    @Test func quietForkNeedsTwoLegalCapturesAndASafeAttacker() throws {
        #expect(try comment("7k/8/3r1q2/8/8/6N1/K7/8 w - - 0 1", "g3e4") ==
                "Ne4 forks the rook on d6 and the queen on f6.")
        #expect(try comment("7k/8/3r1q2/5p2/8/6N1/K7/8 w - - 0 1", "g3e4") == nil)
        // The knight can take the queen, but the e8 rook pins it to the king.
        #expect(try comment("4r2k/8/3r1q2/8/4q3/5PN1/8/4K3 w - - 0 1", "g3e4") == nil)
    }
}
