import Foundation
import Testing
@testable import TrainerCore

struct DailyPaceTests {
    @Test func dueChoicesUseSeparatePacesAndRefreshAtTheNextBoundary() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let games = try [InsightsTests().game("1.e4 e5 2.Nf3", id: 11),
                         InsightsTests().game("1.d4 d5 2.Nf3", id: 12)]
        let personal = games.map { Exercise.game($0.id, 2) }
        let samples = Sample.all.prefix(2).map { Exercise.sample($0.id) }
        var practice = Practice()
        for item in personal + samples {
            practice.scheduleReview(item, days: 1, now: now.addingTimeInterval(-86400))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let resources = DailyResources(linked: [], engineAvailable: false, range: 1000...1600,
                                       settings: .init(), store: ReferencePuzzleStore(file: file))
        var session = DailySession(minutes: 15, count: 4, samples: false, seed: 42)
        session.referencesUnavailable = true
        practice.dailyCosts = [.sample: [50, 60, 70]]
        for expected in [100.0, 80.0] {
            let planner = DailyPlanner(practice: practice, games: games, analyses: [:], resources: resources,
                                       now: now, session: session)
            let choices = await planner.choices()
            let due = choices.filter(\.slot.due)
            #expect(Set(due.compactMap(\.exercise)) == Set(personal + samples))
            #expect(due.filter { $0.slot.kind == .decision }.map(\.seconds) == [expected, expected])
            #expect(due.filter { $0.slot.kind == .sample }.map(\.seconds) == [60, 60])
            practice.dailyCosts?[.decision] = [70, 90, 80]
        }
    }
}
