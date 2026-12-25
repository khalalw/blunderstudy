import Foundation
import Testing
@testable import TrainerCore

struct StudyMigrationTests {
    @MainActor @Test func priorNotebookAndScheduleSurviveUpgradeAndStandaloneSave() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Library.sqlite")
        let item = try ThinkingTests().timed()
        let origin = Exercise.game(item.id, 1)
        var linked = try #require(Study(item: item, ply: 1, title: "Game study"))
        linked.note = "First idea"
        linked.collection = "Plans"
        var practice = Practice()
        practice.notebook = [linked]
        practice.scheduleReview(origin, days: 2)
        let due = try #require(practice.dueDate(origin))

        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(practice)) as? [String: Any])
        var studies = try #require(old["notebook"] as? [[String: Any]])
        studies[0].removeValue(forKey: "metadata")
        studies[0]["title"] = linked.title
        studies[0]["collection"] = linked.collection
        old["notebook"] = studies
        let oldHead = try JSONSerialization.data(withJSONObject: old)
        let store = try LocalStore(file: file)
        try store.save(adding: [item.record], practice: oldHead, revision: 0)
        try Connection.transaction(path: file.path) { try $0.run("PRAGMA user_version = 21") }
        let before = try store.snapshot()

        let library = Library()
        await library.open(file: file)
        try #require(library.ready && library.problem == nil)
        #expect(throws: StorageError.self) { try store.checkpoint([], revision: before.revision) }
        let diagram = try Study(position: item.game.positions[1], metadata: LabMetadata(title: "Other source"))
        try #require(library.saveStudy(diagram))
        let reopened = Library()
        await reopened.open(file: file)
        #expect(reopened.practice.studies.map(\.id) == [linked.id, diagram.id])
        let first = try #require(reopened.practice.studies.first)
        #expect(first.note == linked.note && first.collection == linked.collection && first.source == origin)
        #expect(reopened.practice.dueDate(origin) == due)
        #expect(reopened.games.first?.record == item.record)
        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-v22-") }
        try #require(backups.count == 1)
        try Connection.transaction(path: backups[0].path) { db in
            #expect(try db.number("PRAGMA user_version") == 21)
            let original = try LocalStore.snapshot(db, recover: false)
            #expect(original.rawPractice == before.rawPractice && original.revision == before.revision)
        }
    }
}
