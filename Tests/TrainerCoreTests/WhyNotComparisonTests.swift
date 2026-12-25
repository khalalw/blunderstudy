import Foundation
import Testing
@testable import TrainerCore

struct WhyNotComparisonTests {
    private func trial(_ line: LabLine, _ pv: String, score: String = "cp 0 wdl 0 1000 0") throws -> MixedTrial {
        let search = try #require(SearchLine("info depth 20 score \(score) pv \(pv)"))
        let move = try #require(line.board.parse(search.root))
        return MixedTrial(move: move, early: search, late: search)
    }

    private let lost = "cp -380 wdl 0 0 1000"

    @Test func bothPawnsCanTakeAndTheOriginalSolutionStaysInItsLine() throws {
        let line = try LabLine(start: Position(fen: "6k1/7p/8/3r4/2P1P3/8/7P/6K1 w - - 0 1"))
        let best = try trial(line, "e4d5 g8f8")
        let other = try trial(line, "c4d5 g8f8", score: "cp 10 wdl 10 990 0")
        let result = try WhyNotComparison(line: line, best: best, played: other)
        #expect(result.text == "cxd5 also works.")
        #expect(result.bestLine == ["e4d5", "g8f8"])
        #expect(result.playedLine == ["c4d5", "g8f8"])
    }

    @Test func mateFromARealPrefixNamesTheReplyAndExcludesEarlierMoves() throws {
        let line = try LabLine(initialFEN: Position().fen, prefix: ["f2f3", "e7e5"])
        let best = try trial(line, "e2e4 g8f6")
        let other = try trial(line, "g2g4 d8h4", score: "mate -1 wdl 0 0 1000")
        let result = try WhyNotComparison(line: line, best: best, played: other)
        #expect(result.text == "g4 allows Qh4#.")
        #expect(result.playedLine == ["g2g4", "d8h4"])
        #expect(result.bestLine == ["e2e4", "g8f6"])
    }

    @Test func comparesBothBalancesAndRequiresEightPliesInBothSearches() throws {
        let line = try LabLine(start: Position(fen: "3r2k1/p5pp/8/8/8/8/P2N3P/6K1 w - - 0 1"))
        let best = try trial(line, "d2f3 g7g6 h2h3 a7a6 g1f1 g8f8 f1e1 f8e8")
        let other = try trial(line, "a2a3 d8d2 h2h3 g7g6 g1f1 g8f8 f1e1 f8e8", score: lost)
        // The king on e1 can immediately take back the rook on d2.
        let unresolved = try WhyNotComparison(line: line, best: best, played: other)
        #expect(unresolved.text == "Stockfish prefers Nf3. Step through both lines to see the difference.")
        let settled = try trial(line, "a2a3 d8d2 h2h3 g7g6 g1f1 g8f8 f1g1 f8e8", score: lost)
        let result = try WhyNotComparison(line: line, best: best, played: settled)
        #expect(result.text == "a3 comes out 3 points down. Nf3 comes out even.")
        let short = try trial(line, "a2a3 d8d2", score: lost)
        let disagreement = MixedTrial(move: other.move, early: short.early, late: other.late)
        let limited = try WhyNotComparison(line: line, best: best, played: disagreement)
        #expect(limited.text == "Stockfish prefers Nf3. Step through both lines to see the difference.")
    }

    @Test func recapturingTheQueenLeavesAnEvenTrade() throws {
        let line = try LabLine(start: Position(fen: "3q2k1/p5pp/8/8/8/8/P2Q3P/3R2K1 w - - 0 1"))
        let best = try trial(line, "d2e2 g7g6 h2h3 a7a6 a2a3 g8g7 e2f2 h7h6")
        let other = try trial(line, "a2a3 d8d2 d1d2 g7g6 h2h3 h7h6 g1f1 g8g7", score: lost)
        let result = try WhyNotComparison(line: line, best: best, played: other)
        #expect(result.text == "Stockfish prefers Qe2. Step through both lines to see the difference.")
    }

    @Test func noInventedReasonForAQuietDifferenceOrAnIllegalReply() throws {
        let line = try LabLine(start: Position())
        let best = try trial(line, "e2e4 e7e5 g1f3 b8c6 f1c4 f8c5 c2c3 g8f6")
        let other = try trial(line, "a2a3 e7e5 e2e3 d7d5 g1f3 b8c6 d2d3 g8f6", score: lost)
        let result = try WhyNotComparison(line: line, best: best, played: other)
        #expect(result.text == "Stockfish prefers e4. Step through both lines to see the difference.")
        let third = try trial(line, "d2d4 d7d5", score: "cp 180 wdl 700 300 0")
        let changed = try WhyNotComparison(line: line, best: best, played: other, trials: [best, other, third])
        #expect(changed.text == "Stockfish couldn’t confirm the solution. Step through both lines to compare.")
        for pv in ["a2a3", "a2a3 e7e3"] {
            let broken = try trial(line, pv, score: lost)
            #expect(throws: EngineProbe.Failure.invalidResponse) {
                try WhyNotComparison(line: line, best: best, played: broken)
            }
        }
    }

    @Test func underpromotionIsDistinctAndBothWinningMovesGetCredit() throws {
        let line = try LabLine(start: Position(fen: "6k1/1P5p/8/8/8/8/P6P/6K1 w - - 0 1"))
        let best = try trial(line, "b7b8q g8g7", score: "cp 900 wdl 1000 0 0")
        let other = try trial(line, "b7b8r g8g7", score: "cp 500 wdl 1000 0 0")
        let result = try WhyNotComparison(line: line, best: best, played: other)
        #expect(result.text == "b8=R+ also works.")
        #expect(result.playedLine.first == "b7b8r")
        #expect(result.bestLine.first == "b7b8q")
    }

    @Test func distinguishesImmediateCheckmateFromALongerMatingLine() throws {
        let line = try LabLine(start: Position(fen: "2r3k1/R7/8/8/8/8/1b3PPP/2R3K1 b - - 0 1"))
        let best = try trial(line, "c8c1", score: "mate 1 wdl 1000 0 0")
        let other = try trial(line, "b2c1 h2h3")
        let result = try WhyNotComparison(line: line, best: best, played: other)
        #expect(result.text == "Rxc1# is checkmate. Bxc1 isn't.")
    }

    @Test func mateLimitStartsAtTheQuestionAndRequiresActualCheckmate() throws {
        let line = try LabLine(initialFEN: Position().fen, prefix: ["a2a3", "a7a6"])
        let move = try trial(line, "g1f3 e7e5 e2e3 d7d5 f1e2 g8f6 e1g1 f8d6")
        let start = "e2e4 e7e5 f1c4 b8c6 d1h5 d7d6 h2h3"
        let nine = try trial(line, start + " g8f6 h5f7", score: "mate 5 wdl 1000 0 0")
        let eleven = try trial(line, start + " h7h6 b2b3 g8f6 h5f7", score: "mate 6 wdl 1000 0 0")
        let short = try trial(line, start + " g8f6", score: "mate 5 wdl 1000 0 0")
        let result = try WhyNotComparison(line: line, best: nine, played: move)
        #expect(result.text == "e4 leads to mate. Nf3 doesn't.")
        // A positive mate score can outlast the displayed continuation.
        let alsoMates = try trial(line, "g1f3 e7e5", score: "mate 8 wdl 1000 0 0")
        let split = MixedTrial(move: move.move, early: move.early, late: alsoMates.late)
        let unclear = try WhyNotComparison(line: line, best: nine, played: split)
        #expect(!unclear.text.contains("doesn't"))
        for other in [eleven, short] {
            let limited = try WhyNotComparison(line: line, best: other, played: move)
            #expect(limited.text == "Stockfish prefers e4. Step through both lines to see the difference.")
        }
    }

    @Test func differentMaterialAmountsDoNotSupportAConcreteTotal() throws {
        let line = try LabLine(start: Position(fen: "3r2k1/6pp/8/2p5/1p6/8/P2N3P/6K1 w - - 0 1"))
        let best = try trial(line, "d2f3 g7g6 h2h3 h7h6 g1g2 d8d5 g2h2 d5d4")
        // The short search gives up a pawn at ply four. The deeper one
        // loses a knight but takes a pawn back for just one ply, the fifth.
        let first = try trial(line, "a2a3 c5c4 h2h3 b4a3 d2f3 g7g6 g1f1 h7h6", score: lost)
        let last = try trial(line, "a2a3 d8d2 h2h3 g7g6 a3b4 c5b4 g1f1 d2b2", score: lost)
        let move = MixedTrial(move: first.move, early: first.early, late: last.late)
        let result = try WhyNotComparison(line: line, best: best, played: move)
        #expect(result.text == "Stockfish prefers Nf3. Step through both lines to see the difference.")

        let equal = try trial(line, "a2a3 c5c4 h2h3 c4c3 d2c4 c3c2 g1f1 h7h6", score: lost)
        let split = MixedTrial(move: first.move, early: equal.early, late: last.late)
        let unsupported = try WhyNotComparison(line: line, best: best, played: split)
        #expect(unsupported.text == "Stockfish prefers Nf3. Step through both lines to see the difference.")
    }

    @Test func gambitPawnRecoveredOnEighthPlyCancelsTheMaterialClaim() throws {
        let line = try LabLine(initialFEN: Position().fen, prefix: ["d2d4", "d7d5", "c2c4"])
        let best = try trial(line, "d5c4 e2e3 g8f6 g1f3 e7e6 b1c3 a7a6 f1c4")
        let declined = try trial(line, "e7e6 b1c3 g8f6 c1g5 f8e7 e2e3 e8g8 g1f3", score: lost)
        let result = try WhyNotComparison(line: line, best: best, played: declined)
        #expect(result.text == "Stockfish prefers dxc4. Step through both lines to see the difference.")
    }

    @Test func blackPromotionCountsThePawnReplacedAndUsesBlackPerspective() throws {
        let line = try LabLine(start: Position(fen: "6k1/7p/8/8/8/8/1p5P/6K1 b - - 0 1"))
        let best = try trial(line, "b2b1q g1f2 h7h5 h2h4 g8f8 f2g3 f8e7 g3f3")
        let start = "h7h5 h2h4 g8f7 g1g2 f7g6 g2f2 g6f6 f2e2"
        let pending = try trial(line, start, score: lost)
        let unresolved = try WhyNotComparison(line: line, best: best, played: pending)
        #expect(!unresolved.text.contains("comes out even"))
        // After the king blocks b1, the pawn no longer has an immediate promotion.
        let quiet = try trial(line, start + " f6e6 e2d2 e6d6 d2c2 d6e6 c2b1", score: lost)
        let result = try WhyNotComparison(line: line, best: best, played: quiet)
        #expect(result.text == "h5 comes out even. b1=Q+ comes out 8 points up.")
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realStockfishComparesCapturesFromAnUnbalancedPosition() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: path))
        defer { engine.disconnect() }
        let line = try LabLine(start: Position(fen: "4r1k1/3p2p1/pp2q2p/3b4/P7/1Q3BP1/5PP1/6K1 w - - 0 32"))
        let best = try #require(line.board.parse("f3d5"))
        let move = try #require(line.board.parse("b3d5"))
        let result = try await engine.whyNot(line, move: move, best: best)
        #expect(result.text == "Qxd5 comes out 3 points up. Bxd5 comes out 9 up.")
    }

    @MainActor @Test func disconnectedAndCancelledSearchesDoNotGiveAnswers() async throws {
        let engine = LocalEngine()
        let line = try LabLine(start: Position())
        let best = try #require(line.board.parse("e2e4"))
        let other = try #require(line.board.parse("d2d4"))
        await #expect(throws: EngineProbe.Failure.disconnected) {
            try await engine.whyNot(line, move: other, best: best)
        }
        let job = Task { @MainActor in try await engine.whyNot(line, move: other, best: best) }
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
    }

    /// Opt in with a new output file and a Stockfish binary. The inputs are
    /// public starter puzzles, never decisions from a player's library.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["WHY_NOT_EXAMPLES"] != nil))
    func whyNotStockfishExamples() async throws {
        let env = ProcessInfo.processInfo.environment
        let output = try #require(env["WHY_NOT_EXAMPLES"])
        let binary = try #require(env["STOCKFISH_PATH"])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let rows = try await ReferencePuzzleStore(file: file, includeStarters: true).starterPuzzles().values
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: binary))
        defer { engine.disconnect() }
        let cases = [("105Nu", "a3b4"), ("08O6I", "e6f6"), ("0eFOX", "b3c4"), ("9Lmpa", "d7e8q"),
                     ("0xg6V", "g2f1"), ("2ttQ6", "g7f6"), ("3Wft4", "c7d8"), ("0Ps4Q", "c1e1"),
                     ("2mti0", "e4c6"), ("0LZRD", "b1a2")]
        var tsv = ""
        for (id, uci) in cases {
            let puzzle = try #require(rows.first { $0.puzzle.origins.first?.label == "Lichess · \(id)" }?.puzzle)
            let board = puzzle.board
            let best = try #require(board.parse(puzzle.proof.best))
            let move = try #require(board.parse(uci))
            let result = try await engine.whyNot(puzzle.line, move: move, best: best)
            #expect(result.bestLine.first == best.uci && result.playedLine.first == move.uci)
            #expect(board.replay(result.bestLine) != nil && board.replay(result.playedLine) != nil)
            tsv += [id, board.fen, board.san(best), board.san(move), result.text].joined(separator: "\t") + "\n"
        }
        try Data(tsv.utf8).write(to: URL(fileURLWithPath: output), options: .withoutOverwriting)
    }
}
