import CSQLite
import Foundation
import Testing
@testable import TrainerCore

struct JournalDecodingTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("Library.sqlite") }

    // Cross six slices of 128 and leave a partial batch. Distinct IDs, dates
    // and event orders make any shuffling visible in the restored practice.
    private func populate(count: Int = 777) throws -> (LocalStore, Practice) {
        let game = try InsightsTests().game("1.e4 e5 2.Nf3 Nc6", id: 101)
        var practice = Practice(), log = ObservationLog()
        for i in 0..<count {
            let ply = i.isMultiple(of: 2) ? 0 : 2
            let exercise = Exercise.game(game.id, ply), board = game.game.positions[ply]
            let now = Date(timeIntervalSince1970: Double(1_780_000_000 + i))
            let answer = Attempt(id: UUID(), exercise: exercise, submitted: now,
                                 uci: game.game.moves[ply].uci, san: game.game.san[ply])
            practice.attempts.append(answer)
            log.select(.exercise(exercise), session: UUID(), mode: .daily, position: board,
                       family: board.practiceKey, pool: nil, guided: false, retry: false, now: now)
            log.records[i].answer = answer.id
            log.records[i].move = answer.uci
            log.records[i].priorBoard = i >= 2
            log.records[i].priorFamily = i >= 2
            for event in [TrainingObservation.Event.Kind.displayed, .committed, .feedback, .closed] {
                log.mark(i, event, at: now)
            }
        }
        practice.measurements = log
        let store = try LocalStore(file: file)
        try store.save(adding: [game.record], practice: JSONEncoder().encode(practice), revision: 0)
        return (store, practice)
    }

    @Test func latestRecordsKeepOrderAcrossBatches() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (store, original) = try populate()
        var edited = original
        edited.attempts[128].reflection = "A later correction"
        edited.measurements?.records[767].activeSeconds = 41
        try store.save(adding: [], removing: [], revision: 1, analyses: [], updating: [], sync: nil,
                       history: PracticeHistory(old: original, new: edited).write)
        try Connection.transaction(path: file.path) { db in
            // A valid large record between two partial batches. An invalid
            // inactive tail must not participate in decoding or isolation.
            var data = try JSONEncoder().encode(edited.attempts[771])
            data.append(Data(repeating: 0x20, count: 1024 * 1024))
            try db.run("INSERT INTO attempts(slot, record) VALUES (771, ?)", data: data)
            try db.run("INSERT INTO observations(slot, record) VALUES (777, X'FF')")
        }
        let snapshot = try store.snapshot(recover: true)
        #expect(snapshot.failureCount == 0 && snapshot.protected.isEmpty)
        #expect(snapshot.practice == edited)
        let export = try #require(store.read().practice)
        #expect(try JSONDecoder().decode(Practice.self, from: export) == edited)
        #expect(try HistoryCleanup.inspect(file).removable == 4)
    }

    @MainActor @Test(arguments: [5, 6])
    func corruptBatchesKeepIsolationAndProtection(failures: Int) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (store, original) = try populate()
        var expected = original
        let badAttempts = [128, 127], badObservations = [776, 768, 767, 0].prefix(failures - 2)
        try Connection.transaction(path: file.path) { db in
            for i in badAttempts {
                try db.run("UPDATE attempts SET record = X'' WHERE slot = \(i)")
                expected.attempts.remove(at: i)
            }
            for i in badObservations {
                try db.run("UPDATE observations SET record = X'FF' WHERE slot = \(i)")
                expected.measurements?.records.remove(at: i)
            }
        }
        let before = try Data(contentsOf: file)
        let snapshot = try store.snapshot(recover: true)
        #expect(snapshot.skipped == ["attempts": 2, "observations": failures - 2])
        #expect(snapshot.practice == expected && snapshot.protected.isEmpty)
        #expect(throws: StorageError.self) { try store.read() }
        #expect(throws: StorageError.self) { try HistoryCleanup.inspect(file) }
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && library.practice == expected)
        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-recovery-") }
        if failures == 5 {
            #expect(!library.temporary)
            try #require(backups.count == 1)
            #expect(try LocalStore(file: backups[0]).snapshot(recover: true).skipped == snapshot.skipped)
            #expect(try store.snapshot().practice == expected)
        } else {
            #expect(library.temporary && backups.isEmpty)
            #expect(try Data(contentsOf: file) == before)
        }
    }

    @Test(arguments: ["DELETE FROM attempts WHERE slot = 128", "UPDATE observations SET record = X'FF'"])
    func gapsAndWhollyUnreadableJournalsProtectTheLibrary(sql: String) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (store, _) = try populate(count: 257)
        try Connection.transaction(path: file.path) { try $0.run(sql) }
        let snapshot = try store.snapshot(recover: true)
        #expect(snapshot.practice == nil && snapshot.protected == ["practice history"])
        #expect(!snapshot.permitsIsolation)
        #expect(throws: StorageError.self) { try store.read() }
    }

    @Test func cancelledRestoreDoesNotPublishPartialHistory() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, original) = try populate(count: 257)
        let path = file.path
        let load = Task.detached {
            try Connection.transaction(path: path) { db in
                // Cancel the reader after the first journal, without a timer race.
                sqlite3_trace_v2(db.handle, UInt32(SQLITE_TRACE_ROW), { _, _, statement, _ in
                    if let statement, let sql = sqlite3_sql(OpaquePointer(statement)),
                       String(cString: sql).contains("FROM observations AS h") {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                    return 0
                }, nil)
                _ = try LocalStore.snapshot(db, recover: true)
            }
        }
        await #expect(throws: CancellationError.self) { try await load.value }
        #expect(try LocalStore(file: file).snapshot(recover: true).practice == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Library.sqlite"])
    }
}
