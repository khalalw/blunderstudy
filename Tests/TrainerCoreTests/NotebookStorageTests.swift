import Foundation
import Testing
@testable import TrainerCore

struct NotebookStorageTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("Library.sqlite") }
    private let raw = "\u{feff}[Event \"Chapter\"]\r\n\r\n1. e4 {Café} e5 *\r\n"

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MEASURE_HISTORY"] == "1"))
    func syntheticNotebookCheckpoints() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library()
        await library.open(file: file)
        try #require(library.edit { $0.start(items: [.sample(Sample.all[0].id)], minutes: 5) })
        func measure() throws {
            var samples = [Double]()
            for n in 1...21 {
                let start = ProcessInfo.processInfo.systemUptime
                let saved = library.edit { $0.active?.elapsed = Double(n) }
                samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                try #require(saved)
            }
            samples.sort()
            let bytes = try Connection.transaction(path: file.path) { try $0.number("SELECT length(record) FROM practice") }
            print("Synthetic notebook · \(library.practice.studies.count) studies · head \(bytes) bytes · save ms median \(samples[10]) p95 \(samples[19])")
        }
        try measure()
        let pgn = raw + String(repeating: " ", count: 65_536 - raw.utf8.count)
        let chapters = try (0..<256).map { try Study.importing(pgn, metadata: .init(title: "Chapter \($0)")) }
        try #require(library.edit { $0.notebook = chapters })
        try measure()
    }

    @Test(arguments: [14, 22]) func migratesInlineNotebookOnce(version: Int) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = try ThinkingTests().timed()
        var linked = try #require(Study(item: game, ply: 1, title: "Linked"))
        linked.note = "A different idea"
        linked.collection = "Plans"
        var practice = Practice()
        practice.notebook = [linked]
        if version == 22 {
            var chapter = try Study.importing(raw, metadata: .init(title: "Chapter"))
            chapter.exchange = nil
            chapter.go(["e2e4"])
            practice.notebook?.append(chapter)
        }
        let sample = Exercise.sample(Sample.all[0].id)
        practice.start(items: [sample], minutes: 5)
        try #require(practice.requestHint(for: sample, expectedPly: 0, library: [], analyses: [:]) == true)
        let expected = practice
        let old = try LocalStore(file: file)
        let bytes = try Connection.transaction(path: file.path) { db in
            try db.run("DROP TABLE studies")
            try db.run("INSERT INTO games VALUES (?, ?)", key: game.id, data: JSONEncoder().encode(game.record))
            if version < 15 {
                for table in PracticeHistory.Table.allCases { try db.run("DROP TABLE \(table.rawValue)") }
            } else {
                try db.run("INSERT INTO attempts(slot,record) VALUES (0,?)", data: JSONEncoder().encode(practice.attempts[0]))
                practice.attempts = []
                practice.historyLengths = [1, 0, 0]
            }
            let data = try JSONEncoder().encode(practice)
            try db.run("INSERT INTO practice VALUES (1,?)", data: data)
            try db.run("PRAGMA user_version = \(version)")
            return data
        }
        let store = try LocalStore(file: file)
        #expect(throws: StorageError.self) { try old.checkpoint([], revision: 0) }
        let restored = try #require(store.snapshot(recover: true).practice)
        #expect(restored.studies == expected.studies)
        #expect(restored.attempts == expected.attempts && restored.dueDate(sample) == expected.dueDate(sample))
        if version == 22 { #expect(restored.studies.last?.originalPGN(in: nil) == Data(raw.utf8)) }
        try Connection.transaction(path: file.path) { db in
            let data = try #require(try db.practiceData())
            let head = try JSONDecoder().decode(Practice.self, from: data)
            #expect(head.notebook == nil && head.historyLengths == [1, 0, 0, expected.studies.count])
            #expect(try db.number("SELECT count(*) FROM attempts") == 1)
            #expect(try db.number("SELECT count(*) FROM studies") == expected.studies.count)
        }
        let exported = try #require(store.read().practice)
        let copy = try LocalStore(file: folder.appendingPathComponent("Copy.sqlite"))
        try copy.save(adding: [game.record], practice: exported, revision: 0)
        let copied = try #require(copy.snapshot().practice)
        #expect(copied.studies == expected.studies)
        #expect(copied.attempts == expected.attempts)
        if version == 22 { #expect(copied.studies.last?.originalPGN(in: nil) == Data(raw.utf8)) }
        _ = try LocalStore(file: file)
        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-v\(version + 1)-") }
        try #require(backups.count == 1)
        try Connection.transaction(path: backups[0].path) { (db: Connection) throws -> Void in
            #expect(try db.number("PRAGMA user_version") == version)
            #expect(try db.practiceData() == bytes)
        }
    }

    @Test func schema24KeepsChapterAndPracticeHistoryAndRejectsStaleWriter() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try LocalStore(file: file)
        var practice = Practice()
        practice.notebook = [try Study.importing(raw, metadata: .init(title: "Chapter"))]
        let sample = Exercise.sample(Sample.all[0].id)
        practice.start(items: [sample], minutes: 5)
        try #require(practice.requestHint(for: sample, expectedPly: 0, library: [], analyses: [:]) == true)
        let due = try #require(practice.dueDate(sample))
        try old.save(practice: JSONEncoder().encode(practice), revision: 0)
        try Connection.transaction(path: file.path) { try $0.run("PRAGMA user_version = 24") }
        let before = try old.snapshot()

        let current = try LocalStore(file: file)
        #expect(throws: StorageError.self) { try old.checkpoint([], revision: before.revision) }
        let after = try current.snapshot()
        #expect(after.revision == before.revision + 1 && after.rawPractice == before.rawPractice)
        let restored = try #require(after.practice)
        #expect(restored.preparationResults == nil)
        #expect(restored.studies.first?.originalPGN(in: nil) == Data(raw.utf8))
        #expect(restored.attempts == practice.attempts && restored.dueDate(sample) == due)
        _ = try LocalStore(file: file)
        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-v25-") }
        try #require(backups.count == 1)
        try Connection.transaction(path: backups[0].path) { db in
            #expect(try db.number("PRAGMA user_version") == 24)
            let original = try LocalStore.snapshot(db, recover: false)
            #expect(original.revision == before.revision && original.rawPractice == before.rawPractice)
        }
    }

    @Test func failedHeadUpdateRollsBackNotebookSplit() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try LocalStore(file: file)
        var practice = Practice()
        practice.notebook = [try Study.importing(raw, metadata: .init(title: "Chapter"))]
        practice.historyLengths = [0, 0, 0]
        let saved = try JSONEncoder().encode(practice)
        try Connection.transaction(path: file.path) { db in
            try db.run("DROP TABLE studies")
            try db.run("INSERT INTO practice VALUES (1,?)", data: saved)
            try db.run("PRAGMA user_version = 22")
            try db.run("CREATE TRIGGER stop BEFORE INSERT ON practice BEGIN SELECT RAISE(ABORT,'test'); END")
        }
        #expect(throws: StorageError.self) { try LocalStore(file: file) }
        try Connection.transaction(path: file.path) { (db: Connection) throws -> Void in
            #expect(try db.number("PRAGMA user_version") == 22)
            #expect(try db.number("SELECT count(*) FROM sqlite_schema WHERE name='studies'") == 0)
            #expect(try db.practiceData() == saved)
        }
    }

    @MainActor @Test func onlyChangedChaptersAreWrittenAndCleanupKeepsThem() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library()
        await library.open(file: file)
        let chapters = try (0..<3).map { try Study.importing(raw, metadata: .init(title: "Chapter \($0)")) }
        _ = try library.importStudies(chapters, collection: "Book")
        try Connection.transaction(path: file.path) { db in
            try db.run("CREATE TABLE writes (slot INTEGER)")
            for event in ["INSERT", "UPDATE", "DELETE"] {
                let source = event == "DELETE" ? "OLD" : "NEW"
                try db.run("CREATE TRIGGER log_\(event) AFTER \(event) ON studies BEGIN INSERT INTO writes VALUES (\(source).slot); END")
            }
        }
        try #require(library.edit { $0.start(items: [.sample(Sample.all[0].id)], minutes: 5) })
        try #require(library.edit { $0.finish() })
        try #require(library.edit { $0.notebook?[1].note = "Edit" })
        try Connection.transaction(path: file.path) { db in
            #expect(try db.number("SELECT count(*) FROM writes") == 1)
            #expect(try db.number("SELECT slot FROM writes") == 1)
            for event in ["INSERT", "UPDATE", "DELETE"] { try db.run("DROP TRIGGER log_\(event)") }
            try db.run("DROP TABLE writes")
            try db.run("INSERT INTO attempts(slot, record) VALUES(1, X'00')")
        }
        try #require(library.edit { $0.removeStudy(chapters[0].id) })
        let store = try LocalStore(file: file)
        let before = try store.read().practice
        #expect(try HistoryCleanup.compact(file).before.journals.first?.inactiveRows == 1)
        #expect(try store.read().practice == before)
        let saved = try #require(store.snapshot().practice)
        #expect(saved.studies == library.practice.studies)
        #expect(saved.studies.first?.note == "Edit")
    }

    @MainActor @Test(arguments: ["one", "all", "gap", "extra", "missing head", "unreadable head"])
    func damagedNotebookNeedsBackupOrBlocksWrites(damage: String) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LocalStore(file: file)
        var practice = Practice()
        practice.notebook = try (0..<2).map { try Study.importing(raw, metadata: .init(title: "C\($0)")) }
        try store.save(practice: JSONEncoder().encode(practice), revision: 0)
        try Connection.transaction(path: file.path) { db in
            switch damage {
            case "one": try db.run("UPDATE studies SET record=X'ff' WHERE slot=0")
            case "all": try db.run("UPDATE studies SET record=X'ff'")
            case "gap": try db.run("DELETE FROM studies WHERE slot=0")
            case "extra": try db.run("UPDATE studies SET slot=2 WHERE slot=1")
            case "unreadable head": try db.run("UPDATE practice SET record=X'ff'")
            default: try db.run("DELETE FROM practice")
            }
        }
        #expect(throws: StorageError.self) { try store.read() }
        #expect(throws: StorageError.self) { try HistoryCleanup.compact(file) }
        let library = Library()
        await library.open(file: file)
        if damage == "one" {
            try #require(library.ready && library.problem?.contains("studies") == true)
            #expect(try store.snapshot().practice?.studies == [practice.studies[1]])
            let backup = try #require(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix("Before-recovery-") })
            try Connection.transaction(path: backup.path) { (db: Connection) throws -> Void in
                #expect(try db.number("SELECT count(*) FROM studies WHERE record=X'ff'") == 1)
            }
        } else {
            #expect(!library.ready && library.problem != nil)
            #expect(try store.snapshot(recover: true).revision == 1)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Library.sqlite"])
        }
    }
}
