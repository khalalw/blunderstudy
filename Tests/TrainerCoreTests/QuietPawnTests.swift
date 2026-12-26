import Testing
@testable import TrainerCore

struct QuietPawnTests {
    private func note(_ fen: String, _ uci: String) throws -> String? {
        let board = try Position(fen: fen)
        let move = try #require(board.parse(uci))
        return MoveComment(before: board, move: move, after: board.playing(move)).pawnPurpose
    }

    @Test func passedPawnDistanceIsNotAPromiseOfPromotion() throws {
        #expect(try note("7k/8/P7/8/8/8/8/7K w - - 0 1", "a6a7") ==
                "a7 brings the passed pawn within one square of promotion.")
        #expect(try note("k7/8/8/8/7p/8/8/K7 b - - 0 1", "h4h3") ==
                "h3 brings the passed pawn within 2 squares of promotion.")
        #expect(try note("7k/1p6/8/8/P7/8/8/7K w - - 0 1", "a4a5") == nil)
        #expect(try note("k7/8/8/8/7p/8/7P/K7 b - - 0 1", "h4h3") == nil)
        #expect(try note("7k/8/8/8/P7/8/1p6/7K b - - 0 1", "b2b1q") == nil)
    }

    @Test func aChallengeRequiresALegalPawnCapture() throws {
        #expect(try note("7k/8/8/3p4/8/8/2P5/7K w - - 0 1", "c2c4") == "c4 challenges the pawn on d5.")
        #expect(try note("7k/2p5/8/8/3P4/8/8/7K b - - 0 1", "c7c5") == "c5 challenges the pawn on d4.")
        #expect(try note("2r4k/8/8/8/3p4/8/2P5/2K5 w - - 0 1", "c2c3") == nil)
        #expect(try note("2k5/2p5/8/3P4/8/8/8/2R4K b - - 0 1", "c7c6") == nil)
    }

    @Test func newCentralSupportCanComeFromAnotherPiece() throws {
        #expect(try note("7k/2p5/8/8/3P4/8/2P5/7K w - - 0 1", "c2c3") == "c3 supports the pawn on d4.")
        #expect(try note("7k/5p2/8/4p3/8/8/5P2/7K b - - 0 1", "f7f6") == "f6 supports the pawn on e5.")
        #expect(try note("7k/8/8/8/3P4/8/8/6NK w - - 0 1", "g1f3") == "Nf3 supports the pawn on d4.")
        #expect(try note("1n5k/8/8/4p3/8/8/8/7K b - - 0 1", "b8c6") == "Nc6 supports the pawn on e5.")
        #expect(try note("7k/8/8/8/3P4/8/8/3R3K w - - 0 1", "d1d2") == nil)
        #expect(try note("3r3k/8/8/3p4/8/8/8/7K b - - 0 1", "d8d7") == nil)
    }

    @Test func centralControlAndTheFreedBishopMustBothBeReal() throws {
        #expect(try note(Position().fen, "e2e4") == "e4 controls d5 and opens a diagonal for the bishop on f1.")
        #expect(try note("2b4k/3p4/8/8/8/8/3P4/7K b - - 0 1", "d7d5") ==
                "d5 controls e4 and opens a diagonal for the bishop on c8.")
        #expect(try note("7k/4p3/8/8/8/4P3/3N4/2B4K w - - 0 1", "e3e4") == "e4 controls d5.")
        #expect(try note("2b4k/3n4/4p3/8/8/8/4P3/7K b - - 0 1", "e6e5") == "e5 controls d4.")
    }
}
