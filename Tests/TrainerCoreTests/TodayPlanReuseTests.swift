import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct TodayPlanReuseTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let library = Library()
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let store: ReferencePuzzleStore

    init() {
        store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"))
        library.useTemporaryLibrary()
    }

    private func plan(_ previous: TodayPlan? = nil, after seconds: Double = 0,
                      studies: Bool = false, linked: Set<String> = [],
                      range: ClosedRange<Int> = 1000...1600) async throws -> TodayPlan {
        try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: false, linked: linked,
            range: range, store: store, now: now.addingTimeInterval(seconds),
            includeStudies: studies, previous: previous))
    }

    @Test func personalReadinessDoesNotDiscloseTheFirstDraw() async throws {
        let item = try MixedDecisionTests().fixture("1.e4 e5 2.Nf3 Nc6 1-0")
        library.games = [item]
        let review = Exercise.sample(Sample.all[0].id)
        try #require(library.edit { $0.scheduleReview(review, days: 1, now: .distantPast) })
        let waiting = try await plan()
        #expect(!waiting.personal && waiting.daily?.first.exercise == review)
        library.checkpoint([try confirmedPracticeAnalysis(item)])
        let ready = try #require(await library.todayPlan(minutes: 10, unlimited: true, samples: false,
            linked: [], range: 1000...1600, store: store, now: now, firstOnly: true))
        #expect(ready.personal && ready.count == 1 && ready.daily?.first.exercise == review)
        #expect(library.practice.attempts.isEmpty && library.practice.daily == nil)
    }

    @Test func nextReviewSkipsUncheckedDecisionsAndUntriedStudies() async throws {
        let game = try MixedDecisionTests().fixture("1.e4 e5 2.Nf3 Nc6 1-0")
        library.games = [game]
        let study = try Study.importing("1.d4 d5 *", metadata: LabMetadata(title: "Line"))
        let drill = try StudyDrill(study: study, item: nil, side: .white, start: [], lines: [study.mainLine])
        try #require(library.saveStudy(study))
        let sample = Exercise.sample(Sample.all[0].id)
        let decision = Exercise.game(game.id, 2)
        try #require(library.edit {
            $0.enroll(drill, at: now.addingTimeInterval(10))
            $0.scheduleReview(decision, days: 1, now: now)
            $0.scheduleReview(sample, days: 2, now: now)
        })
        func next() async -> Date? {
            await library.practice.nextTodayReview(games: library.gamesByID, analyses: library.analyses,
                linked: [], store: store, includeStudies: true, now: now)
        }
        #expect(await next() == now.addingTimeInterval(2 * 86400))
        library.checkpoint([try confirmedPracticeAnalysis(game)])
        #expect(await next() == now.addingTimeInterval(86400))
        #expect(library.practice.attempts.isEmpty && library.practice.daily == nil)
    }

    @Test func unchangedTickRenewsOnlyUntilTheNextDueReview() async throws {
        let exercise = Exercise.sample(Sample.all[0].id)
        let due = now.addingTimeInterval(91)
        try #require(library.edit { $0.scheduleReview(exercise, days: 1, now: due.addingTimeInterval(-86400)) })
        let first = try await plan()
        let seed = try #require(first.daily?.seed)
        #expect(first.due == 0 && first.expires == now.addingTimeInterval(60))
        let tick = try await plan(first, after: 60)
        #expect(tick.daily?.seed == seed && tick.expires == due)
        let start = try await plan(tick, after: 90)
        #expect(start.daily?.seed == seed && start.expires == due)
        let changed = try await plan(start, after: 91)
        #expect(changed.due == 1 && changed.daily?.first.exercise == exercise)
        let backwards = try await plan(changed, after: 90)
        #expect(backwards.due == 0 && backwards.expires == due)
        // Time may cross the deadline between resolving Return and installing the first turn.
        let preview = try #require(start.daily)
        try #require(await library.beginMixedToday(start, preview: preview, now: due))
        #expect(library.practice.active?.current == exercise)
    }

    @Test func cancellationRejectsReuseWithoutConsumingTheDraw() async throws {
        let first = try await plan()
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await library.todayPlan(minutes: 10, unlimited: false, samples: false, linked: [],
                range: 1000...1600, store: store, now: now, previous: first)
        }
        #expect(await cancelled.value == nil)
        let retry = try await plan(first)
        #expect(retry.daily?.seed == first.daily?.seed && library.practice.daily == nil)
    }

    @Test(arguments: [false, true])
    func reviewBecomesEligibleWhenFamilyHoldEnds(reserved: Bool) async throws {
        let game = try MixedDecisionTests().fixture("1.e4 e5 2.Nf3 Nc6 1-0")
        library.games = [game]
        library.checkpoint([try confirmedPracticeAnalysis(game)])
        let item = Exercise.game(game.id, 2)
        let boundary = now.addingTimeInterval(10)
        try #require(library.edit {
            $0.scheduleReview(item, days: 1, now: .distantPast)
            if reserved {
                $0.reservations = [item: boundary]
            } else {
                $0.attempts.append(Attempt(id: UUID(), exercise: .punish(game.id, 2),
                                           submitted: boundary.addingTimeInterval(-86400), uci: "b8c6", san: "Nc6"))
            }
        })
        let held = try await plan()
        #expect(held.due == 0 && held.expires == boundary)
        let available = try await plan(held, after: 10)
        #expect(available.due == 1 && available.daily?.first.exercise == item)
    }

    @Test func samplesRecheckTranspositionsWhenAHoldEnds() async throws {
        let fixture = MixedDecisionTests()
        let game = try fixture.fixture(fixture.spanish)
        library.games = [game]
        let until = now.addingTimeInterval(10)
        try #require(library.edit { $0.reservations = [.game(game.id, 12): until] })
        let held = try #require(await library.todayPlan(minutes: 45, unlimited: false, samples: true, linked: [],
            range: 1000...1600, store: store, now: now))
        #expect(held.expires == until)
        let fresh = try #require(await library.todayPlan(minutes: 45, unlimited: false, samples: true, linked: [],
            range: 1000...1600, store: store, now: until, previous: held))
        #expect(held.count == Sample.all.count - 1 && fresh.count == Sample.all.count)
    }

    @Test func studyDeadlineAndPreferenceBothAffectReuse() async throws {
        let study = try Study.importing("1. e4 e5 *", metadata: LabMetadata(title: "Line"))
        let drill = try StudyDrill(study: study, item: nil, side: .white, start: [], lines: [study.mainLine])
        try #require(library.saveStudy(study))
        try #require(library.edit { $0.enroll(drill, at: now.addingTimeInterval(10)) })
        let waiting = try await plan(studies: true)
        #expect(waiting.expires == now.addingTimeInterval(10))
        let due = try await plan(waiting, after: 10, studies: true)
        #expect(due.daily?.first.slot.kind == .study && !due.personal)
        let off = try await plan(due, after: 10)
        #expect(off.due == 0 && off.daily?.first.slot.kind != .study)
    }

    @Test func unlimitedFirstDrawSurvivesRefreshAndDoesNotLimitNext() async throws {
        let study = try Study.importing("1.e4 e5 2.Nf3 *", metadata: LabMetadata(title: "Line"))
        let drill = try StudyDrill(study: study, item: nil, side: .white, start: [], lines: [study.mainLine])
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill, now: now))
        let review = Exercise.sample(Sample.all[0].id)
        let due = now.addingTimeInterval(10)
        try #require(library.edit { $0.scheduleReview(review, days: 1, now: due.addingTimeInterval(-86400)) })

        func preview(firstOnly: Bool, previous: TodayPlan? = nil) async throws -> TodayPlan {
            try #require(await library.todayPlan(minutes: 10, unlimited: true, samples: false, linked: [],
                range: 1000...1600, store: store, now: now, includeStudies: true, firstOnly: firstOnly, previous: previous))
        }
        let first = try await preview(firstOnly: true)
        let full = try await preview(firstOnly: false, previous: first)
        let start = try await preview(firstOnly: true, previous: full)
        #expect(first.count == 1 && full.count == 2 && start.count == 1)
        #expect(start.daily?.first.slot.kind == .study && start.expires == due)

        // A review matures between pressing Return and installing the first position.
        try #require(await library.beginMixedToday(start, preview: #require(start.daily), now: due))
        let session = try #require(library.practice.daily)
        #expect(session.count == 1 && session.isScheduledReview && library.practice.active?.current == review)
        try #require(library.advanceToday(session, seconds: 1, completed: false, now: due))
        let next = try #require(library.practice.daily)
        try #require(try await library.nextToday(next, linked: [], range: 1000...1600, store: store,
                                                now: due, includeStudies: true))
        #expect(library.studyPrompt?.path == [] && library.practice.daily?.finished == false)
    }

    @Test func newAnalysisAndDisputeChangeTheGradingPathForTheSameReview() async throws {
        let fixture = MixedDecisionTests()
        let game = try fixture.fixture("1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 1-0")
        library.games = [game]
        let item = Exercise.game(game.id, 4)
        try #require(library.edit { $0.scheduleReview(item, days: 1, now: .distantPast) })
        let waiting = try await plan()
        #expect(waiting.due == 0 && waiting.daily?.first.slot.kind == .sample && !waiting.personal)
        #expect(library.practice.dueDate(item) != nil)
        var job = try confirmedPracticeAnalysis(game, at: 4)
        library.checkpoint([job])
        let decision = try await plan(waiting)
        #expect(decision.daily?.first.slot.kind == .decision && decision.personal)
        let mixed = try #require(try fixture.prepared(game).mixed?[4])
        try job.recordMixed(mixed, at: 4, in: game)
        library.checkpoint([job])
        let practical = try await plan(decision)
        #expect(practical.daily?.first.slot.kind == .practical)
        try #require(library.edit { $0.mixedDisputes = [item: now] })
        let disputed = try await plan(practical)
        #expect(disputed.daily?.first.slot.kind == .decision)
        #expect(disputed.due == 1 && disputed.daily?.first.exercise == item)
    }

    @Test func dueLabReviewStaysOutOfNewAndReusedPreviews() async throws {
        let seed = LabExercise(source: .study("Fixture"), line: try LabLine(start:
            Position(fen: "4k3/pp6/8/8/4P3/8/P6P/4K3 w - - 0 1")), goal: .draw, evidence: "Fixture")
        let past = now.addingTimeInterval(-172800)
        try #require(library.edit { practice in
            practice.editLab {
                $0.schedule(seed, success: false, at: past, in: LabRun(seed: seed, selection: .fresh, now: past))
            }
        })
        let initial = try await plan()
        let reused = try await plan(initial, after: 10)
        #expect(initial.due == 0 && reused.daily?.seed == initial.daily?.seed)
        #expect(reused.daily?.first.slot.kind == .sample)
        #expect(library.practice.dueLabReviews(in: [], at: now) == [seed])
    }

    @Test func referenceAvailabilityAndSettingsAreIndependentOfLibraryRevision() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try await plan()
        let adjusted = try await plan(first, range: 1100...1500)
        #expect(adjusted.daily?.resources.range == 1100...1500)
        let linked = try await plan(first, linked: ["collection"])
        #expect(linked.daily?.resources.linked == ["collection"])
        _ = try await store.load()
        let stored = try await plan(first)
        #expect(stored.daily?.seed == first.daily?.seed)
        #expect(stored.revision == first.revision)
    }

    @Test func bundledPuzzleReuseTracksVisitsAndImportedExamplesAcrossWindows() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("puzzles")
        let bundled = ReferencePuzzleStore(file: file, includeStarters: true)
        func draw(_ previous: TodayPlan? = nil, after seconds: Double = 0) async throws -> TodayPlan {
            try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: false, linked: [],
                range: 1000...1600, store: bundled,
                now: now.addingTimeInterval(seconds), previous: previous))
        }
        let original = try await draw()
        #expect(original.daily?.first.slot.kind == .reference && !original.personal)
        #expect(await !bundled.hasStorage)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let visit = try #require(try await bundled.invite(nil, focus: nil, excluding: history,
            source: .lichess, range: 1000...1600))
        try #require(try await bundled.playExample(visit, at: 0, move: nil, now: now) == .missed)
        let returning = try await draw(original)
        let seed = try #require(returning.daily?.seed)
        #expect(seed != original.daily?.seed)
        let full = try await bundled.exampleSummary(excluding: history)
        let snapshot = try await bundled.dailyChoices(excluding: history, range: 1000...1600, linked: [], now: now)
        #expect(full.available == snapshot.ready && snapshot.due.isEmpty)
        let tick = try await draw(returning, after: 60)
        let start = try await draw(tick, after: 61)
        #expect(tick.daily?.seed == seed && start.daily?.seed == seed)

        // A separate connection can spend novelty without changing the library.
        let rows = try await bundled.starterPuzzles()
        let row = try #require(rows.values.first { $0.id != visit.example.id })
        try #require(try await store.expose(row.puzzle.board))
        let changed = try await draw(start, after: 62)
        #expect(changed.daily?.seed != seed && changed.revision == original.revision)
        try await store.cache(row)
        let imported = try await draw(changed, after: 63)
        #expect(imported.daily?.seed != changed.daily?.seed)
        let refreshed = try await draw(imported, after: 64)
        #expect(refreshed.daily?.seed != imported.daily?.seed)
    }
}
