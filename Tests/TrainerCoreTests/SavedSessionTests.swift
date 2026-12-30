import Testing
@testable import TrainerCore

struct SavedSessionTests {
    @Test func setRemainsSavedAfterItsLastPosition() throws {
        var practice = Practice()
        let exercise = Exercise.sample("sample-01")
        let move = try #require(Decision(exercise, library: [])?.example)
        practice.start(items: [exercise], minutes: 5)
        #expect(practice.hasSavedSession)
        let submitted = practice.submit(move, library: [])
        try #require(submitted)
        practice.advance()
        #expect(practice.active?.current == nil && practice.hasSavedSession)
        practice.finish()
        #expect(!practice.hasSavedSession)
    }

    @MainActor @Test func dailyBoundaryAndRecapBlockANewPlanUntilDismissed() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        try #require(library.startLab(try LabTests().sample()))
        #expect(library.hasPausedLab && !library.practice.hasSavedSession)

        let boundary = DailySession(minutes: 5, count: 1, samples: true, seed: 1)
        try #require(library.edit { $0.daily = boundary })
        #expect(await library.todayPlan(minutes: 5, unlimited: false, samples: true) == nil)
        try #require(library.advanceToday(boundary, seconds: 0, completed: false, finish: true))
        let recap = try #require(library.practice.daily)
        #expect(recap.finished && library.practice.hasSavedSession)
        #expect(await library.todayPlan(minutes: 5, unlimited: false, samples: true) == nil)
        try #require(library.endToday(recap))
        #expect(await library.todayPlan(minutes: 5, unlimited: false, samples: true) != nil)
        #expect(library.hasPausedLab)
    }
}
