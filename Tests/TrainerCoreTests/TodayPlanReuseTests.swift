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

    private func plan(_ previous: TodayPlan? = nil, after seconds: Double = 0, engine: Bool = false,
                      studies: Bool = false, endings: Bool = false, linked: Set<String> = [],
                      range: ClosedRange<Int> = 1000...1600) async throws -> TodayPlan {
        try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: false, linked: linked,
            engineAvailable: engine, range: range, store: store, now: now.addingTimeInterval(seconds),
            includeEndgames: endings, includeStudies: studies, previous: previous))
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
                engineAvailable: false, range: 1000...1600, store: store, now: now, previous: first)
        }
        #expect(await cancelled.value == nil)
        let retry = try await plan(first)
        #expect(retry.daily?.seed == first.daily?.seed && library.practice.daily == nil)
    }

    @Test(arguments: [false, true])
    func reviewBecomesEligibleWhenFamilyHoldEnds(reserved: Bool) async throws {
        let game = try MixedDecisionTests().fixture("1.e4 e5 2.Nf3 Nc6 1-0")
        library.games = [game]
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
            engineAvailable: false, range: 1000...1600, store: store, now: now))
        #expect(held.expires == until)
        let fresh = try #require(await library.todayPlan(minutes: 45, unlimited: false, samples: true, linked: [],
            engineAvailable: false, range: 1000...1600, store: store, now: until, previous: held))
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
        #expect(due.daily?.first.slot.kind == .study)
        let off = try await plan(due, after: 10)
        #expect(off.due == 0 && off.daily?.first.slot.kind != .study)
    }

    @Test func newAnalysisAndDisputeChangeTheGradingPathForTheSameReview() async throws {
        let fixture = MixedDecisionTests()
        let game = try fixture.fixture(fixture.spanish)
        library.games = [game]
        let item = Exercise.game(game.id, 4)
        try #require(library.edit { $0.scheduleReview(item, days: 1, now: .distantPast) })
        let decision = try await plan()
        #expect(decision.daily?.first.slot.kind == .decision)
        library.checkpoint([try fixture.prepared(game)])
        let practical = try await plan(decision)
        #expect(practical.daily?.first.slot.kind == .practical)
        try #require(library.edit { $0.mixedDisputes = [item: now] })
        let disputed = try await plan(practical)
        #expect(disputed.daily?.first.slot.kind == .decision)
        #expect(disputed.due == 1 && disputed.daily?.first.exercise == item)
    }

    @Test func stockfishComingOnlineAddsAnEngineDependentEnding() async throws {
        let seed = LabExercise(source: .study("Fixture"), line: try LabLine(start:
            Position(fen: "4k3/pp6/8/8/4P3/8/P6P/4K3 w - - 0 1")), goal: .draw, evidence: "Fixture")
        let past = now.addingTimeInterval(-172800)
        try #require(library.edit { practice in
            practice.editLab {
                $0.schedule(seed, success: false, at: past, in: LabRun(seed: seed, selection: .fresh, now: past))
            }
        })
        let offline = try await plan(endings: true)
        #expect(offline.due == 0)
        let online = try await plan(offline, engine: true, endings: true)
        #expect(online.due == 1 && online.daily?.first.lab?.exercise == seed)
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
        #expect(stored.daily?.seed != first.daily?.seed)
        let refreshed = try await plan(stored)
        #expect(refreshed.daily?.seed != stored.daily?.seed)
        #expect(refreshed.revision == first.revision)
    }
}
