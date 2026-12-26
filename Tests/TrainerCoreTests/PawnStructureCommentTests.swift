import Testing
@testable import TrainerCore

struct PawnStructureCommentTests {
    private func note(_ fen: String, _ uci: String) throws -> String? {
        let board = try Position(fen: fen)
        let move = try #require(board.parse(uci))
        return MoveComment(before: board, move: move, after: board.playing(move)).pawnStructure
    }

    @Test(arguments: [
        ("7k/8/8/8/8/2n5/1PPP4/7K w - - 0 1", "b2c3", "White with doubled pawns on c2 and c3"),
        ("7k/1pp5/2N5/8/8/8/8/7K b - - 0 1", "b7c6", "Black with isolated doubled pawns on c7 and c6"),
        ("7k/8/8/2pp4/8/8/8/2R4K w - - 0 1", "c1c5", "Black with an isolated pawn on d5"),
        ("2r4k/8/8/8/2PP4/8/8/7K b - - 0 1", "c8c4", "White with an isolated pawn on d4"),
        ("7k/8/3p4/2P5/8/8/8/7K w - - 0 1", "c5d6", "White with a passed pawn on d6"),
        ("7k/8/8/8/2p5/3P4/8/7K b - - 0 1", "c4d3", "Black with a passed pawn on d3"),
        ("7k/1p6/8/2Pp4/8/8/8/7K w - d6 0 2", "c5d6", "White with a passed pawn on d6"),
        ("7k/8/8/2p5/2PP4/8/8/2R4K w - - 0 1", "d4c5", "doubled pawns"),
        ("2r4k/8/8/3pp3/8/2P5/8/7K b - - 0 1", "c8c3", "connected passed pawns on d5 and e5"),
        ("7k/8/8/3P4/8/2P5/8/7K w - - 0 1", "c3c4", "passed pawn on d5 protected by the pawn on c4"),
        ("7k/8/2p5/8/3p4/8/8/7K b - - 0 1", "c6c5", "passed pawn on d4 protected by the pawn on c5"),
        ("7k/P7/1P6/8/8/8/8/7K w - - 0 1", "a7a8q", "isolated pawn on b6"),
        ("7k/8/4b3/3N4/2P5/8/8/7K w - - 0 1", "c4c5", "knight on d5 without pawn support against Bxd5+"),
        ("7k/8/8/2p5/3n4/4B3/8/7K b - - 0 1", "c5c4", "knight on d4 without pawn support against Bxd4+")
    ])
    func changes(_ fen: String, _ move: String, _ fact: String) throws {
        let text = try #require(try note(fen, move))
        #expect(text.contains(fact))
    }

    @Test(arguments: [
        ("7k/8/8/2Pp4/8/8/8/7K w - d6 0 2", "c5d6"),
        ("7k/8/8/8/P7/8/8/7K w - - 0 1", "a4a5"),
        ("7k/8/8/7p/8/8/8/K7 b - - 0 1", "h5h4"),
        ("7k/8/8/3N4/2P5/8/8/7K w - - 0 1", "c4c5"),
        ("7k/8/8/2p5/3n4/8/8/7K b - - 0 1", "c5c4"),
        ("7k/8/4b3/3N4/2P5/8/8/3R3K w - - 0 1", "c4c5"),
        ("3r3k/8/8/2p5/3n4/4B3/8/7K b - - 0 1", "c5c4"),
        ("7k/8/8/3N4/2P5/8/4P3/7K w - - 0 1", "c4c5"),
        ("7k/5p2/8/2p5/3n4/8/8/7K b - - 0 1", "c5c4"),
        ("7k/8/8/8/8/8/1p6/7K b - - 0 1", "b2b1q"),
        ("7k/8/8/8/8/8/8/7K w - - 0 1", "h1h2")
    ])
    func noNewFeature(_ fen: String, _ move: String) throws {
        #expect(try note(fen, move) == nil)
    }

    @Test func aRearPawnAndAnEnPassantVictimAreNotPassers() throws {
        let doubled = try Position(fen: "7k/8/8/8/P7/8/P7/7K w - - 0 1")
        #expect(doubled.passedPawn(at: 24))
        #expect(!doubled.passedPawn(at: 8))
        let ep = try Position(fen: "7k/8/8/8/2Pp4/8/8/7K b - c3 0 2")
        #expect(!ep.passedPawn(at: 26))
        let black = try Position(fen: "7k/8/8/2pP4/8/8/8/7K w - c6 0 2")
        #expect(!black.passedPawn(at: 34))
    }
}
