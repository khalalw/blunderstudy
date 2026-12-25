import Foundation
import Testing
@testable import TrainerCore

/// Fixed public positions and the two saved search budgets. No personal library or engine.
struct ExplanationAuditTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHECK_EXPLANATIONS"] == "1"))
    func publicExamples() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ReferencePuzzleStore(file: file, includeStarters: true)
        let rows = try await store.starterPuzzles().values.sorted {
            $0.puzzle.origins[0].label < $1.puzzle.origins[0].label
        }
        var reasons = 0, scoreOnly = 0, withReply = 0, blanks = 0
        var puzzles = 0, comparisons = 0
        var hits = [String: Int]()
        for index in stride(from: 0, to: 1900, by: 19) {
            let row = rows[index], puzzle = row.puzzle, board = puzzle.board
            let result = try #require(puzzle.proof.choices.last)
            let witness = try #require(result.witness)
            let scores = try #require(result.scores)
            let move = try #require(board.parse(result.playedLine[0]))
            let best = try #require(puzzle.solution)
            try #require(result.grade == .miss && scores.usable)
            let text = """
            [SetUp "1"]
            [FEN "\(board.fen)"]

            \(board.san(move)) 1/2-1/2
            """
            let game = try #require(PGN.parse(Data(text.utf8)).games.first)
            let item = LibraryGame(game: game, side: board.turn, imported: .distantPast)
            var job = GameAnalysis(item)
            try job.record(ReviewedMove(assessment: result, engine: puzzle.engine, checked: .distantPast), at: 0, in: item)
            let decision = try #require(Decision(.game(item.id, 0), library: [item]))
            let review = game.reviewExplanation(at: 0, analysis: job)
            let report = game.reviewNote(at: 0, analysis: job, inReport: true)
            let note = report?.includeNotes == true ? result.tacticalNotes(for: decision).first ?? result.exchangeLesson(for: decision)?.detail : nil
            let shift = result.reviewChange(mine: true)
            let facts = MoveExplanation(history: puzzle.line, assessment: result)
            let blank = [review, report?.text].contains { text in
                text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
            }
            #expect(!blank, "Counted mistake with no explanation at sample \(index)")
            if blank {
                blanks += 1
            } else if facts?.review != nil || facts?.played?.losesToCapture == true || note != nil {
                reasons += 1
            } else if let reply = result.reviewReply(at: board), reply.target == nil {
                // An agreed reply alone does not explain why the move failed.
                #expect(review?.contains(reply.san) == true)
                withReply += 1
            } else {
                #expect(review?.contains(board.san(best)) == true)
                scoreOnly += 1
            }
            if let facts {
                func hit(_ name: String, _ applies: Bool) {
                    if applies { hits[name, default: 0] += 1 }
                }
                hit("evaluation", shift != nil)
                hit("allows mate", facts.allowsMate)
                hit("misses mate", facts.missesMate)
                hit("material loss", (facts.played?.material ?? 0) < 0)
                hit("material gain", (facts.best.material ?? 0) > 0)
                hit("balances", facts.balances != nil)
                hit("hanging", facts.hanging)
                hit("opposition", facts.opposition != nil)
                hit("created", facts.created != nil)
                if let reason = facts.failure { hit(reason.rawValue, true) }
                if let shape = facts.shape { hit(shape.skill.rawValue, true) }
                for fact in facts.motifs { hit(fact.motif.rawValue, true) }
            }
            let idea = PracticeLesson.idea(for: puzzle, published: row.solution, at: 0, checked: nil)

            // The export retains expected scores and principal variations, not cp or raw WDL.
            // Simulate the miss verdict for Compare only. Never use these cp for a review.
            func search(_ moves: [String], _ score: Int, best: Bool) throws -> SearchLine {
                let wdl = "\(score / 2) \(score % 2) \(1000 - (score + 1) / 2)"
                return try #require(SearchLine("info depth 1 score cp \(best ? 400 : 0) wdl \(wdl) pv \(moves.joined(separator: " "))"))
            }
            let solution = try MixedTrial(move: best, early: search(witness.best, scores.earlyBest, best: true),
                                          late: search(result.bestLine, scores.best, best: true))
            let other = try MixedTrial(move: move, early: search(witness.played, scores.earlyPlayed, best: false),
                                       late: search(result.playedLine, scores.played, best: false))
            let compare = try WhyNotComparison(line: puzzle.line, best: solution, played: other).text
            if idea != nil { puzzles += 1 }
            if !compare.hasPrefix("Stockfish") { comparisons += 1 }
            print(["EXAMPLE", puzzle.origins[0].label, board.fen, board.san(move), board.san(best),
                   review ?? "-", note ?? "-", idea ?? "-", compare].joined(separator: "\t"))
        }
        print("Review per 100 — reasons", reasons, "score only", scoreOnly, "score and reply", withReply, "blank", blanks)
        print("Specific per 100 — puzzle", puzzles, "comparison", comparisons)
        for key in hits.keys.sorted() { print("DETECTOR", key, hits[key, default: 0]) }
    }
}
