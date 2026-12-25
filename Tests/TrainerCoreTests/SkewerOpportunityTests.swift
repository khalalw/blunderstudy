import Foundation
import Testing
@testable import TrainerCore

struct SkewerOpportunityTests {
    private let diagram = "rk6/5ppp/1p2p3/3q4/8/P3P1P1/4QP1P/5BK1 w - - 0 1"
    private let win = ["f1g2", "d5c5", "g2a8", "b8a8"]

    private func example(_ pgn: String) throws -> LibraryGame {
        let text = """
        [Date "2026.08.09"]
        [White "Student"]
        [Black "Opponent"]
        [SetUp "1"]
        [FEN "\(diagram)"]

        \(pgn) 1-0
        """
        let game = try #require(PGN.parse(Data(text.utf8)).games.first)
        return LibraryGame(game: game, side: .white, imported: .now)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func stockfishReviewOfRelativeSkewer() async throws {
        let executable = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"]))
        let item = try example("1.Bg2 Qd6 2.Bxa8 Kxa8")
        let decision = try #require(Decision(.game(item.id, 0), library: [item]))
        let answer = try await EngineAnalysis.review(executable: executable, decision: decision, verify: {})
        var job = GameAnalysis(item)
        try job.record(.init(assessment: answer, engine: "Stockfish", checked: .now), at: 0, in: item)
        let rows = SkillReport.examples(item: item, ply: 0, analyses: [item.id: job])
        let tactic = try #require(rows[.skewer]?.tactic)
        #expect(tactic.started && tactic.converted)
        #expect(tactic.targets == "queen d5 → rook a8")
    }

    @Test func queenInFrontOfRookWinsTheExchange() throws {
        let history = try LabLine(start: Position(fen: diagram))
        let other = ["f1g2", "d5d6", "g2a8", "b8a8"]
        let proof = TacticalOpportunity.confirmed(.skewer, history: history, early: other, late: win)
        #expect(proof != nil)
        #expect(TacticalOpportunity.confirmed(.pin, history: history, early: other, late: win) == nil)
        for line in [Array(win.prefix(2)), ["f1g2", "d5g2", "g1g2"], ["f1g2", "d5c5", "h2h3"]] {
            try #require(history.board.replay(line) != nil)
            #expect(TacticalOpportunity.confirmed(.skewer, history: history, early: line, late: win) == nil)
            #expect(TacticalOpportunity.confirmed(.skewer, history: history, early: win, late: line) == nil)
        }
    }

    @Test func lowerValueTargetsRevealedRaysAndCastling() throws {
        let examples = [
            ("4n3/6pp/8/4k3/8/8/6PP/R6K w - - 0 1", ["a1e1", "e5d6", "e1e8"]),
            ("4q3/4k3/8/8/8/8/4B3/4R2K w - - 0 1", ["e2f3", "e7d6", "e1e8"]),
            ("5q2/5k2/8/8/8/8/8/4K2R w K - 0 1", ["e1g1", "f7e6", "f1f8"]),
            ("7k/8/4B3/8/8/4K3/8/7r b - - 0 1", ["h1e1", "e3d3", "e1e6"])
        ]
        for (fen, moves) in examples {
            let root = try Position(fen: fen)
            let opening = try #require(root.replay(moves)?.first)
            #expect(TacticalProbe(root, ply: 0).options[.skewer]?.contains(opening.move) == true)
            let history = try LabLine(start: root)
            #expect(TacticalOpportunity.confirmed(.skewer, history: history, early: moves, late: moves) != nil, "\(fen)")
        }
    }

    @Test func countercheckCanDelayTheRecaptureBeyondAShortLine() throws {
        let history = try LabLine(start: Position(fen: "4b3/8/8/4kq2/8/8/8/R6K w - - 0 1"))
        let line = ["a1e1", "e5d6", "e1e8", "f5h5", "h1g1", "h5e8"]
        try #require(history.board.replay(line) != nil)
        for length in 4...6 {
            let moves = Array(line.prefix(length))
            #expect(TacticalOpportunity.confirmed(.skewer, history: history, early: moves, late: moves) == nil)
        }
    }

    @Test func noCreditForPinnedAttackerDeadPositionOrDraw() throws {
        let examples = [
            // Be3 cannot threaten the queen until the rook volunteers to unpin it.
            ("4r2k/8/8/2r5/3q4/8/3B3P/4K3 w - - 0 1", ["d2e3", "d4f4", "h2h3", "e8d8", "e3c5"]),
            ("b7/8/8/3k4/8/8/8/5BK1 w - - 0 1", ["f1g2", "d5d6", "g2a8"]),
            ("4q3/6pp/8/4k3/8/8/6PP/R6K w - - 149 75", ["a1e1", "e5d6", "e1e8"])
        ]
        for (fen, moves) in examples {
            let history = try LabLine(start: Position(fen: fen))
            try #require(history.board.replay(moves) != nil, "\(fen)")
            #expect(TacticalOpportunity.confirmed(.skewer, history: history, early: moves, late: moves) == nil, "\(fen)")
        }
    }

    @Test func reportSeparatesRecommendationInitiationAndFollowThrough() throws {
        for (pgn, grade, started, gained, followUp) in [
            ("1.Bg2 Qc5 2.Bxa8 Kxa8", Assessment.Grade.sound, true, true, false),
            ("1.Bg2 h6 2.Bxd5", .sound, true, true, false),
            ("1.Bg2 Qc5 2.h3", .sound, true, false, true),
            ("1.Bg2", .sound, true, false, false),
            ("1.Bh3", .sound, false, false, false),
            ("1.h3", .miss, false, false, false)
        ] {
            let item = try example(pgn)
            let played = [item.game.moves[0].uci]
            let assessment = Assessment(best: win[0], bestLine: win, playedLine: played, verdict: "", detail: "",
                                        stable: true, grade: grade, witness: .init(discovery: win[0], best: win, played: played))
            var job = GameAnalysis(item)
            try job.record(.init(assessment: assessment, engine: "Fixture", checked: .now), at: 0, in: item)
            let jobs = [item.id: job]
            let row = try #require(SkillReport.examples(item: item, ply: 0, analyses: jobs)[.skewer])
            let tactic = try #require(row.tactic)
            #expect(row.grade == grade)
            let focus = ExampleFocus(games: [item], analyses: jobs, practice: Practice())
            #expect(focus.chances[.skewer] == 1)
            #expect(focus.misses[.skewer, default: 0] == (grade == .miss ? 1 : 0))
            #expect(tactic.targets == "queen d5 → rook a8")
            #expect(tactic.line == ["Bg2", "Qc5", "Bxa8", "Kxa8"])
            #expect(tactic.started == started && tactic.converted == gained, "\(pgn)")
            #expect(tactic.otherFollowUp == (followUp ? "Bxa8" : nil))
            var practice = Practice()
            practice.toggleFinding(.skill(.skewer), at: row.id)
            let report = SkillReport(items: [item], analyses: jobs, practice: practice)
            #expect(report.groups.first { $0.id == .skewer }?.examples.isEmpty == true)
        }
    }
}

extension SkewerOpportunityTests {
    @Test func freshReferenceLabelsNeedProofButCachedExamplesStillOpen() async throws {
        let root = try Position(fen: "4q3/6pp/8/4k3/8/8/6PP/R6K w - - 0 1")
        let origin = ReferenceOrigin(digest: String(repeating: "e", count: 64), row: 1, ply: 0, label: "Fixture")
        let candidate = ReferenceCandidate(line: try LabLine(start: root), origin: origin, priority: 0)
        let other = ["h2h3"]
        for line in [["a1e1"], ["a1e1", "e5d6", "e1e8"]] {
            let choices = [line, other].map { played in
                Assessment(best: line[0], bestLine: line, playedLine: played, verdict: "", detail: "",
                           stable: true, grade: line == played ? .sound : .miss,
                           witness: .init(discovery: line[0], best: line, played: played),
                           comparisonBudgets: MixedSearch.budgets)
            }
            let proof = MixedProof(kind: .tactic, choices: choices, exact: false,
                                   uniqueness: .engine(gap: 500, runner: other))
            let puzzle = try #require(ReferencePuzzle(candidate: candidate, proof: proof, engine: "Fixture"))
            let saved = UnfamiliarExample(puzzle: puzzle, skills: [.skewer], attack: nil, rating: nil, game: nil)
            let restored = try JSONDecoder().decode(UnfamiliarExample.self, from: JSONEncoder().encode(saved))
            #expect(restored.valid)
            let fresh = try await ExampleInput.collection(puzzle).verify(executable: URL(fileURLWithPath: "/unused"),
                                                                          worker: EngineWorker(), engine: "Fixture", check: {})
            #expect((fresh?.skills.contains(.skewer) == true) == (line.count == 3))
        }
    }

    @Test func personalSkillFilterKeepsOriginalPuzzleAndHonorsDisputes() throws {
        let item = try InsightsTests().game("1.e3 Nc6 2.Qf3 Nb4 3.h3 Nc6", id: 28, side: .black)
        let other = ["b4c6"]
        let id = Exercise.game(item.id, 5)
        for line in [["b4c2"], ["b4c2", "e1e2", "c2a1", "d2d3"]] {
            let answer = Assessment(best: line[0], bestLine: line, playedLine: other, verdict: "", detail: "",
                                    stable: true, grade: .miss, material: .init([], .clear, "Fixture"),
                                    witness: .init(discovery: line[0], best: line, played: other))
            var job = GameAnalysis(item)
            try job.record(.init(assessment: answer, engine: "Fixture", checked: .now), at: 5, in: item)
            let plan = try #require(PuzzlePlan(root: item.game.positions[5], solution: answer))
            let checks = plan.line.count == 1 ? [other] : [other, ["c2b4"]]
            try job.recordPuzzle(.unique(checks.map { .engine(gap: 450, runner: $0) }), at: 5, in: item)
            var practice = Practice()
            func ready(_ skill: ExampleSkill?) -> [Exercise] {
                PersonalPuzzles(games: [item], analyses: [item.id: job], practice: practice,
                                now: item.imported, skill: skill).items
            }
            #expect(ready(.fork) == (line.count > 1 ? [id] : []))
            practice.toggleFinding(.skill(.fork), at: id)
            #expect(ready(.fork).isEmpty)
            #expect(ready(nil) == [id])
        }
    }
}
