import Foundation
import Testing
@testable import TrainerCore

struct SkillMigrationTests {
    @MainActor @Test func schema19PreservesFeedbackWithoutBackfillingSkills() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Library.sqlite")
        let fixture = MaterialTests()
        let now = fixture.time
        let item = try InsightsTests().game("1.e4 e5 2.Qh5 Nf6 3.Nc3", id: 1, end: now.addingTimeInterval(-300_000))
        let exercise = Exercise.game(item.id, 4)
        var practice = Practice()
        practice.start(items: [exercise], minutes: 5)
        practice.trackChanges(from: Practice(), games: [item], analyses: [:], now: now)
        let index = try #require(practice.currentObservation)
        practice.display(index, position: item.game.positions[4], games: [item], now: now, rate: 0, draw: 99)
        let displayed = practice
        try #require(practice.submit(item.game.moves[4], library: [item], now: now) == true)
        let id = try #require(practice.answer?.id)
        var result = fixture.search(fixture.neglected, loss: true).assessment
        result.grade = .miss
        practice.record(result, for: id, library: [item])
        practice.trackChanges(from: displayed, games: [item], analyses: [:], now: now)
        practice.measurements?.mark(index, .feedback, at: now)
        practice.measurements?.records[index].skillMethod = nil
        practice.registrations = [.init(pool: MaterialPool(item), feedback: now, source: exercise,
            detector: 15, engine: "Fixture", baseline: [item.id], known: [item.id], attemptID: id,
            coverage: 0, method: 2)]
        let due = try #require(practice.dueDate(exercise))

        // Schema 19 already split the attempt and observation journals from the practice header.
        let old = try LocalStore(file: file)
        try old.save(adding: [item.record], practice: JSONEncoder().encode(practice), revision: 0)
        try Connection.transaction(path: file.path) { try $0.run("PRAGMA user_version = 19") }
        let original = try old.snapshot()

        let library = Library()
        await library.open(file: file)
        try #require(library.ready && !library.temporary && library.problem == nil)
        #expect(library.changeNumber == original.revision + 1)
        #expect(throws: StorageError.self) { try old.checkpoint([], revision: original.revision) }
        library.displayedSkillFeedback(id)
        #expect(library.practice.skillBaselines == nil)
        #expect(library.practice.answer?.id == id)
        #expect(library.practice.dueDate(exercise) == due)
        #expect(library.practice.measurements?.records == practice.measurements?.records)
        try #require(library.edit { $0.finish() })
        let reopened = try LocalStore(file: file).snapshot()
        #expect(reopened.practice?.skillBaselines == nil)
        #expect(reopened.practice?.registrations?.map(\.attemptID) == [id])
        #expect(reopened.practice?.attempts == practice.attempts)
        #expect(reopened.practice?.measurements?.records.first?.has(.feedback) == true)

        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-v20-") }
        try #require(backups.count == 1)
        try Connection.transaction(path: backups[0].path) { db in
            #expect(try db.number("PRAGMA user_version") == 19)
            let snapshot = try LocalStore.snapshot(db, recover: false)
            #expect(snapshot.revision == original.revision && snapshot.games == original.games)
            #expect(snapshot.rawPractice == original.rawPractice)
        }
    }
}
