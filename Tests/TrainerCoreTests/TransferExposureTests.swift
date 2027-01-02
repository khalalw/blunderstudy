import Foundation
import Testing
@testable import TrainerCore

struct TransferExposureTests {
    @Test func earlierFeedbackCannotStartANewDetectorBaseline() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let item = try InsightsTests().game("1.e4 e5 2.Qh5 Nf6 3.Nc3", id: 1, end: now.addingTimeInterval(-300_000))
        let fixture = MaterialTests()
        let trial = fixture.search(fixture.neglected, loss: true)
        let exercise = Exercise.game(item.id, 4)
        let pool = MaterialPool(item)
        let decision = try #require(Decision(exercise, library: [item]))
        let probe = MaterialProbe(position: decision.position, previous: decision.previous)
        let detection = probe.scoreAttack(probe.confirm(trial), played: trial, decision: decision)
        var review = trial.assessment
        review.material = .init(detection.targets, detection.outcome, detection.reason,
                                example: detection.example, detector: MaterialReview.previousVersion)
        var job = GameAnalysis(item)
        try job.record(.init(assessment: review, engine: "Fixture", checked: now), at: 4, in: item)
        #expect(MaterialHistory(items: [item], analyses: [item.id: job]).screened == 0)

        var practice = Practice()
        func submit(at date: Date) throws -> UUID {
            practice.start(items: [exercise], minutes: 10)
            practice.submit(decision.example, library: [item], now: date)
            let id = try #require(practice.answer?.id)
            var grade = trial.assessment
            grade.grade = .miss
            practice.record(grade, for: id, library: [item])
            return id
        }
        let original = try submit(at: now)
        practice.sawFeedback(original, games: [item], analyses: [item.id: job], now: now)
        #expect(practice.registrations == nil)
        practice.registrations = [.init(pool: pool, feedback: now, source: exercise,
            detector: MaterialReview.previousVersion, engine: "Fixture", baseline: [item.id], known: [item.id],
            attemptID: original, coverage: 0, method: 2)]
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        review.material = detection
        try job.record(.init(assessment: review, engine: "Fixture", checked: now), at: 4, in: item)
        practice.sawFeedback(original, games: [item], analyses: [item.id: job], now: now)
        #expect(!practice.hasBaseline(pool))
        #expect(TransferReport(games: [item], analyses: [item.id: job], practice: practice, pool: pool).feedback == nil)
        practice.finish()
        let later = now.addingTimeInterval(86400)
        let fresh = try submit(at: later)
        practice.sawFeedback(fresh, games: [item], analyses: [item.id: job], now: later)
        #expect(practice.registrations?.map(\.detector) == [MaterialReview.previousVersion, MaterialReview.version])
        #expect(TransferReport(games: [item], analyses: [item.id: job], practice: practice, pool: pool).feedback == later)
    }

    @Test func legacyDefenseTotalsCannotSupplyALaterComparison() throws {
        let feedback = Date(timeIntervalSince1970: 1_800_000_000)
        let fixture = InsightsTests()
        let source = try fixture.game("1.e4 e5 2.Qh5 Nf6 3.Nc3", id: 1, end: feedback.addingTimeInterval(-3_000))
        let matched = try fixture.game("1.e3 e5 2.Qh5 Nf6 3.Nc3", id: 2, end: feedback.addingTimeInterval(1_500))
        let changed = try fixture.game("1.e4 e5 2.a3 a6 3.Qh5 Nf6 4.Nc3", id: 3, end: feedback.addingTimeInterval(3_000))
        let material = MaterialTests()
        let trial = material.search(material.neglected, loss: true)
        var jobs = [String: GameAnalysis]()
        for item in [source, matched, changed] {
            let ply = item.game.moves.count - 1
            let decision = try #require(Decision(.game(item.id, ply), library: [item]))
            let probe = MaterialProbe(position: decision.position, previous: decision.previous)
            var result = trial.assessment
            result.material = probe.scoreAttack(probe.confirm(trial), played: trial, decision: decision)
            result.searchProfile = AnalysisProfile(.quick)
            result.comparisonBudgets = item.id == changed.id ? [120_000, 240_000] : [40_000, 120_000]
            var job = GameAnalysis(item)
            try job.record(.init(assessment: result, engine: "Fixture", checked: item.imported), at: ply, in: item)
            jobs[item.id] = job
        }
        var practice = Practice()
        practice.start(items: [.game(source.id, 4)], minutes: 10)
        practice.submit(source.game.moves[4], library: [source], now: feedback)
        let id = try #require(practice.answer?.id)
        practice.record(trial.assessment, for: id, library: [source])
        practice.sawFeedback(id, games: [source], analyses: jobs, now: feedback)
        func report() -> PeriodReport {
            PeriodReport(games: [source, matched, changed], analyses: jobs, practice: practice,
                         pool: MaterialPool(source), window: DateInterval(start: feedback, duration: 4_000),
                         now: feedback.addingTimeInterval(4_000))
        }
        let current = try #require(report().comparison)
        #expect(current.later.moment.item.id == matched.id && current.skill.graded == 1)
        practice.registrations?[0].method = nil
        let legacy = report()
        #expect(legacy.transfer.later.resolved == 2)
        #expect(legacy.later.isEmpty && legacy.comparison == nil)
    }

    @MainActor @Test func labViewsOnlyAffectNewRegistrationsAndSubsequentGames() throws {
        let feedback = Date(timeIntervalSince1970: 1_800_000_000)
        let games = InsightsTests()
        let source = try games.game("1.e4 e5 2.Qh5 Nf6 3.Nc3", id: 1, end: feedback.addingTimeInterval(-300_000))
        let later = try games.game("1.e3 e5 2.Qh5 Nf6 3.Nc3", id: 2, end: feedback.addingTimeInterval(1_500))
        let start = try #require(later.game.startedAt)
        let fixture = MaterialTests()
        let trial = fixture.search(fixture.neglected, loss: true)
        var jobs = [String: GameAnalysis]()
        for item in [source, later] {
            let probe = MaterialProbe(position: item.game.positions[4], previous: item.game.positions[3])
            let decision = try #require(Decision(.game(item.id, 4), library: [item]))
            var result = trial.assessment
            result.material = probe.scoreAttack(probe.confirm(trial), played: trial, decision: decision)
            var job = GameAnalysis(item)
            try job.record(.init(assessment: result, engine: "Fixture", checked: feedback), at: 4, in: item)
            jobs[item.id] = job
        }
        var practice = Practice()
        practice.start(items: [.game(source.id, 4)], minutes: 10)
        practice.submit(source.game.moves[4], library: [source], now: feedback)
        let id = try #require(practice.answer?.id)
        var grade = trial.assessment
        grade.grade = .miss
        practice.record(grade, for: id, library: [source])
        practice.sawFeedback(id, games: [source], analyses: jobs, now: feedback)
        #expect(practice.registrations?.first?.method == 2)
        let library = Library()
        library.useTemporaryLibrary()
        let board = later.game.positions[4]
        #expect(!board.needsTables)
        func report() -> TransferReport {
            TransferReport(games: [source, later], analyses: jobs, practice: practice,
                           pool: MaterialPool(source), now: feedback.addingTimeInterval(3_000))
        }
        #expect(report().later.resolved == 1)
        // A view during the game cannot make that game a repeat.
        try #require(library.sawLabBoard(board, source: .study("A"), screen: .study,
                                        ply: 0, now: start.addingTimeInterval(1)))
        practice.editLab { $0.views = library.lab.views }
        #expect(report().later.resolved == 1)
        // Receive the earlier event out of order and confirm it survives reload.
        try #require(library.sawLabBoard(board, source: .study("B"), screen: .study,
                                        ply: 0, now: start.addingTimeInterval(-1)))
        practice.editLab { $0.views = library.lab.views }
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        let data = report()
        #expect(data.includesLabViews && data.later.rows.isEmpty && data.later.repeats.map(\.item.id) == [later.id])
        #expect(data.before.resolved == 1 && data.trained == 1)
        for method in [1, nil] {
            practice.registrations?[0].method = method
            practice.sawFeedback(id, games: [source, later], analyses: jobs, now: feedback.addingTimeInterval(2_000))
            let old = report()
            #expect(!old.includesLabViews && old.feedback == feedback && old.later.resolved == 1)
            #expect(old.later.repeats.isEmpty && old.before.resolved == 1 && old.trained == 1)
        }
    }
}
