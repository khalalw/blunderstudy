import Testing
@testable import TrainerCore

struct EndgameActivityTests {
    private func note(_ fen: String, _ uci: String) throws -> String? {
        let board = try Position(fen: fen)
        let move = try #require(board.parse(uci))
        return MoveComment(before: board, move: move, after: board.playing(move)).endgameActivity
    }

    @Test(arguments: [
        ("8/4k3/8/8/4K3/3P4/8/8 w - - 0 1", "e4e5", "opposition across e6"),
        ("8/8/3p4/4k3/8/8/4K3/8 b - - 0 1", "e5e4", "opposition across e3"),
        ("7k/8/P7/8/8/8/8/3R2K1 w - - 0 1", "d1a1", "rook behind White’s passed pawn on a6"),
        ("3r2k1/8/8/8/8/p7/8/7K b - - 0 1", "d8a8", "rook behind Black’s passed pawn on a3"),
        ("7k/8/P7/8/8/8/6K1/3r4 b - - 0 1", "d1a1", "rook behind White’s passed pawn on a6"),
        ("7k/8/8/8/8/1p6/8/2K5 w - - 0 1", "c1b2", "blocking its advance"),
        ("2k5/8/1P6/8/8/8/8/7K b - - 0 1", "c8b7", "blocking its advance"),
        ("7k/8/8/8/2P5/8/4K3/8 w - - 0 1", "e2d3", "supports White’s passed pawn on c4"),
        ("8/4k3/8/2p5/8/8/8/7K b - - 0 1", "e7d6", "supports Black’s passed pawn on c5"),
        ("7k/8/8/2p5/8/8/4K3/8 w - - 0 1", "e2d3", "closer to Black’s passed pawn on c5"),
        ("8/4k3/8/8/2P5/8/8/7K b - - 0 1", "e7d6", "closer to White’s passed pawn on c4"),
        ("7k/8/8/8/8/3R4/p7/6K1 w - - 0 1", "d3d1", "covers a1, the promotion square"),
        ("6k1/P7/3r4/8/8/8/8/7K b - - 0 1", "d6d8", "covers a8, the promotion square")
    ])
    func changedRelationship(_ fen: String, _ move: String, _ detail: String) throws {
        let text = try #require(try note(fen, move))
        #expect(text.contains(detail))
    }

    @Test(arguments: [
        ("7k/1p6/P7/8/8/8/8/3R2K1 w - - 0 1", "d1a1"),
        ("3r2k1/8/8/8/8/p7/1P6/7K b - - 0 1", "d8a8"),
        ("7k/8/P7/8/N7/8/8/3R2K1 w - - 0 1", "d1a1"),
        ("3r2k1/8/8/n7/8/p7/8/7K b - - 0 1", "d8a8"),
        ("7k/8/P7/8/8/8/8/R5K1 w - - 0 1", "a1a2"),
        ("7k/8/8/8/8/3R4/p7/2N3K1 w - - 0 1", "d3d1"),
        ("6k1/P7/3r4/8/8/8/8/7K b - - 0 1", "d6c6"),
        ("8/4k3/8/8/4K3/8/8/8 w - - 0 1", "e4e5"),
        ("7k/8/8/8/2P5/8/4K3/8 w - - 0 1", "e2f1")
    ])
    func noNewRelationship(_ fen: String, _ move: String) throws {
        #expect(try note(fen, move) == nil)
    }
}
