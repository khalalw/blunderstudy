import Testing
@testable import TrainerCore

struct ExplanationLineTests {
    @Test func replayRequiresACompleteLegalUCILine() throws {
        let start = Position()
        for bad in [[], ["e2e4", "e7e3"], ["e2e4", "e5"], ["e2e4", "e7e5 "],
                    Array(repeating: "e2e4", count: 4097)] {
            #expect(ExplanationLine(root: start, moves: bad) == nil)
        }
        let moves = ["e2e4", "e7e5", "g1f3"]
        let replay = try #require(ExplanationLine(root: start, moves: moves))
        #expect(replay.steps.map(\.move.uci) == moves)
        #expect(replay.steps.map(\.san) == ["e4", "e5", "Nf3"])
        #expect(replay.steps.map(\.position) == start.replay(moves)?.map(\.position))
        #expect(replay.steps.allSatisfy { $0.gain == nil && $0.target == nil })
    }

    @Test func materialIsRelativeToTheRootAfterTheRecapture() throws {
        for (fen, take, reply) in [
            ("7k/8/4p3/3p4/2Q5/8/7P/4K3 w - - 0 1", "c4d5", "e6d5"),
            ("4k3/7p/8/2q5/3P4/4P3/8/7K b - - 0 1", "c5d4", "e3d4")
        ] {
            let root = try Position(fen: fen)
            let short = try #require(ExplanationLine(root: root, moves: [take]))
            #expect(short.steps[0].change == 1)
            #expect(short.steps[0].gain == -8)
            #expect(short.settledChange == nil)
            let complete = try #require(ExplanationLine(root: root, moves: [take, reply]))
            #expect(complete.steps[1].recapture)
            #expect(complete.steps[1].gain == 9)
            #expect(complete.settledChange == -8)
        }
    }

    @Test func enPassantAndUnknownExchangeStayDistinct() throws {
        let root = try Position(fen: "3r3k/8/8/3pP3/8/8/7P/4K3 w - d6 0 2")
        let trade = try #require(ExplanationLine(root: root, moves: ["e5d6", "d8d6"]))
        #expect(trade.steps[0].target == 35)
        #expect(trade.steps[0].gain == 0)
        #expect(trade.steps[1].target == 43)
        #expect(trade.settledChange == 0)
        let crowded = try Position(fen: "8/7k/2N1n3/1N3n2/3R4/1N3n2/2N1n3/7K b - - 1 1")
        let capture = try #require(ExplanationLine(root: crowded, moves: ["e6d4"]))
        #expect(capture.steps[0].target == 27)
        #expect(capture.steps[0].gain == nil)
    }
}
