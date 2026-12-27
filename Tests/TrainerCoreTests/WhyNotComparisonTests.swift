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
        #expect(result.practiceReply == .alsoWorks)
        #expect(result.bestLine == ["e4d5", "g8f8"])
        #expect(result.playedLine == ["c4d5", "g8f8"])
    }

    @Test func mateFromARealPrefixNamesTheReplyAndExcludesEarlierMoves() throws {
        let line = try LabLine(initialFEN: Position().fen, prefix: ["f2f3", "e7e5"])
        let best = try trial(line, "e2e4 g8f6")
        let other = try trial(line, "g2g4 d8h4", score: "mate -1 wdl 0 0 1000")
        let result = try WhyNotComparison(line: line, best: best, played: other)
        #expect(result.text == "g4 allows Qh4#.")
        let mate = try #require(line.board.playing(other.move).parse("d8h4"))
        #expect(result.practiceReply == .checkmate(mate))
        #expect(result.playedLine == ["g2g4", "d8h4"])
        #expect(result.bestLine == ["e2e4", "g8f6"])
    }

    @Test func delayedRecaptureAtTheEndOfTheWindowCancelsTheClaim() throws {
        let line = try LabLine(start: Position(fen: "3r2k1/p5pp/8/8/8/8/P2N3P/6K1 w - - 0 1"))
        let best = try trial(line, "d2f3 g7g6 h2h3 a7a6 g1f1 g8f8 f1e1 f8e8")
        let other = try trial(line, "a2a3 d8d2 h2h3 g7g6 g1f1 g8f8 f1e1 f8e8", score: lost)
        // The king on e1 can immediately take back the rook on d2.
        let unresolved = try WhyNotComparison(line: line, best: best, played: other)
        #expect(unresolved.text == "Stockfish prefers Nf3. Step through both lines to see the difference.")
        let settled = try trial(line, "a2a3 d8d2 h2h3 g7g6 g1f1 g8f8 f1g1 f8e8", score: lost)
        let result = try WhyNotComparison(line: line, best: best, played: settled)
        #expect(result.text == "a3 comes out 3 points down. Nf3 comes out even.")
        let reply = try #require(line.board.playing(other.move).parse("d8d2"))
        #expect(result.practiceReply == .capture(reply))
        let quiet = try trial(line, "a2a3 a7a6", score: lost)
        let split = MixedTrial(move: other.move, early: quiet.early, late: settled.late)
        #expect(try WhyNotComparison(line: line, best: best, played: split).practiceReply == nil)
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
        #expect(result.practiceReply == nil)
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

    @Test func bothGainsAreShownWithoutCallingOnePawnTheMistake() throws {
        let line = try LabLine(start: Position(fen: "4r3/1pp2k2/p1n3p1/3pP3/1P6/2PP3P/P1B3K1/4Rr2 w - - 0 31"))
        let best = try trial(line, "e1f1 f7g7 d3d4 c6e7 f1f6 e8a8 g2f3 a6a5")
        let other = try trial(line, "g2f1 e8e5 e1e5 c6e5 f1e2 f7f6 c2a4 b7b5 a4d1 e5c6", score: lost)
        let result = try WhyNotComparison(line: line, best: best, played: other)
        #expect(result.text == "Kxf1 wins 4 points. Rxf1+ wins 5.")
        let facts = try #require(MoveExplanation(history: line, assessment: other.assessment(against: best)))
        #expect(!facts.materialEdge)
        #expect(facts.review?.contains("point") == false)
    }

    @Test func aDelayedRefundDoesNotProveAPieceLoss() throws {
        let line = try LabLine(start: Position(fen: "3r2k1/6pp/8/1N6/8/8/P2N4/6K1 w - - 0 1"))
        let best = try trial(line, "b5d4 g7g6")
        let other = try trial(line, "a2a3 d8d2 g1f1 g8f8 f1e1 f8e8 e1d2", score: lost)
        let facts = try #require(MoveExplanation(history: line, assessment: other.assessment(against: best)))
        #expect(facts.played?.material == nil)
        #expect(facts.review == nil)
        #expect(facts.comparison == "a3 allows Rxd2, which takes the knight.")
    }

    @Test func namedTacticTakesPriorityOverTheTotals() throws {
        let line = try LabLine(start: Position(fen: "1B3k2/4r1p1/1p5p/3p4/1P5P/6P1/PK6/8 w - - 0 37"))
        let best = try trial(line, "b8d6 f8f7 d6e7")
        let other = try trial(line, "b2c3 f8f7", score: lost)
        let result = try WhyNotComparison(line: line, best: best, played: other)
        #expect(result.text.contains("pin"))
    }

    // Short excerpts of paired local searches. Replay both lines through
    // the finished-game and comparison entry points on the identical board.
    @Test func namedLossesAndAnUnfinishedTrade() throws {
        func explain(_ fen: String, best: (String, String), tried: (String, String)) throws -> (review: String, compare: String) {
            let root = try Position(fen: fen)
            let line = try LabLine(start: root)
            func pair(_ pv: (String, String), score: String) throws -> MixedTrial {
                let early = try trial(line, pv.0, score: score), late = try trial(line, pv.1, score: score)
                return MixedTrial(move: early.move, early: early.early, late: late.late)
            }
            let top = try pair(best, score: "cp 400 wdl 1000 0 0")
            let other = try pair(tried, score: lost)
            let comparison = try WhyNotComparison(line: line, best: top, played: other)
            let pgn = """
            [SetUp "1"]
            [FEN "\(fen)"]

            \(root.san(other.move)) 1/2-1/2
            """
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let item = LibraryGame(game: game, side: root.turn, imported: .distantPast)
            var job = GameAnalysis(item)
            let row = ReviewedMove(assessment: other.assessment(against: top), engine: "Fixture", checked: .distantPast)
            try job.record(row, at: 0, in: item)
            try #require(GameReport(item: item, analysis: job).turningPoints == [0])
            let text = try #require(game.reviewExplanation(at: 0, analysis: job))
            #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            return (text, comparison.text)
        }
        let knight = try explain("1nNr2k1/3nq1pp/1p6/2b2p2/2P5/8/5PPP/3Q1R1K b - - 1 24",
            best: ("d8c8 f1e1 e7f6 h2h3 c8f8 d1f3 g7g6 f3d5 f8f7 d5e6 g6g5 e6f6",
                   "d8c8 f1e1 e7f7 h2h3 d7f6 f2f4 c8f8 e1e2"),
            tried: ("b8a6 c8e7 c5e7 d1d5 g8h8 f1e1 e7f8 d5f5 d7f6 f5b5 a6c5 b5b6 d8d4",
                    "b8a6 c8e7 c5e7 d1d5 g8h8 f1e1 e7f8 d5f5 d7f6 f5b5 a6c5 b5b6 d8d2"))
        #expect(knight.review == "Na6 allows Nxe7+, winning the queen for a knight. Rxc8 was better.")
        #expect(knight.compare == "Na6 comes out 6 points down. Rxc8 comes out 3 up.")

        let bishop = try explain("4r1k1/3R4/1p1p2pp/2b5/4pPP1/4B3/r6P/5RK1 w - - 3 37",
            best: ("e3c5 d6c5 f1d1 e8a8 d7d6 e4e3 d6g6 g8f8", "e3c5 d6c5 f1d1 e8f8 d1d6 f8f7 d6g6 g8h7"),
            tried: ("g1h1 c5e3 h2h4 a2f2 f1a1 e3f4 a1a7 f4e5 h1g1", "g1h1 c5e3 d7d6 a2d2 d6g6 g8f7 g6h6 e3d4 f1c1"))
        // In the second search White recovers all three points on d6, g6 and h6.
        #expect(bishop.review.hasPrefix("The better move, Bxc5, takes the bishop.") && !bishop.review.contains("Bxe3"))

        let pawn = try explain("r1b5/pp3kpp/8/2qp4/1n1Qn3/5P2/PP4PP/R1B1R1K1 w - - 1 16",
            best: ("e1e4 c5d4 e4d4 b4c2 d4f4 f7e7 a1b1 g7g5 f4a4", "e1e4 c5d4 e4d4 b4c2 d4f4 f7e7 a1b1 g7g5 f4a4"),
            tried: ("f3e4 c5d4 c1e3 d4d3 a1d1 d3b5 a2a3 f7g8 d1d4 b5e8", "f3e4 c5d4 c1e3 d4e5 a1d1 f7g8 e3h6 e5d6 e4d5 g7h6"))
        for text in [pawn.review, pawn.compare] {
            #expect(text.contains("Qxd4+") && text.contains("Rxd4"))
        }

        let premature = try explain("r4rk1/pp1q3p/5bn1/3PP3/1P1Q4/2R4P/P5BK/B4R2 b - - 0 32",
            best: ("f6e5 d4e5 g6e5 f1d1 d7d6 h2g1 a8d8 c3g3 e5g6", "f6e5 d4e5 g6e5 f1d1 d7d6 c3g3 e5g6 a1d4 d6b4"),
            tried: ("g6e5 c3g3 d7g7 f1f6 g7g3 h2g3 f8f6 d4e5 f6g6 g3h2 g6g2 h2g2 g8f8 e5g7",
                    "g6e5 c3g3 d7g7 f1f6 g7g3 h2g3 a8e8 f6f8 g8f8 d5d6 e8e6 g2d5 e6g6 g3h2 g6d6 d4e5"))
        // The agreed check alone doesn't establish a material loss or mate.
        #expect(premature.review == "Nxe5 takes the pawn, but taking with Bxe5+ was better.")
        for text in [premature.review, premature.compare] {
            #expect(!text.contains("3 points up") && !text.contains("wins 3"))
        }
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
        #expect(result.text == "Qxd5 wins 3 points. Bxd5 wins 9.")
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
