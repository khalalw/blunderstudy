import Testing
@testable import TrainerCore

struct MateCommentTests {
    private func comment(_ fen: String, _ uci: String) throws -> String? {
        let before = try Position(fen: fen)
        let move = try #require(before.parse(uci))
        return MoveComment(before: before, move: move, after: before.playing(move)).checkmate
    }

    @Test(arguments: [
        ("7k/6pp/8/8/3R4/8/8/K7 w - - 0 1", "d4d8", "back-rank mate", "Black’s pawns block g7 and h7"),
        ("k7/8/8/3r4/8/8/6PP/7K b - - 0 1", "d5d1", "back-rank mate", "White’s pawns block g2 and h2"),
        ("6rk/6pp/8/4N3/8/8/8/4K3 w - - 0 1", "e5f7", "smothered mate", "knight on f7"),
        ("4k3/8/8/8/4n3/8/6PP/6RK b - - 0 1", "e4f2", "smothered mate", "knight on f2"),
        ("8/8/7p/R4pPk/7p/8/8/K5R1 w - f6 0 2", "g5f6", "gxf6#", "rook on a5"),
        ("4rkr1/4p1p1/8/8/8/8/8/4K2R w K - 0 1", "e1g1", "O-O#", "rook on f1"),
        ("7k/1P4pp/8/8/8/8/8/K7 w - - 0 1", "b7b8q", "back-rank mate", "queen on b8"),
        ("R4B1k/7p/5K2/8/8/8/8/8 w - - 0 1", "f8g7", "double check", "bishop on g7 and the rook on a8"),
        ("7k/5K2/6Q1/8/8/8/8/8 w - - 0 1", "g6g7", "queen on g7 is protected", "king on h8")
    ])
    func namesActualCheckers(_ fen: String, _ move: String, _ first: String, _ second: String) throws {
        let text = try #require(try comment(fen, move))
        #expect(text.contains(first) && text.contains(second))
    }

    @Test func requiresMateAndTheEntirePattern() throws {
        #expect(try comment("7k/6p1/8/8/3R4/8/8/K7 w - - 0 1", "d4d8") == nil)
        #expect(try comment("7k/5K2/4Q3/8/8/8/8/8 w - - 0 1", "e6g6") == nil) // stalemate
        let gap = try #require(try comment("7k/6p1/6K1/8/3R4/8/8/8 w - - 0 1", "d4d8"))
        #expect(!gap.contains("back-rank"))
        let flight = try #require(try comment("7k/4N1pp/8/4N3/8/8/8/4K3 w - - 0 1", "e5f7"))
        #expect(!flight.contains("smothered"))
    }
}
