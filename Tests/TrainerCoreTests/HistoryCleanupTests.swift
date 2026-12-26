import CSQLite
import Foundation
import Testing
@testable import TrainerCore

struct HistoryCleanupTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("Library.sqlite") }
    private func clean() { try? FileManager.default.removeItem(at: folder) }

    @MainActor @Test func appReloadsAfterCleanupAndAfterAStaleRevision() async throws {
        defer { clean() }
        let store = try LocalStore(file: file)
        let game = try ThinkingTests().timed()
        try store.save(adding: [game.record], practice: JSONEncoder().encode(Practice()), revision: 0)
        try Connection.transaction(path: file.path) { db in
            try db.run("INSERT INTO attempts(slot,record) VALUES(0,zeroblob(150000))")
        }
        let library = Library()
        await library.open(file: file)
        library.syncProgress = "Checking"
        await #expect(throws: StorageError.self) { try await library.compactHistory() }
        library.syncProgress = nil
        library.pending = ImportBatch(game: game.game, existing: [])
        await #expect(throws: StorageError.self) { try await library.compactHistory() }
        library.pending = nil
        let cancelled = Task { try await library.compactHistory() }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        let old = library.changeNumber
        try store.checkpoint([], revision: old)
        await #expect(throws: StorageError.self) { try await library.compactHistory() }
        #expect(library.canCompactHistory && library.changeNumber == old + 1)
        #expect(try HistoryCleanup.inspect(file).removable == 1)
        let result = try await library.compactHistory()
        let backup = try #require(result.backup)
        #expect(try HistoryCleanup.inspect(backup).removable == 1)
        #expect(result.after.removable == 0 && result.after.bytes < result.before.bytes)
        #expect(library.games.first?.game.raw == game.game.raw)
        #expect(library.ready && library.changeNumber == old + 2)
        #expect(library.edit { $0.finish() })
        #expect(try store.read().revision == old + 3)
    }

    @MainActor @Test func failedMaintenanceDoesNotRecreateOrRepairTheLibrary() async throws {
        defer { clean() }
        let library = Library()
        await library.open(file: file)
        let moved = folder.appendingPathComponent("moved.sqlite")
        try FileManager.default.moveItem(at: file, to: moved)
        await #expect(throws: StorageError.self) { try await library.compactHistory() }
        #expect(!library.ready && library.busy == nil && library.problem != nil)
        #expect(!library.edit { $0.finish() })
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.moveItem(at: moved, to: file)
        await library.open(file: file)
        #expect(library.canCompactHistory)
    }

    @MainActor @Test func cleanupCannotOverlapAQueuedCheckpoint() async throws {
        defer { clean() }
        let game = try ThinkingTests().timed()
        let store = try LocalStore(file: file)
        try store.save(adding: [game.record], practice: JSONEncoder().encode(Practice()), revision: 0)
        let library = Library()
        await library.open(file: file)
        // Hold SQLite's writer lock until the main actor observes the queued write.
        var handle: OpaquePointer?
        guard sqlite3_open(file.path, &handle) == SQLITE_OK, let handle else {
            Issue.record("Could not open the test library")
            return
        }
        defer { sqlite3_close(handle) }
        let db = Connection(handle: handle)
        try db.run("BEGIN IMMEDIATE")
        let (submitted, signal) = AsyncStream<Void>.makeStream()
        let checkpoint = Task {
            await library.checkpoint {
                signal.finish()
                return [GameAnalysis(game)]
            }
        }
        for await _ in submitted {}
        #expect(!library.canCompactHistory)
        await #expect(throws: StorageError.self) { try await library.compactHistory() }
        try db.run("ROLLBACK")
        #expect(await checkpoint.value)
        #expect(library.canCompactHistory)
    }

    @MainActor @Test func compactsWithoutChangingSessionSchedulesOrOrder() async throws {
        defer { clean() }
        let fixture = ThinkingTests()
        let game = try fixture.timed(), removed = try fixture.fixture.fixture("1.e4 e5 2.Nf3 Nc6 1-0")
        let retained = Exercise.game(game.id, 4), sample = Exercise.sample(Sample.all[0].id)
        let store = try LocalStore(file: file)
        var practice = Practice()
        practice.startThinking(mode: .recognition, clock: .original, games: [game], analyses: [:], now: fixture.fixture.now)
        let set = try #require(practice.active?.thinking)
        var draft = set.draft
        draft.decide(.think)
        let decision = try #require(Decision(retained, library: [game]))
        try #require(draft.enter("e5", for: decision, mode: set.mode) == true)
        practice.saveThinking(draft, for: retained, set: set.id, games: [game], commit: true)
        try #require(practice.thoughts.count == 1)
        practice.finish()
        let gone = Exercise.game(removed.id, 0)
        let board = try #require(Decision(gone, library: [removed]))
        practice.start(items: [gone], minutes: 5)
        try #require(practice.submit(board.example, library: [removed]) == true)
        practice.finish()
        practice.start(items: [sample], minutes: 5)
        try #require(practice.requestHint(for: sample, expectedPly: 0, library: [], analyses: [:]) == true)
        try #require(practice.schedule[sample]?.card != nil)
        var log = ObservationLog()
        for (key, position) in [(gone, board.position), (retained, decision.position)] {
            log.select(.exercise(key), session: UUID(), mode: .daily, position: position,
                       family: position.practiceKey, pool: nil, guided: false, retry: false, now: .now)
        }
        practice.measurements = log
        try store.save(adding: [game.record, removed.record], practice: JSONEncoder().encode(practice),
                       revision: 0, analyses: [GameAnalysis(game)])
        practice.removeGame(removed.id)
        practice.attempts[0].reflection = "Keep this correction"
        try store.save(removing: [removed.id], practice: JSONEncoder().encode(practice), revision: 1)
        let original = try store.read()
        let bytes = try Data(contentsOf: file)
        let preview = try HistoryCleanup.inspect(file)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(preview.journals.map(\.inactiveSlots) == [1, 1, 0])
        #expect(preview.journals.map(\.superseded) == [1, 1, 1])
        let result = try HistoryCleanup.compact(file)
        let backup = try #require(result.backup)
        #expect(try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? Int == 0o600)
        #expect(try HistoryCleanup.inspect(backup) == preview)
        #expect(result.before == preview && result.after.removable == 0)
        #expect(result.after.journals.map(\.live) == [1, 1, 1])
        let updated = try store.read()
        #expect(updated.practice == original.practice && updated.games == original.games)
        #expect(updated.sync == original.sync && updated.analyses.map(\.gameID) == [game.id])
        #expect(throws: StorageError.self) { try store.checkpoint([], revision: original.revision) }
        let library = Library()
        await library.open(file: file)
        #expect(library.ready && library.problem == nil && !library.temporary)
        #expect(library.practice.answer?.id == practice.answer?.id)
        #expect(library.practice.answer?.reflection == "Keep this correction")
        #expect(library.practice.dueDate(sample) == practice.dueDate(sample))
        #expect(library.practice.schedule[sample]?.card != nil && library.gamesByID[removed.id] == nil)
        #expect(library.edit { $0.finish() })
        #expect(try HistoryCleanup.compact(file).backup == nil)
    }

    @Test func interruptedPruningRollsBackAndCommittedPruningCanResume() throws {
        defer { clean() }
        let store = try LocalStore(file: file)
        try store.save(practice: JSONEncoder().encode(Practice()), revision: 0)
        try Connection.transaction(path: file.path) { db in
            try db.run("INSERT INTO attempts(slot,record) VALUES(0,zeroblob(150000)),(0,X'01')")
        }
        let preview = try HistoryCleanup.inspect(file)
        #expect(preview.removable == 2 && preview.journals[0].inactiveSlots == 1)
        enum Interrupted: Error { case stop }
        #expect(throws: Interrupted.self) {
            try Connection.transaction(path: file.path) { db in
                try HistoryCleanup.prune(db, report: preview)
                throw Interrupted.stop
            }
        }
        #expect(try HistoryCleanup.inspect(file) == preview)
        try Connection.transaction(path: file.path) { try HistoryCleanup.prune($0, report: preview) }
        let result = try HistoryCleanup.compact(file)
        #expect(result.before.removable == 0 && result.before.freePages > 0)
        #expect(result.after.freePages == 0 && result.after.bytes < preview.bytes)
        #expect(try HistoryCleanup.compact(file).backup == nil)
    }

    @Test(arguments: ["missing", "earlier schema", "dangling", "unreadable", "missing head", "negative", "gap", "stale reminder"])
    func refusesDamagedOrIncompatibleInputs(reason: String) throws {
        defer { clean() }
        if reason != "missing" {
            let store = try LocalStore(file: file)
            let game = try ThinkingTests().timed()
            let key = Exercise.game(game.id, 0)
            var p = Practice()
            p.start(items: [key], minutes: 5)
            let board = try #require(Decision(key, library: [game]))
            try #require(p.submit(board.example, library: [game]) == true)
            p.finish()
            if reason == "stale reminder" { p.scheduleReview(.game("missing", 0), days: 1) }
            try store.save(adding: [game.record], practice: JSONEncoder().encode(p), revision: 0)
            try Connection.transaction(path: file.path) { db in
                try db.run("INSERT INTO attempts(slot,record) VALUES(2,X'00')")
                switch reason {
                case "earlier schema": try db.run("PRAGMA user_version=15")
                case "dangling": try db.run("DELETE FROM games")
                case "unreadable": try db.run("UPDATE attempts SET record=X'00' WHERE slot=0")
                case "missing head": try db.run("DELETE FROM practice")
                case "negative": try db.run("UPDATE attempts SET slot=-1 WHERE slot=2")
                case "gap": try db.run("DELETE FROM attempts WHERE slot=0")
                default: break
                }
            }
        }
        let before = try? Data(contentsOf: file)
        #expect(throws: StorageError.self) { try HistoryCleanup.inspect(file) }
        #expect(throws: StorageError.self) { try HistoryCleanup.compact(file) }
        #expect((try? Data(contentsOf: file)) == before)
        if reason != "missing" { #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Library.sqlite"]) }
    }
}
