import Testing
@testable import TrainerCore

struct ComparisonReplayTests {
    private let setup = "2r3k1/p5pp/6B1/8/4N3/8/P6P/6K1 w - - 0 1"
    private let fork = ["g6f7", "g8f7", "e4d6", "f7e6", "d6c8"]
    private let quiet = ["g7g6", "h2h3"]

    @Test func sacrificeSettlesBeforeAnUnrelatedPawnFalls() throws {
        let root = try Position(fen: setup)
        let line = fork + quiet + ["e6e5", "c8a7", "h7h6", "a2a3"]
        let pause = try #require(ComparisonReplay(position: root, line: line))
        #expect(pause.stop == 5 && pause.materialChange == 2 && pause.isExchange)
        #expect(root.replay(line)?.count == 11)
        let black = try #require(ComparisonReplay(position: root, line: line, from: 1))
        #expect(black.stop == 5 && black.materialChange == -2 && black.isExchange)
        let afterSacrifice = try #require(ComparisonReplay(position: root, line: line, from: 2))
        #expect(afterSacrifice.stop == 5 && afterSacrifice.materialChange == 5 && !afterSacrifice.isExchange)
    }

    @Test func prefixChangesTheBalanceButNotTheVisiblePly() throws {
        let root = try Position(fen: "2r3k1/p5pp/6B1/8/4N3/p7/7P/R5K1 w - - 0 1")
        let line = ["a1a3", "h7h6"] + fork + quiet
        let whole = try #require(ComparisonReplay(position: root, line: line))
        #expect(whole.stop == 7 && whole.materialChange == 3 && !whole.isExchange)
        let compared = try #require(ComparisonReplay(position: root, line: line, from: 2))
        #expect(compared.stop == 7 && compared.materialChange == 2 && compared.isExchange)
    }

    @Test func checkMustBeAnsweredBeforeThePause() throws {
        let root = try Position(fen: setup)
        let line = ["g6f7", "g8f7", "e4d6", "f7e7", "d6c8", "e7e6", "h2h3", "g7g6"]
        let pause = try #require(ComparisonReplay(position: root, line: line))
        #expect(pause.stop == 6 && pause.materialChange == 2 && pause.isExchange)
        #expect(ComparisonReplay(position: root, line: Array(line.dropLast())) == nil)
    }

    @Test func lossIsRelativeToTheComparingSide() throws {
        let root = try Position(fen: "3r2k1/p5pp/8/8/8/8/P2N3P/6K1 w - - 0 1")
        let line = ["a2a3", "d8d2", "h2h3", "g7g6", "g1f1"]
        let pause = try #require(ComparisonReplay(position: root, line: line))
        #expect(pause.stop == 2 && pause.materialChange == -3 && !pause.isExchange)
    }

    @Test func twoPointsAloneDoNotProveAnExchange() throws {
        let root = try Position(fen: "6k1/p5pp/8/8/8/pp6/7P/1R4K1 w - - 0 1")
        let line = ["b1b3", "g7g6", "b3a3", "h7h6", "h2h3"]
        let pawns = try #require(ComparisonReplay(position: root, line: line))
        #expect(pawns.stop == 3 && pawns.materialChange == 2 && !pawns.isExchange)
        let promotion = try Position(fen: "6k1/1P5p/8/8/8/8/P6P/6K1 w - - 0 1")
        let promoted = ["b7b8n", "h7h6", "a2a3", "g8g7"]
        let knight = try #require(ComparisonReplay(position: promotion, line: promoted))
        #expect(knight.stop == 1 && knight.materialChange == 2 && !knight.isExchange)
    }

    @Test func fullLineForUnresolvedOrReversedMaterial() throws {
        let recapture = "1rr3k1/p5pp/6B1/8/4N3/8/P6P/6K1 w - - 0 1"
        let counter = "2r3k1/p5pp/r5B1/8/B3N3/8/P6P/6K1 w - - 0 1"
        let reversal = "1r4k1/p4ppp/8/8/8/8/PP1n3P/3R2K1 w - - 0 1"
        let mate = "6k1/p4ppp/8/8/8/8/P2n3P/3R2K1 w - - 0 1"
        let cases = [
            (recapture, fork + quiet),
            (recapture, fork + ["b8c8", "h2h3", "g7g6", "a2a3"]),
            (counter, fork + quiet),
            (setup, fork + ["e6d7", "h2h3", "g7g6"]),
            (reversal, ["d1d2", "a7a6", "d2d3", "b8b2", "h2h3", "g7g6"]),
            (mate, ["d1d2", "a7a6", "a2a3", "a6a5", "d2d8"]),
            (mate, ["d1d2", "a7a6", "a2a3", "g7g6", "d2d8", "g8g7"])
        ]
        for (fen, line) in cases {
            let root = try Position(fen: fen)
            #expect(root.replay(line)?.count == line.count)
            #expect(ComparisonReplay(position: root, line: line) == nil)
        }
    }

    @Test func fullLineForQuietMinorOrIncompleteEvidence() throws {
        let opening = ["e2e4", "e7e5", "g1f3", "b8c6", "f1c4"]
        #expect(ComparisonReplay(position: Position(), line: opening) == nil)
        let pawn = try Position(fen: "6k1/p5pp/8/8/8/p7/1P5P/6K1 w - - 0 1")
        #expect(ComparisonReplay(position: pawn, line: ["b2a3", "g7g6", "h2h3", "a7a6"]) == nil)
        let root = try Position(fen: setup)
        #expect(ComparisonReplay(position: root, line: fork + ["g7g6"]) == nil)
        #expect(ComparisonReplay(position: root, line: fork + quiet + ["a1a8"]) == nil)
        for start in [-1, 5, 7, Int.max] {
            #expect(ComparisonReplay(position: root, line: fork + quiet, from: start) == nil)
        }
    }
}
