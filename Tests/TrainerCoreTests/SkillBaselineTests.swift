import Foundation
import Testing
@testable import TrainerCore

struct SkillBaselineTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func game(_ id: Int, clock: String = "600+5", age: Double = 4) throws -> LibraryGame {
        try InsightsTests().game("1.f3 e5 2.g4 Qh4#", id: id, side: .black, clock: clock, result: "0-1",
                                 end: now.addingTimeInterval(-age * 86400))
    }

    private func assessment(_ played: String = "d8h4", current: Bool = true) -> Assessment {
        let best = ["d8h4"]
        var value = Assessment(best: best[0], bestLine: best, playedLine: [played], verdict: "", detail: "",
            stable: true, grade: played == best[0] ? .sound : .miss, mateOpportunity: best,
            witness: SearchWitness(discovery: best[0], best: best, played: [played]))
        if current { value.material = MaterialReview([], .clear, "") }
        return value
    }

    private func job(_ game: LibraryGame, current: Bool = true) throws -> GameAnalysis {
        var job = GameAnalysis(game)
        try job.record(ReviewedMove(assessment: assessment(current: current), engine: "Fixture", checked: now),
                       at: 3, in: game)
        return job
    }

    private func attempt(_ game: LibraryGame, played: String = "d8h4", grade: Bool = true,
                         disclosed: Bool = false) throws -> Practice {
        var practice = Practice()
        practice.start(items: [.game(game.id, 3)], minutes: 5)
        practice.trackChanges(from: Practice(), games: [game], analyses: [:], now: now)
        let index = try #require(practice.currentObservation)
        let root = game.game.positions[3]
        practice.display(index, position: root, games: [game], now: now, rate: 0, draw: 99)
        if disclosed { practice.measurements?.disclose(root.practiceKey, at: now) }
        let before = practice
        let move = try #require(root.parse(played))
        try #require(practice.submit(move, library: [game], now: now) == true)
        if grade {
            let answer = try #require(practice.answer)
            if played != "d8h4" {
                let plan = try #require(PuzzlePlan(root: root, solution: assessment(played)))
                var run = PuzzleRun(plan: plan)
                _ = run.accept(move)
                practice.attempts[0].puzzle = PuzzleResult(run: run, plan: plan, root: root, retry: false)
            }
            practice.record(assessment(played), for: answer.id, library: [game])
        }
        practice.trackChanges(from: before, games: [game], analyses: [:], now: now)
        return practice
    }

    @Test func firstGradedDisplayLocksOverlappingSkillsAndTheMatchingPoolOnly() throws {
        let item = try game(1)
        let boundary = try game(2, age: 90)
        let otherClock = try game(3, clock: "600")
        let older = try game(4, age: 91)
        let later = try game(5, age: -1)
        let backfill = try game(6)
        let games = [item, boundary, otherClock, older, later,
                     LibraryGame(game: backfill.game, side: .black, imported: now.addingTimeInterval(1))]
        let jobs = [item.id: try job(item)]
        var practice = try attempt(item)
        let id = try #require(practice.answer?.id)
        #expect(practice.skillBaselines == nil)
        practice.sawSkillFeedback(id, games: games, analyses: jobs, now: now)
        let rows = try #require(practice.skillBaselines)
        #expect(rows.map(\.policy) == [1, 4])
        #expect(rows.map(\.skills) == [[.skill(.mate)], [.skill(.opening)]])
        for row in rows {
            #expect(row.pool == MaterialPool(item))
            #expect(row.games == [item.id, boundary.id])
            #expect(row.analyzed?.isEmpty == true)
            #expect(row.engine == "Fixture" && row.detector == MaterialReview.version)
        }
        #expect(practice.registrations == nil)
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        practice.sawSkillFeedback(id, games: games, analyses: jobs, now: now.addingTimeInterval(120))
        #expect(practice.skillBaselines == rows)
        #expect(practice.measurements?.records.first?.gradedFeedback == now)
        var skipped = [String: Int]()
        practice.isolateInvalid(in: games.indexed, skipped: &skipped)
        #expect(skipped.isEmpty)
        practice.removeGame(boundary.id)
        #expect(practice.skillBaselines?.map(\.games) == [[item.id], [item.id]])
        practice.removeGame(item.id)
        #expect(practice.skillBaselines?.isEmpty == true)
    }

    @Test func unresolvedLegacyDisputedAndHiddenResultsCannotStartTracking() throws {
        let item = try game(1)
        let jobs = [item.id: try job(item)]
        var practice = try attempt(item, grade: false)
        let id = try #require(practice.answer?.id)
        practice.sawSkillFeedback(id, games: [item], analyses: jobs, now: now)
        #expect(practice.skillBaselines == nil)
        practice.record(assessment(), for: id, library: [item])
        practice.sawSkillFeedback(id, games: [item], analyses: [item.id: try job(item, current: false)], now: now)
        #expect(practice.skillBaselines == nil)
        var old = practice
        old.measurements?.records[0].skillMethod = nil
        old.sawSkillFeedback(id, games: [item], analyses: jobs, now: now)
        #expect(old.skillBaselines == nil)
        var hinted = practice
        hinted.measurements?.mark(0, .hint, at: now)
        hinted.sawSkillFeedback(id, games: [item], analyses: jobs, now: now)
        #expect(hinted.skillBaselines == nil)
        practice.toggleFinding(.skill(.mate), at: .game(item.id, 3), now: now)
        practice.sawSkillFeedback(id, games: [item], analyses: jobs, now: now.addingTimeInterval(10))
        #expect(practice.skillBaselines?.first?.skills.contains(.skill(.mate)) == false)
        #expect(practice.skillBaselines?.first?.feedback == now.addingTimeInterval(10))
    }

    @Test func pausedFeedbackKeepsThePhaseRuleFromSelection() throws {
        let end = now.addingTimeInterval(-300_000)
        let early = try InsightsTests().game("1.e4 a5 2.Nf3" + InsightsTests.intoMiddlegame, id: 11, side: .black,
                                             result: "0-1", end: end)
        try checkPausedFeedback(early, ply: 19, legacy: .opening, originalReplay: .middle, current: .middle)

        // All minor pieces are gone, but both players still have a queen and two rooks.
        let heavy = try InsightsTests().game("""
        1.e4 e5 2.Nf3 Nc6 3.Bb5 Nf6 4.Bxc6 dxc6 5.Nxe5 Bd6 6.Nc4 Be6 7.Nxd6+ Qxd6
        8.Nc3 O-O 9.d3 Rad8 10.Bg5 h6 11.Bxf6 gxf6 12.Nd5 Bxd5 13.exd5 Qxd5 14.Qf3
        """, id: 12, end: end)
        try checkPausedFeedback(heavy, ply: 26, legacy: .middle, originalReplay: .end, current: .middle)
    }

    private func checkPausedFeedback(_ item: LibraryGame, ply: Int, legacy: Skill,
                                     originalReplay: Skill, current: Skill) throws {
        let move = item.game.moves[ply]
        var result = GameReportTests().move(played: move.uci, best: move.uci, before: 1000, after: 1000).assessment
        result.material = MaterialReview([], .clear, "")
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: now), at: ply, in: item)
        let jobs = [item.id: job]
        var practice = Practice()
        practice.start(items: [.game(item.id, ply)], minutes: 5)
        practice.trackChanges(from: Practice(), games: [item], analyses: jobs, now: now)
        let index = try #require(practice.currentObservation)
        #expect(practice.measurements?.records[index].skillMethod == 4)
        practice.display(index, position: item.game.positions[ply], games: [item], now: now, rate: 0, draw: 99)
        let displayed = practice
        try #require(practice.submit(move, library: [item], analyses: jobs, now: now) == true)
        practice.trackChanges(from: displayed, games: [item], analyses: jobs, now: now)
        let id = try #require(practice.answer?.id)
        for (method, phase) in [(1, legacy), (2, legacy), (3, originalReplay), (4, current)] {
            practice.measurements?.records[index].skillMethod = method
            var restored = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
            restored.sawSkillFeedback(id, games: [item], analyses: jobs, now: now)
            #expect(restored.measurements?.records[index].skills == [.skill(phase)])
            #expect(restored.skillBaselines?.map(\.policy) == [method >= 3 ? method : 1])
        }
    }

    @Test func phaseAndMaterialForkGetSeparateAnchorsWhilePreservingLegacyFeedback() throws {
        let item = try InsightsTests().game("1.e3 Nc6 2.Qf3 Nb4 3.h3 Nxc2+ 4.Ke2 Nxa1", id: 12, side: .black,
                                            result: "0-1", end: now.addingTimeInterval(-300_000))
        let exercise = Exercise.game(item.id, 5)
        let line = ["b4c2", "e1e2", "c2a1", "d2d3"]
        let result = Assessment(best: line[0], bestLine: line, playedLine: line, verdict: "", detail: "",
            stable: true, grade: .sound, material: MaterialReview([], .clear, ""),
            witness: SearchWitness(discovery: line[0], best: line, played: line), tacticalTrace: line)
        var job = GameAnalysis(item)
        try job.record(ReviewedMove(assessment: result, engine: "Fixture", checked: now), at: 5, in: item)
        let jobs = [item.id: job]
        func answer(_ practice: inout Practice) throws -> UUID {
            let previous = practice
            practice.finish()
            practice.start(items: [exercise], minutes: 5)
            practice.trackChanges(from: previous, games: [item], analyses: jobs, now: now)
            let i = try #require(practice.currentObservation)
            practice.display(i, position: item.game.positions[5], games: [item], now: now, rate: 0, draw: 99)
            let displayed = practice
            try #require(practice.submit(item.game.moves[5], library: [item], analyses: jobs, now: now) == true)
            practice.trackChanges(from: displayed, games: [item], analyses: jobs, now: now)
            return try #require(practice.answer?.id)
        }

        var practice = Practice()
        let first = try answer(&practice)
        var fresh = practice
        fresh.sawSkillFeedback(first, games: [item], analyses: jobs, now: now)
        #expect(fresh.skillBaselines?.map(\.policy) == [2, 4])
        #expect(fresh.skillBaselines?.map(\.skills) == [[.skill(.fork)], [.skill(.opening)]])

        practice.measurements?.records[0].skillMethod = 1
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        practice.sawSkillFeedback(first, games: [item], analyses: jobs, now: now)
        #expect(practice.measurements?.records[0].skills == [.skill(.opening)])
        #expect(practice.skillBaselines?.map(\.policy) == [1])

        // An older display could have frozen both skills in a single row.
        let legacy = SkillBaseline(pool: MaterialPool(item), skills: [.skill(.opening), .skill(.fork)],
            source: .personal(exercise, first), feedback: now, policy: 1, detector: MaterialReview.version,
            rules: ReviewedMove.rulesVersion, engine: "Fixture", profile: nil, budgets: nil, games: [item.id], analyzed: [])
        practice.measurements?.records[0].skills = legacy.skills
        practice.skillBaselines = [legacy]
        for delay in [1.0, 2.0] {
            let id = try answer(&practice)
            practice.sawSkillFeedback(id, games: [item], analyses: jobs, now: now.addingTimeInterval(delay))
        }
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        #expect(practice.isolateSkillBaselines(in: [item].indexed) == 0)
        let rows = try #require(practice.skillBaselines)
        #expect(rows.map(\.policy) == [1, 2, 4])
        #expect(rows.first == legacy)
        #expect(rows.dropFirst().map(\.skills) == [[.skill(.fork)], [.skill(.opening)]])
        #expect(rows.dropFirst().allSatisfy { $0.feedback == now.addingTimeInterval(1) })
    }

    @Test func onlyPreCommitRevealsDisqualifyFeedback() throws {
        let item = try game(1)
        let jobs = [item.id: try job(item)]
        for early in [true, false] {
            var practice = try attempt(item, disclosed: early)
            let id = try #require(practice.answer?.id)
            if !early { practice.measurements?.disclose(item.game.positions[3].practiceKey, at: now) }
            practice.sawSkillFeedback(id, games: [item], analyses: jobs, now: now)
            #expect((practice.skillBaselines == nil) == early)
        }
    }

    @Test func firstMissHeldOnBoardAndActualRetryAreDistinct() throws {
        let item = try game(1)
        var practice = try attempt(item, played: "b8c6")
        let id = try #require(practice.answer?.id)
        let jobs = [item.id: try job(item)]
        try #require(practice.active?.retry?.outcome == .missed)
        #expect(practice.measurements?.records[0].has(.retry) == false)
        let before = practice
        var automatic = before
        try #require(automatic.retryNow(id, library: [item], automatic: true) == true)
        automatic.trackChanges(from: before, games: [item], analyses: jobs, now: now)
        #expect(automatic.measurements?.records[0].has(.retry) == false)
        let ready = automatic
        let move = try #require(item.game.positions[3].parse("b8c6"))
        try #require(automatic.playRetry(move, attempt: id, expectedPly: 0, library: [item]) == true)
        automatic.trackChanges(from: ready, games: [item], analyses: jobs, now: now)
        #expect(automatic.measurements?.records[0].has(.retry) == true)
        practice.sawSkillFeedback(id, games: [item], analyses: jobs, now: now)
        #expect(practice.skillBaselines?.first?.skills.contains(.skill(.mate)) == true)
        var retried = before
        try #require(retried.retryNow(id, library: [item]) == true)
        retried.trackChanges(from: before, games: [item], analyses: jobs, now: now)
        #expect(retried.measurements?.records[0].has(.retry) == true)
        retried.sawSkillFeedback(id, games: [item], analyses: jobs, now: now)
        #expect(retried.skillBaselines == nil)
    }

    private func feedback(_ skill: ExampleSkill, hint: Bool = false, grade: Assessment.Grade? = .miss,
                          delay: Double = 0, rules: Int = ReviewedMove.rulesVersion) -> ExampleFeedback {
        ExampleFeedback(id: UUID(), exampleID: "example", board: Position().practiceKey, skill: skill,
                        submitted: now.addingTimeInterval(-1), feedback: now.addingTimeInterval(delay),
                        grade: grade, hint: hint, fromCSV: true, method: SkillBaseline.method,
                        detector: MaterialReview.version, rules: rules, engine: "Fixture", profile: nil, budgets: nil, exact: false)
    }

    @Test func everyUnfamiliarSkillIsScopedAndIndependentOfPersonalTransfer() throws {
        let a = try game(7), b = try game(8, clock: "300+5")
        let games = [a, b, try game(9, age: -1)]
        var practice = Practice()
        practice.sawExampleFeedback(feedback(.mate, hint: true), games: games, analyses: [:])
        practice.sawExampleFeedback(feedback(.mate, grade: nil), games: games, analyses: [:])
        practice.sawExampleFeedback(feedback(.mate, rules: 0), games: games, analyses: [:])
        #expect(practice.skillBaselines == nil)
        practice.sawExampleFeedback(feedback(.hanging), games: games, analyses: [:])
        #expect(practice.skillBaselines == nil) // Taking a loose piece is not a defensive decision.
        let tracked = ExampleSkill.allCases.filter { $0 != .hanging }
        for skill in tracked {
            let event = feedback(skill)
            practice.sawExampleFeedback(event, games: games, analyses: [:])
            practice.sawExampleFeedback(feedback(skill, grade: .sound), games: games, analyses: [:])
        }
        let rows = try #require(practice.skillBaselines)
        #expect(rows.count == tracked.count * 2)
        #expect(rows.allSatisfy { $0.source.unfamiliar && $0.games.count == 1 && $0.policy == 1 })
        #expect(rows.filter { $0.pool == MaterialPool(a) }.allSatisfy { $0.games == [a.id] })
        #expect(Set(rows.flatMap(\.skills)) == [.material, .skill(.mate), .skill(.fork), .skill(.pin), .skill(.skewer), .skill(.end)])
        #expect(practice.registrations == nil && practice.attempts.isEmpty)
    }

    @Test func collectionEndgameFeedbackKeepsSeparateLegacyAndReplayBaselines() throws {
        let board = try Position(fen: "3r2k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1")
        let origin = ReferenceOrigin(digest: String(repeating: "a", count: 64), row: 1, ply: 0, label: "Synthetic")
        let candidate = try ReferenceCandidate(line: LabLine(start: board), origin: origin, priority: 0)
        let choices = ["d1d8", "g1f1"].map { move in
            Assessment(best: "d1d8", bestLine: ["d1d8"], playedLine: [move], verdict: "Fixture", detail: "",
                       stable: true, grade: move == "d1d8" ? .sound : .miss,
                       witness: SearchWitness(discovery: "d1d8", best: ["d1d8"], played: [move]),
                       comparisonBudgets: MixedSearch.budgets)
        }
        let proof = MixedProof(kind: .tactic, choices: choices, exact: false, uniqueness: .engine(gap: 300, runner: ["g1f1"]))
        let puzzle = try #require(ReferencePuzzle(candidate: candidate, proof: proof, engine: "Fixture"))
        func event(_ skill: ExampleSkill, method: Int?, delay: Double) throws -> ExampleFeedback {
            let example = UnfamiliarExample(puzzle: puzzle, skills: [.mate, .endgame], attack: nil, rating: nil,
                                            game: nil, phaseMethod: method)
            try #require(example.valid)
            var visit = ExampleVisit(ExampleInvitation(id: UUID(), example: example, skill: skill))
            _ = try visit.answerCollection(example, move: puzzle.solution, result: nil, retry: false, now: now, context: nil)
            let displayed = visit.recordFeedback(for: example, at: now.addingTimeInterval(delay))
            return try #require(displayed)
        }
        let legacy = try event(.endgame, method: nil, delay: 4)
        let original = try event(.endgame, method: 3, delay: 3)
        let current = try event(.endgame, method: SkillBaseline.phaseMethod, delay: 3)
        let earlier = try event(.endgame, method: SkillBaseline.phaseMethod, delay: 2)
        let mate = try event(.mate, method: SkillBaseline.phaseMethod, delay: 1)
        #expect(legacy.method == 1 && original.method == 3 && current.method == 4 && mate.method == 1)
        let games = [try game(7)]
        var practice = Practice()
        practice.sawExampleFeedback(legacy, games: games, analyses: [:])
        practice.sawExampleFeedback(original, games: games, analyses: [:], recovered: true)
        practice.sawExampleFeedback(current, games: games, analyses: [:])
        practice.sawExampleFeedback(earlier, games: games, analyses: [:], recovered: true)
        practice.sawExampleFeedback(current, games: games, analyses: [:])
        let rows = try #require(practice.skillBaselines)
        #expect(rows.map(\.policy) == [1, 3, 4])
        #expect(rows.map(\.source) == [.unfamiliar(legacy.id), .unfamiliar(original.id), .unfamiliar(earlier.id)])
        #expect(rows.allSatisfy { $0.skills == [.skill(.end)] })
        #expect(rows.last?.analyzed == nil)
    }

    @MainActor @Test func interruptedHandoffReopensOnceAndRemovingSyncClearsPools() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("library.sqlite")
        let item = try InsightsTests().game("1.e4 e5 2.Nf3 Nc6", id: 7, end: now.addingTimeInterval(-300_000))
        let library = Library()
        let store = ReferencePuzzleStore(file: dir.appendingPathComponent("reference.sqlite"))
        await library.open(file: file)
        try library.merge([item], fromSync: true, analyze: false, state: SyncState())
        let event = feedback(.fork)
        try await library.registerExampleFeedback([feedback(.fork, delay: 10)], from: store)
        try await library.registerExampleFeedback([event], from: store, recovered: true)
        let anchor = try #require(library.practice.skillBaselines?.first)
        #expect(anchor.analyzed == nil && anchor.feedback == event.feedback)
        let imported = try #require(PGN.parse(item.game.raw).games.first)
        try library.merge([LibraryGame(game: imported, side: .white, imported: now.addingTimeInterval(100))],
                          fromSync: false, analyze: false, state: SyncState())
        let reloaded = Library()
        await reloaded.open(file: file)
        try #require(reloaded.ready && !reloaded.temporary && reloaded.problem == nil)
        #expect(reloaded.practice.skillBaselines == [anchor])
        let revision = reloaded.changeNumber
        try await reloaded.registerExampleFeedback([event], from: store, recovered: true)
        #expect(reloaded.changeNumber == revision)
        reloaded.removeSyncedData()
        #expect(reloaded.games.count == 1 && reloaded.practice.skillBaselines?.isEmpty == true)
    }
}
