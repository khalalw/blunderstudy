import Testing
import Foundation
@testable import TrainerCore

struct MoveQualityTests {
    private let fen = "5r1k/6pp/4Q2N/8/8/q7/5PPP/6K1 w - - 0 1"
    private let line = ["e6g8", "f8g8", "h6f7"]

    private func example() throws -> LibraryGame {
        let pgn = Data("""
        [SetUp "1"]
        [FEN "\(fen)"]

        1.Qg8+ Rxg8 2.Nf7# 1-0
        """.utf8)
        return LibraryGame(game: try #require(PGN.parse(pgn).games.first), side: .white, imported: .now)
    }

    @Test func checkAndForcedMoveFollowTheBoard() throws {
        let game = try example().game
        #expect(game.positions.map(\.checkedKing) == [nil, 63, nil, 63])
        #expect(game.quality(at: 1, analysis: nil) == .forced)
        #expect(game.quality(at: -1, analysis: nil) == nil)
        #expect(game.quality(at: 2, analysis: nil) == nil)
        let black = try Position(fen: "6k1/8/8/8/8/8/4r3/4K3 w - - 0 1")
        #expect(black.checkedKing == 4)
    }

    @Test func sacrificeRequiresEvidenceBeyondAnExchange() throws {
        let root = try Position(fen: fen)
        #expect(root.showsSacrifice(line))
        #expect(!root.showsSacrifice(Array(line.prefix(2))))
        let trades = try Position(fen: "r5k1/5ppp/8/8/8/1q6/4R3/4R1K1 w - - 0 1")
        #expect(!trades.showsSacrifice(["e2e8", "a8e8", "e1e8"]))
    }

    private func repeatedLine(_ moves: [String]) -> Assessment {
        Assessment(best: moves[0], bestLine: moves, playedLine: moves, verdict: "", detail: "",
                   stable: true, grade: .sound,
                   witness: SearchWitness(discovery: moves[0], best: moves, played: moves))
    }

    @Test func repeatedLinesMatchIndependentReplayAtBothBudgets() throws {
        let board = Position()
        let main = ["g1f3", "g8f6", "b1c3", "b8c6"]
        let transposed = ["g1f3", "b8c6", "b1c3", "g8f6"]
        let otherRoot = ["b1c3", "g8f6", "g1f3", "b8c6"]
        let move = try #require(board.parse(main[0]))
        let final = try #require(board.replay(main)?.last?.position)
        #expect(board.replay(transposed)?.last?.position == final)
        #expect(board.replay(otherRoot)?.last?.position == final)

        // Change a different field each time, including a legal shared prefix
        // followed by an illegal move and a legal but overlong tactical trace.
        let cycle = main + ["f3g1", "f6g8", "c3b1", "c6b8"]
        var candidates: [[String]] = [transposed, otherRoot, ["g1f3", "e7e5"], []]
        for count in 1...cycle.count {
            let prefix = Array(cycle.prefix(count))
            candidates += [prefix, prefix + ["e2e5"]]
        }
        for candidate in candidates {
            for index in 0..<5 {
                var lines = Array(repeating: main, count: 5)
                lines[index] = candidate
                let result = Assessment(best: main[0], bestLine: lines[0], playedLine: lines[1],
                    verdict: "", detail: "", stable: true, grade: .sound,
                    witness: SearchWitness(discovery: main[0], best: lines[2], played: lines[3]),
                    tacticalTrace: lines[4])
                let expected = lines.prefix(4).allSatisfy { $0.first == move.uci }
                    && lines[4].count <= 7 && lines.allSatisfy { board.replay($0) != nil }
                #expect(Decision.validate(result, on: board, for: move) == expected, "Field \(index), \(candidate)")
            }
        }
        let illegal = repeatedLine(cycle + ["e2e5"])
        #expect(!Decision.validate(illegal, on: board, for: move))
    }

    @Test func identicalMovesStillRequireRightsAndPromotion() throws {
        for (pieces, rights, token) in [
            ("4k3/8/8/8/8/8/8/4K2R", "K -", "e1g1"),
            ("4k3/8/8/3pP3/8/8/8/4K3", "- d6", "e5d6")
        ] {
            let board = try Position(fen: "\(pieces) w \(rights) 0 2")
            let other = try Position(fen: "\(pieces) w - - 0 2")
            let move = try #require(board.parse(token))
            let result = repeatedLine([token])
            #expect(Decision.validate(result, on: board, for: move))
            #expect(!Decision.validate(result, on: other, for: move))
        }
        let board = try Position(fen: "4k3/P7/8/8/8/8/8/4K3 w - - 0 1")
        let queen = try #require(board.parse("a7a8q"))
        for token in ["a7a8q", "a7a8r", "a7a8b", "a7a8n"] {
            let move = try #require(board.parse(token))
            let result = repeatedLine([token])
            #expect(Decision.validate(result, on: board, for: move))
            #expect(Decision.validate(result, on: board, for: queen) == (move == queen))
        }
    }

    @Test func repeatedLinesDoNotProveOtherEvidence() throws {
        let board = try Position(fen: fen)
        let move = try #require(board.parse(line[0]))
        func valid(_ result: Assessment) -> Bool { Decision.validate(result, on: board, for: move) }
        var result = repeatedLine(line)
        result.mateOpportunity = line
        result.tacticalTrace = line
        result.comparison = MoveComparison(gap: 800, floor: 1800, otherLine: ["h2h3"], sacrifice: true)
        #expect(valid(result))
        result.grade = .miss
        #expect(!valid(result))
        result.grade = .sound
        result.comparison = MoveComparison(gap: 800, floor: 1800, otherLine: line, sacrifice: false)
        #expect(!valid(result))
        result.comparison = nil
        for witness in [
            SearchWitness(discovery: "h2h3", best: line, played: line),
            SearchWitness(discovery: line[0], best: ["h2h3"], played: line),
            SearchWitness(discovery: line[0], best: line, played: ["h2h3"])
        ] {
            result.witness = witness
            #expect(!valid(result))
        }
        result = repeatedLine([line[0]])
        #expect(valid(result))
        result.mateOpportunity = result.bestLine
        #expect(!valid(result))
        result.mateOpportunity = nil
        result.scores = MatchedScores(earlyBest: 2001, earlyPlayed: 0, best: 0, played: 0, agreed: true)
        #expect(!valid(result))
        result.scores = nil
        let contradictory = Data(#"{"best":{"mate":1,"centipawns":0},"played":{"centipawns":0}}"#.utf8)
        let standing = try JSONDecoder().decode(ReviewStanding.self, from: contradictory)
        result.reviewEvidence = ReviewEvidence(early: standing, late: standing, playedWasBest: true)
        #expect(!valid(result))
    }

    @Test func doNotOverstateSmallGapsOrUncertainMoves() throws {
        let root = try Position(fen: fen)
        var result = Assessment(best: line[0], bestLine: line, playedLine: line, verdict: "", detail: "",
                                stable: true, grade: .sound,
                                witness: SearchWitness(discovery: line[0], best: line, played: line))
        #expect(result.quality == .best)
        for (gap, expected) in [(119, MoveQuality.best), (120, .great), (200, .great), (201, .only)] {
            result.comparison = MoveComparison(gap: gap, floor: 1600, otherLine: ["h2h3"], sacrifice: false)
            #expect(result.quality == expected)
        }
        result.comparison = MoveComparison(gap: 800, floor: 1800, otherLine: ["h2h3"], sacrifice: true)
        #expect(result.quality == .brilliant && result.comparison?.valid(for: result, at: root) == true)
        result.comparison = MoveComparison(gap: 800, floor: 1800, otherLine: line, sacrifice: true)
        #expect(result.comparison?.valid(for: result, at: root) == false)
        result.comparison = MoveComparison(gap: 800, floor: 1800, otherLine: ["g1g8"], sacrifice: true)
        #expect(result.comparison?.valid(for: result, at: root) == false)
        var unclear = Assessment(best: line[0], bestLine: line, playedLine: ["h2h3"], verdict: "", detail: "", stable: false)
        #expect(unclear.quality == nil)
        unclear.comparison = MoveComparison(gap: 75, floor: 800, otherLine: [], sacrifice: false)
        #expect(unclear.quality == .inaccuracy && unclear.grade == nil)
        var bad = Assessment(best: line[0], bestLine: line, playedLine: ["h2h3"], verdict: "", detail: "",
                             stable: true, grade: .miss)
        for (gap, expected) in [(499, MoveQuality.mistake), (500, .blunder)] {
            bad.comparison = MoveComparison(gap: gap, floor: 600, otherLine: [], sacrifice: false)
            #expect(bad.quality == expected)
        }
    }

    @Test func reviewBandsUseLichessNeoThresholds() {
        for (loss, mark) in [(0.0, MoveQuality.excellent), (1.99, .excellent), (2, .good),
                             (5, .inaccuracy), (10, .mistake), (20, .blunder)] {
            #expect(ReviewStanding.lossClass(loss) == mark)
        }
    }

    @Test func reviewLabelsDistinguishSacrificesRecapturesAndMissedPunishment() throws {
        func evaluation(_ best: String, _ played: String) throws -> ReviewStanding {
            func line(_ score: String) throws -> SearchLine {
                try #require(SearchLine("info depth 12 score \(score) wdl 400 200 400 pv e2e4"))
            }
            return ReviewStanding(Comparison(best: try line(best), played: try line(played), practiceTolerance: false))
        }
        let best = try evaluation("cp 100", "cp 100")
        #expect(best.classify(top: true, edge: nil, offer: true, recapture: false, punishing: false) == .brilliant)
        #expect(best.classify(top: true, edge: 15, offer: false, recapture: false, punishing: false) == .great)
        #expect(best.classify(top: true, edge: 15, offer: false, recapture: true, punishing: false) == .best)
        let error = try evaluation("cp 250", "cp 0")
        #expect(error.classify(top: false, edge: nil, offer: false, recapture: false, punishing: false) == .blunder)
        #expect(error.classify(top: false, edge: nil, offer: false, recapture: false, punishing: true) == .missed)
        let mate = try evaluation("cp 250", "mate -2")
        #expect(mate.classify(top: false, edge: nil, offer: false, recapture: false, punishing: true) == .blunder)
        let slowMate = try evaluation("mate 2", "mate 6")
        #expect(slowMate.classify(top: false, edge: nil, offer: false, recapture: false, punishing: false) == .good)
    }

    @Test func listEvaluationUsesWhitesPerspectiveAndRequiresMatchedEvidence() throws {
        var result = Assessment(best: "e2e4", bestLine: [], playedLine: [], verdict: "", detail: "", stable: true)
        #expect(result.replayEvaluation(mover: .white) == nil)
        for (score, white, black) in [("cp 84", "+0.8", "-0.8"), ("cp -2", "0.0", "0.0"), ("mate -2", "−M2", "M2")] {
            let line = try #require(SearchLine("info depth 12 score \(score) wdl 500 200 300 pv e2e4"))
            let standing = ReviewStanding(Comparison(best: line, played: line, practiceTolerance: false))
            result.reviewEvidence = ReviewEvidence(early: standing, late: standing, playedWasBest: true)
            result.scores = nil
            #expect(result.replayEvaluation(mover: .black) == nil)
            result.scores = MatchedScores(earlyBest: 1200, earlyPlayed: 1200, best: 1200, played: 1200, agreed: true)
            #expect(result.replayEvaluation(mover: .white) == white)
            #expect(result.replayEvaluation(mover: .black) == black)
            let light = try #require(result.replayScore(mover: .white))
            let dark = try #require(result.replayScore(mover: .black))
            #expect(abs(light.fraction + dark.fraction - 1) < 0.000001)
            #expect(light.label == white && dark.label == black)
            if score == "mate -2" { #expect(light.fraction == 0 && dark.fraction == 1) }
            if score == "cp 84" { #expect(light.fraction > 0.5 && dark.fraction < 0.5) }
        }
    }

    @Test func completedGameCanRecognizeAnUnacceptedRookOffer() throws {
        for (san, expected) in [("Rd4", MoveQuality.brilliant), ("Rd5", .best)] {
            let pgn = Data("""
            [SetUp "1"]
            [FEN "7k/8/8/4p3/8/8/8/K2R4 w - - 0 1"]
            [Result "1-0"]

            1.\(san) 1-0
            """.utf8)
            let game = try #require(PGN.parse(pgn).games.first)
            let item = LibraryGame(game: game, side: .white, imported: .now)
            let uci = try #require(game.moves.first).uci
            let search = try #require(SearchLine("info depth 12 score cp 100 wdl 500 200 300 pv \(uci)"))
            let standing = ReviewStanding(Comparison(best: search, played: search, practiceTolerance: false))
            var result = Assessment(best: uci, bestLine: [uci], playedLine: [uci],
                                    verdict: "", detail: "", stable: true, grade: .sound)
            result.scores = MatchedScores(earlyBest: 1200, earlyPlayed: 1200, best: 1200, played: 1200, agreed: true)
            result.reviewEvidence = ReviewEvidence(early: standing, late: standing, playedWasBest: true)
            var job = GameAnalysis(item)
            try job.record(ReviewedMove(assessment: result, engine: "Fixture", checked: .now), at: 0, in: item)
            #expect(game.quality(at: 0, analysis: job) == expected)
            #expect(job.results[0]?.assessment.grade == .sound)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realStockfishSacrificeAndOfflineReplay() async throws {
        let file = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let item = try example()
        let decision = try #require(Decision(.game(item.id, 0), library: [item]))
        let result = try await EngineAnalysis.review(executable: URL(fileURLWithPath: file),
                                                      decision: decision, verify: {})
        #expect(result.quality == .brilliant)
        #expect(result.tacticalNotes(for: decision).first?.contains("Nf7#") == true)
        #expect(result.qualityExplanation(at: decision.position).contains("Nf7#"))
        let line = try #require(result.comparison?.otherLine)
        #expect(!line.isEmpty && decision.position.replay(line) != nil)
        var job = GameAnalysis(item)
        try job.record(ReviewedMove(assessment: result, engine: "Stockfish", checked: .now), at: 0, in: item)
        let restored = try JSONDecoder().decode(GameAnalysis.self, from: JSONEncoder().encode(job))
        #expect(restored.validate(in: item))
        // The review scale treats an already-forced mate as Best.
        #expect(item.game.quality(at: 0, analysis: restored) == .best)
        #expect(restored.results[0]?.assessment.grade == .sound)
        #expect(!restored.pending(in: item).contains(0))
    }
}
