import Testing
@testable import TrainerCore

struct KingSafetyCommentTests {
    private func note(_ fen: String, _ uci: String) throws -> String? {
        let board = try Position(fen: fen)
        let move = try #require(board.parse(uci))
        let note = MoveComment(before: board, move: move, after: board.playing(move))
        var escape: String?
        return note.kingSafety(escape: &escape) ?? escape
    }

    @Test func actualRightsNotJustHomeSquares() throws {
        let home = "r3k2r/8/8/8/8/8/8/R3K2R"
        #expect(try note("\(home) w KQkq - 0 1", "e1e2") == "Ke2 ends White’s right to castle.")
        #expect(try note("\(home) b KQkq - 0 1", "a8b8") == "Rb8 ends Black’s right to castle queenside.")
        #expect(try note("\(home) b k - 0 1", "h8h1") == "Rxh1+ ends Black’s right to castle kingside.")
        #expect(try note("\(home) w k - 0 1", "h1h8") == "Rxh8+ ends Black’s right to castle kingside.")
        #expect(try note("\(home) b k - 0 1", "a8b8") == nil)
        #expect(try note("\(home) w KQkq - 0 1", "e1g1") == nil)
        #expect(try note("\(home) b KQkq - 0 1", "e8c8") == nil)
    }

    @Test func onlyLegalBackRankEscapes() throws {
        #expect(try note("k7/8/8/8/8/8/5PPP/6K1 w - - 0 1", "h2h3") ==
                "h3 gives the king room on h2.")
        #expect(try note("1k6/ppp5/8/8/8/8/8/7K b - - 0 1", "a7a6") ==
                "a6 gives the king room on a7.")
        #expect(try note("k7/8/3b4/8/8/8/5PPP/6K1 w - - 0 1", "h2h3") == nil)
        #expect(try note("1k6/ppp5/8/8/8/4B3/8/7K b - - 0 1", "a7a6") == nil)
    }

    @Test func closingTheLastExitDoesNotProveMate() throws {
        let hanging = "r1b2k1r/p1pp1Bpp/n7/1pb2P2/7q/3Q4/PPP2PPP/RNB2KNR b - - 1 14"
        #expect(try note(hanging, "h4e4") == nil)
        #expect(try note("k3r3/8/8/8/8/6B1/5PP1/6K1 w - - 0 1", "g3h2") ==
                "Bh2 blocks the king’s last escape from the back rank.")
        #expect(try note("k3r3/4b3/8/8/8/8/5PP1/6K1 b - - 0 1", "e7d6") ==
                "Bd6 covers h2, the last escape from the back rank for the king on g1.")
        #expect(try note("k3r3/4b3/8/8/8/8/6P1/6K1 b - - 0 1", "e7d6") == nil)
    }

    @Test func shieldChangesOnlyNearTheKing() throws {
        #expect(try note("k7/8/8/8/8/8/1P3PPP/6K1 w - - 0 1", "g2g4") ==
                "g4 moves the pawn from g2 out of the shield around the king on g1.")
        #expect(try note("k7/8/8/8/8/8/1P3PPP/6K1 w - - 0 1", "b2b4") == nil)
        #expect(try note("6k1/5ppp/8/8/8/3B4/8/K7 w - - 0 1", "d3h7") ==
                "Bxh7+ removes a pawn from the shield around the king on g8.")
    }
}
