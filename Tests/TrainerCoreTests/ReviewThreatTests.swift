import Foundation
import Testing
@testable import TrainerCore

struct ReviewThreatTests {
    private let mateGame = "1.e4 e5 2.Bc4 a6 3.Qh5 Nf6 4.Qxf7# 1-0"

    private func item(_ pgn: String) throws -> LibraryGame {
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        return LibraryGame(game: game, side: .white, imported: .distantPast)
    }

    private func assessment(_ pv: String, best: String? = nil) throws -> Assessment {
        let played = try #require(SearchLine("info depth 18 score cp 7 wdl 24 959 17 pv \(pv)"))
        let top = try best.map { moves in
            try #require(SearchLine("info depth 18 score cp 37 wdl 70 920 10 pv \(moves)"))
        } ?? played
        let pair = Comparison(best: top, played: played, practiceTolerance: false)
        var result = pair.assessment(earlier: pair)
        result.witness = SearchWitness(discovery: top.root, best: top.moves, played: played.moves)
        result.scores = MatchedScores(earlyBest: top.expected, earlyPlayed: played.expected,
                                      best: top.expected, played: played.expected, agreed: true)
        let standing = ReviewStanding(pair)
        result.reviewEvidence = ReviewEvidence(early: standing, late: standing, playedWasBest: top.root == played.root)
        return result
    }

    private func review(_ result: Assessment, at ply: Int, in item: LibraryGame) throws -> GameAnalysis {
        var job = GameAnalysis(item)
        try job.record(ReviewedMove(assessment: result, engine: "Fixture", checked: .now), at: ply, in: item)
        return job
    }

    private func game(_ fen: String, _ line: String) throws -> Game {
        try item("""
        [SetUp "1"]
        [FEN "\(fen)"]

        \(line) 1/2-1/2
        """).game
    }

    @Test func aTargetThatCanWinTheAttackerIsNotAThreat() throws {
        for (exposed, safe, capture, flight, square) in [
            ("6k1/8/8/8/8/2P1q3/1P6/7K b - - 0 1", "6k1/8/8/8/8/2P1q3/1R6/7K b - - 0 1",
             "1...Qxc3 2.bxc3", "1...Qxc3 2.Rb3", "b2"),
            ("7k/1p6/2p1Q3/8/8/8/8/6K1 w - - 0 1", "7k/1r6/2p1Q3/8/8/8/8/6K1 w - - 0 1",
             "1.Qxc6 bxc6", "1.Qxc6 Rb6", "b7")
        ] {
            let bad = try game(exposed, capture)
            #expect(bad.reviewThreat(at: 0, analysis: nil) == nil)
            let good = try game(safe, flight)
            #expect(good.reviewThreat(at: 0, analysis: nil) == "Attacks the rook on \(square).")
        }
    }

    @Test func blockingACheckDoesNotCreateAnUnrelatedPawnAttack() throws {
        for (fen, unrelated, direct, target) in [
            ("1n2k3/2p5/8/1B6/8/8/1p6/2B4K b - - 0 1", "1...c6 2.Bf4", "1...c6 2.Ba4", "b5"),
            ("2b4k/1P6/8/8/1b6/8/2P5/1N2K3 w - - 0 1", "1.c3 Bf5", "1.c3 Ba5", "b4")
        ] {
            let blocked = try game(fen, unrelated)
            #expect(blocked.positions[0].inCheck)
            #expect(blocked.reviewThreat(at: 0, analysis: nil) == nil)
            let challenged = try game(fen, direct)
            #expect(challenged.reviewThreat(at: 0, analysis: nil) == "Attacks the bishop on \(target).")
        }
    }

    @Test func theBlockerMustNotHaveAnEvenTradeAgainstThePinningPiece() throws {
        func pin(_ fen: String, _ san: String) throws -> String? {
            let board = try Position(fen: fen)
            let move = try #require(board.parse(san))
            return MoveComment(before: board, move: move, after: board.playing(move)).pin
        }
        // Bxb5 axb5 and Bxb4 axb4 simply exchange bishops.
        #expect(try pin("4k3/8/2b5/8/P7/8/8/5BK1 w - - 0 1", "Bb5") == nil)
        #expect(try pin("5bk1/8/8/p7/8/2B5/8/4K3 b - - 0 1", "Bb4") == nil)
        // A different knight can exchange without giving the pinned knight a legal move.
        #expect(try pin("4k3/n7/2n5/8/P7/8/8/5BK1 w - - 0 1", "Bb5")?.contains("pins the knight on c6") == true)
        #expect(try pin("5bk1/8/8/p7/8/2N5/N7/4K3 b - - 0 1", "Bb4")?.contains("pins the knight on c3") == true)
        for (rear, piece) in [("r", "rook"), ("q", "queen"), ("k", "king")] {
            let king = rear == "k" ? "3" : "2k"
            let white = "4\(rear)\(king)/8/2n5/8/P7/8/8/5BK1 w - - 0 1"
            let black = "5bk1/8/8/p7/8/2N5/8/4\(rear.uppercased())\(king.uppercased()) b - - 0 1"
            #expect(try pin(white, "Bb5") == "Bb5 pins the knight on c6 to the \(piece) on e8.")
            #expect(try pin(black, "Bb4") == "Bb4 pins the knight on c3 to the \(piece) on e1.")
        }
    }

    @Test func mateThreatNamesAnAvailableDefenseEvenWhenTheOpponentMissedIt() throws {
        let entry = try item(mateGame)
        let result = try assessment("d1h5 d8e7 h5e2", best: "g1f3 d7d6")
        let job = try review(result, at: 4, in: entry)
        let text = try #require(entry.game.reviewThreat(at: 4, analysis: job))
        #expect(text.contains("Qh5") && text.contains("Qxf7#") && text.contains("Qe7"))
        #expect(!text.localizedCaseInsensitiveContains("only"))
        #expect(entry.game.reviewExplanation(at: 4, analysis: job)?.hasPrefix(text) == true)
        #expect(entry.game.quality(at: 4, analysis: job) == .good)
        #expect(job.results[4]?.assessment.grade == .sound)
    }

    @Test func onlyDefenseRequiresEveryOtherReplyToAllowMate() throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "7k/5n1p/5K2/8/8/P2P4/5Q2/8 w - - 0 1"]

        1.Qg1 Ng5 1-0
        """)
        let job = try review(assessment("f2g1 f7g5"), at: 0, in: entry)
        let text = try #require(entry.game.reviewThreat(at: 0, analysis: job))
        #expect(text.contains("Qg7#") && text.contains("only Ng5"))
        let neglect = try review(assessment("f2g1 h7h6"), at: 0, in: entry)
        #expect(entry.game.reviewThreat(at: 0, analysis: neglect) == nil)
    }

    @Test func blackInaccuracyKeepsItsMarkInAnOpponentReport() throws {
        let entry = try item("1.a3 e5 2.e4 Bc5 3.Nc3 Qh4 4.Nf3 Qxf2# 0-1")
        let played = try #require(SearchLine("info depth 18 score cp 7 wdl 24 959 17 pv d8h4 d1e2"))
        let top = try #require(SearchLine("info depth 18 score cp 80 wdl 270 730 0 pv g8f6"))
        let pair = Comparison(best: top, played: played, practiceTolerance: false)
        var result = pair.assessment(earlier: pair)
        result.witness = SearchWitness(discovery: top.root, best: top.moves, played: played.moves)
        result.scores = MatchedScores(earlyBest: top.expected, earlyPlayed: played.expected,
                                      best: top.expected, played: played.expected, agreed: true)
        let standing = ReviewStanding(pair)
        result.reviewEvidence = ReviewEvidence(early: standing, late: standing, playedWasBest: false)
        var job = GameAnalysis(entry)
        try job.recordReply(ReviewedMove(assessment: result, engine: "Fixture", checked: .now), at: 5, in: entry)
        let text = try #require(entry.game.reviewThreat(at: 5, analysis: job))
        #expect(text.contains("Qh4") && text.contains("Qxf2#") && text.contains("Qe2"))
        #expect(entry.game.quality(at: 5, analysis: job) == .inaccuracy)
        #expect(job.results.isEmpty)
    }

    @Test func missedMateAndPreexistingThreatsTakePriority() throws {
        let entry = try item("1.e4 e5 2.Bc4 a6 3.Qh5 Nf6 4.Nc3 Qe7 1/2-1/2")
        var result = try assessment("b1c3 d8e7", best: "h5f7")
        let preexisting = try review(result, at: 6, in: entry)
        #expect(entry.game.reviewThreat(at: 6, analysis: preexisting) == nil)
        result.mateOpportunity = ["h5f7"]
        let missed = try review(result, at: 6, in: entry)
        #expect(entry.game.reviewThreat(at: 6, analysis: missed) == nil)
    }

    @Test func theSamePositionWithADrawClaimDoesNotGetAThreatNote() throws {
        let entry = try item("1.e4 e5 2.Bc4 a6 3.Qh5 Qe7 4.Qd1 Qd8 5.Qh5 Qe7 6.Qd1 Qd8 7.Qh5 1/2-1/2")
        let result = try assessment("d1h5 d8e7", best: "g1f3")
        let first = try review(result, at: 4, in: entry)
        let repeated = try review(result, at: 12, in: entry)
        #expect(entry.game.reviewThreat(at: 4, analysis: first) != nil)
        #expect(entry.game.quality(at: 12, analysis: repeated) == .good)
        #expect(entry.game.reviewThreat(at: 12, analysis: repeated) == nil)
    }

    @Test func aForkCanBeDefusedByOpeningTheSquareToRecapture() throws {
        let entry = try item("1.e4 e5 2.Nf3 Nf6 3.Bc4 Nc6 4.Ng5 d5 5.exd5 Na5 1/2-1/2")
        let job = try review(assessment("f3g5 d7d5"), at: 6, in: entry)
        let text = try #require(entry.game.reviewThreat(at: 6, analysis: job))
        #expect(text.contains("Nxf7") && text.contains("queen") && text.contains("rook"))
        #expect(text.contains("d5") && text.contains("Kxf7"))
        let trap = try review(assessment("f3g5 d7d5 g5f7 e8f7"), at: 6, in: entry)
        #expect(entry.game.reviewThreat(at: 6, analysis: trap) == nil)
        // Without the bishop on c4 the king can take the knight from the outset.
        let unprotected = try item("1.e4 e5 2.Nf3 Nf6 3.Nc3 Nc6 4.Ng5 d5 1/2-1/2")
        let other = try review(assessment("f3g5 d7d5"), at: 6, in: unprotected)
        #expect(unprotected.game.reviewThreat(at: 6, analysis: other) == nil)
    }

    @Test func knightCaptureAndExcludedJumpHaveDifferentExplanations() throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "r3k3/pp3ppp/2p2n2/8/8/2N5/PP3PPP/2R3K1 w - - 0 1"]

        1.Nb5 cxb5 1/2-1/2
        """)
        let job = try review(assessment("c3b5 c6b5"), at: 0, in: entry)
        let game = entry.game
        #expect(game.reviewThreat(at: 0, analysis: job) ==
                "Nb5 threatens Nc7+, forking the king and the rook, but cxb5 prevents it.")
        let jump = try #require(game.positions[1].afterPass?.parse("Nc7+"))
        #expect(game.reviewThreat(at: 0, analysis: job, refuted: [jump]) == nil)
    }

    @Test func knightThreatNamesTheCheckingForkAndRookEscape() throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "r3k3/pp3ppp/5n2/8/8/2N5/PP3PPP/2R3K1 w - - 0 1"]

        1.Nb5 h6 2.Nc7+ Kd7 3.Nxa8 1-0
        """)
        let job = try review(assessment("c3b5 a8d8 b5a7"), at: 0, in: entry)
        let text = try #require(entry.game.reviewThreat(at: 0, analysis: job))
        #expect(text.contains("Nb5") && text.contains("Nc7+") && text.contains("Rd8"))
        #expect(text.localizedCaseInsensitiveContains("fork"))
        #expect(entry.game.quality(at: 0, analysis: job) == .best)
    }

    @Test func missingConflictingAndIllegalEvidenceStayOut() throws {
        let entry = try item(mateGame)
        var result = try assessment("d1h5 d8e7", best: "g1f3")
        result.witness = SearchWitness(discovery: "g1f3", best: ["g1f3"], played: ["d1h5", "d8f6"])
        let conflicting = try review(result, at: 4, in: entry)
        #expect(entry.game.reviewThreat(at: 4, analysis: conflicting) == nil)
        result.witness = nil
        result.scores = nil
        let missing = try review(result, at: 4, in: entry)
        #expect(entry.game.reviewThreat(at: 4, analysis: missing) == nil)
        result.scores = MatchedScores(earlyBest: 1060, earlyPlayed: 1007, best: 1060, played: 1007, agreed: false)
        let unmatched = try review(result, at: 4, in: entry)
        #expect(entry.game.reviewThreat(at: 4, analysis: unmatched) == nil)
        let illegal = try assessment("d1h5 d8d6", best: "g1f3")
        #expect(throws: EngineProbe.Failure.self) { try review(illegal, at: 4, in: entry) }
    }

    @Test func aDisputeHidesTheExplanation() throws {
        let entry = try item("1.e4 e5 2.Bc4 a6 3.Nc3 Bb4 4.Qh5 Nf6 5.Qxf7# 1-0")
        var result = try assessment("d1h5 d8e7", best: "g1f3")
        result.material = MaterialReview([18], .uncertain, "Knight on c3")
        var job = try review(result, at: 6, in: entry)
        #expect(entry.game.reviewThreat(at: 6, analysis: job) != nil)
        job.toggleDispute(6)
        #expect(job.disputed(6))
        #expect(entry.game.reviewThreat(at: 6, analysis: job) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realStockfishMateThreatSurvivesOfflineReplay() async throws {
        let file = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let entry = try item(mateGame)
        let decision = try #require(Decision(.game(entry.id, 4), library: [entry]))
        let result = try await EngineAnalysis.review(executable: URL(fileURLWithPath: file),
                                                     decision: decision, verify: {})
        let job = try review(result, at: 4, in: entry)
        let restored = try JSONDecoder().decode(GameAnalysis.self, from: JSONEncoder().encode(job))
        #expect(restored.validate(in: entry))
        let text = try #require(entry.game.reviewThreat(at: 4, analysis: restored))
        let defense = try #require(decision.position.replay(result.playedLine)?.dropFirst().first)
        #expect(restored.results[4]?.assessment.witness == result.witness)
        if let witness = result.witness {
            #expect(witness.played.starts(with: result.playedLine.prefix(2)))
            #expect(text.contains("Qxf7#") && text.contains(defense.san))
        } else {
            // Stockfish 19 can give Qh5 no historical grade. The board proves
            // the mate threat, but the later line alone cannot name a defense.
            #expect(!result.stable && result.trainingGrade == .sound)
            #expect(text == "Threatens mate with Qxf7#.")
        }
    }
}
