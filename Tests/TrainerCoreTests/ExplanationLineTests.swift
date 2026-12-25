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

    @Test func checkExactlySixRepliesAgainstTheFirstSettledBalance() throws {
        let board = try Position(fen: "7k/pp5p/8/3n2n1/8/8/P6P/3R2K1 w - - 0 1")
        let six = ["d1d5", "a7a6", "a2a3", "b7b6", "a3a4", "a6a5", "d5g5"]
        let more = try #require(ExplanationLine(root: board, moves: six))
        #expect(more.firstTrade(played: false) == 3)
        #expect(more.firstTrade(played: true) == nil)
        let pawn = try Position(fen: "7k/pp5p/8/3n2p1/8/8/P6P/3R2K1 w - - 0 1")
        let one = try #require(ExplanationLine(root: pawn, moves: six))
        #expect(one.firstTrade(played: true) == 3)
        #expect(one.firstTrade(played: false) == 3)

        let counter = try Position(fen: "r5k1/7p/8/3n4/8/8/1N5P/3R2K1 w - - 0 1")
        let sooner = try #require(ExplanationLine(root: counter, moves: ["d1d5", "a8b8", "h2h3", "b8b2"]))
        #expect(sooner.firstTrade(played: true) == 3)
        #expect(sooner.firstTrade(played: false) == nil)
        let seven = ["d1d5", "h7h6", "h2h3", "g8f8", "g1f1", "a8b8", "f1e1", "b8b2"]
        let later = try #require(ExplanationLine(root: counter, moves: seven))
        #expect(later.settledChange == 0)
        #expect(later.firstTrade(played: false) == 3)
        #expect(later.firstTrade(played: true) == 3)
    }

    @Test func useTheSmallerSupportedGainOrLoss() {
        for sign in [1, -1] {
            #expect(VerifiedVariation.agreedAmount(sign * 4, sign * 3) == sign * 3)
            #expect(VerifiedVariation.agreedAmount(sign * 3, sign * 4) == sign * 3)
            #expect(VerifiedVariation.agreedAmount(sign, 0) == 0)
            #expect(VerifiedVariation.agreedAmount(sign * 3, sign * 5) == nil)
            #expect(VerifiedVariation.agreedAmount(nil, sign * 3) == nil)
        }
    }
}
