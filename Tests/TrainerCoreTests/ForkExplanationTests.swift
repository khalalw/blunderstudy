import Foundation
import Testing
@testable import TrainerCore

struct ForkExplanationTests {
    private let start = "6k1/7p/8/1n1b4/8/1PP5/7P/6K1 b - - 0 1"
    private let early = "h7h6 c3c4 d5f3 c4b5"
    private let late = "h7h6 c3c4 b5a3 c4d5"

    @Test func differentDefensesConfirmTheSamePawnForkAcrossViews() throws {
        let game = try #require(PGN.parse(Data("""
        [SetUp "1"]
        [FEN "\(start)"]

        1...h6 1/2-1/2
        """.utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        let decision = try #require(Decision(.game(item.id, 0), library: [item]))
        let history = try decision.replayLine()
        func search(_ line: String, score: String = "cp -380 wdl 0 0 1000") throws -> SearchLine {
            try #require(SearchLine("info depth 16 score \(score) pv \(line)"))
        }
        let safe = try search("d5f3 h2h3", score: "cp 0 wdl 0 1000 0")
        let best = try MixedTrial(move: #require(history.board.parse(safe.root)), early: safe, late: safe)
        let played = try MixedTrial(move: game.moves[0], early: search(early), late: search(late))
        let result = played.assessment(against: best)
        let reason = "h6 allows c4, forking the knight on b5 and the bishop on d5."
        let text = "\(reason) Bf3 moves the bishop away first."
        #expect(try WhyNotComparison(line: history, best: best, played: played).text == text)

        var mate = result
        mate.puzzleFeedback = .allowsMate
        let priority = try #require(MoveExplanation(history: history, assessment: mate))
        #expect(priority.comparison == "h6 allows forced mate starting with c4.")
        #expect(priority.mistakeReason == "h6 allows forced mate starting with c4. Bf3 was better.")

        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .distantPast), at: 0, in: item)
        #expect(game.reviewExplanation(at: 0, analysis: job) == "\(reason) Bf3 was better.")
        let attempt = Attempt(id: UUID(), exercise: decision.exercise, submitted: .distantPast,
                              uci: "h7h6", san: "h6", assessment: result)
        #expect(PracticeLesson.idea(for: attempt, decision: decision, analyses: [:]) == text)
        #expect(PracticeLesson.idea(for: attempt, decision: decision, analyses: [:], showingSolution: true) == text)

        let origin = ReferenceOrigin(digest: String(repeating: "a", count: 64), row: 1, ply: 0, label: "Fixture")
        let candidate = ReferenceCandidate(line: history, origin: origin, priority: 0)
        let proof = MixedProof(kind: .defense, choices: [best.assessment(against: best), result], exact: false,
                               uniqueness: .engine(gap: 1000, runner: played.late.moves))
        let puzzle = try #require(ReferencePuzzle(candidate: candidate, proof: proof, engine: "Fixture"))
        #expect(PracticeLesson.revealedMiss(for: puzzle, published: safe.moves, at: 0,
                                            move: played.move, checked: result) == text)

        let board = game.positions[1]
        let push = try #require(board.parse("c3c4"))
        let after = board.playing(push)
        let take = try #require(after.parse("d5c4"))
        #expect(after.exchangeResult(take, minimum: 0) == .disproved)
        let idea = "c4 forks the knight on b5 and the bishop on d5."
        #expect(MoveComment(before: board, move: push, after: after).doubleAttack == idea)
        #expect(PracticeLesson.line(from: board, moves: Array(played.late.moves.dropFirst())) ==
                "\(idea) After Na3, cxd5 takes the bishop.")
    }

    private func facts(_ fen: String, _ best: String, _ played: String,
                       earlyBest: String? = nil, earlyPlayed: String? = nil) throws -> MoveExplanation {
        func moves(_ line: String) -> [String] { line.split(separator: " ").map(String.init) }
        let a = moves(best), b = moves(played)
        let witness = SearchWitness(discovery: a[0], best: moves(earlyBest ?? best), played: moves(earlyPlayed ?? played))
        let result = Assessment(best: a[0], bestLine: a, playedLine: b, verdict: "", detail: "",
                                stable: true, grade: .miss, witness: witness)
        let history = try LabLine(start: Position(fen: fen))
        return try #require(MoveExplanation(history: history, assessment: result))
    }

    @Test func bothSearchesMustShowTheReplyAndItsImmediatePayoffOnlyAfterTheMiss() throws {
        let best = "d5f3 h2h3"
        for line in ["h7h6 h2h3", "h7h6 c3c4", "h7h6 c3c4 b5a3 h2h3"] {
            #expect(try facts(start, best, late, earlyPlayed: line).allowedFork == nil)
        }
        #expect(try facts(start, best, late, earlyBest: "d5f3 c3c4").allowedFork == nil)
        #expect(try facts(start, "d5f3 c3c4", late).allowedFork == nil)
        #expect(try facts(start, "g8h8 h2h3", late).allowedFork?.escape == nil)
    }

    @Test func movingOnePieceCanStillLeaveTwoTargets() throws {
        let three = try facts("7k/8/6n1/8/6R1/3Q1R2/7P/K7 w - - 0 1",
                              "f3f1 h8g8", "h2h3 g6e5 d3d2 e5f3")
        let fork = try #require(three.allowedFork)
        #expect(fork.reason.contains("rook on f3"))
        #expect(fork.escape == nil)
    }

    @Test func unsafeForkOrUnprofitableTargetIsSilent() throws {
        let best = "f3f4 h8g8"
        for (fen, defense) in [
            ("7k/8/6n1/8/3P4/3B1R2/7P/K7 w - - 0 1", "d3c4"), // dxe5
            ("7k/8/5pn1/8/2N5/3B1R2/7P/K7 w - - 0 1", "d3b1"), // Nxe5 fxe5
            ("7k/8/6n1/8/8/3P1R2/7P/K7 w - - 0 1", "d3d4"), // pawn target
            ("7k/8/6n1/8/8/3B1R2/4P2P/K7 w - - 0 1", "d3c4") // exd3 trades evenly
        ] {
            let played = "h2h3 g6e5 \(defense) e5f3"
            let proof = try facts(fen, best, played)
            #expect(proof.allowedFork == nil)
            let tried = try #require(proof.played)
            let reply = try #require(tried.reply)
            #expect(MoveComment(before: tried.first.position, move: reply.move, after: reply.position).doubleAttack == nil)
        }
    }
}
