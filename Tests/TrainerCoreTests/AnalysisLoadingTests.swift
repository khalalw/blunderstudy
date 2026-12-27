import CSQLite
import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct AnalysisLoadingTests {
    // Span more than one batch, including a partial final batch.
    private func populate(_ file: URL, failures: Int) throws -> [String] {
        let games = try (0..<65).map { try InsightsTests().game("1.e4 e5 2.Nf3", id: 10_000_000_000 + $0) }
        let store = try LocalStore(file: file)
        try store.save(adding: games.map(\.record), practice: JSONEncoder().encode(Practice()),
                       revision: 0, analyses: games.map(GameAnalysis.init))
        let ids = games.map(\.id)
        try Connection.transaction(path: file.path) { db in
            // A decodable job filed under another game's ID is damaged too.
            for id in ids.suffix(failures) {
                if failures > 1, id == ids.last {
                    try db.run("UPDATE game_analysis SET record = ?2 WHERE id = ?1",
                               key: id, data: JSONEncoder().encode(GameAnalysis(games[0])))
                } else {
                    try db.run("UPDATE game_analysis SET record = X'ff' WHERE id = ?", key: id)
                }
            }
        }
        return ids
    }

    @Test(arguments: [1, 6]) func damagedAnalysesKeepOrderAndRecoveryLimit(failures: Int) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("test.sqlite")
        let ids = try populate(file, failures: failures)
        let before = try Data(contentsOf: file)
        let store = try LocalStore(file: file)
        let damaged = Set(ids.suffix(failures))
        try Connection.transaction(path: file.path) { db in
            // Compare the same query on the same connection. SQLite need not
            // return unordered rows in insertion order.
            try db.run("PRAGMA reverse_unordered_selects = ON")
            var serialIDs = [String]()
            try db.records("SELECT id, record FROM game_analysis") { id, _ in
                if !damaged.contains(id) { serialIDs.append(id) }
            }
            let snapshot = try LocalStore.snapshot(db, recover: true)
            #expect(snapshot.damagedAnalyses == damaged)
            #expect(snapshot.analyses.map(\.gameID) == serialIDs)
        }
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && library.games.count == ids.count)
        #expect(library.analyses.count == ids.count - failures)
        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-recovery-") }
        if failures == 1 {
            #expect(!library.temporary && library.problem?.contains("1 analyses") == true)
            try #require(backups.count == 1)
            let backup = try LocalStore(file: backups[0]).snapshot(recover: true)
            #expect(backup.damagedAnalyses == damaged)
            let recovered = try store.read().analyses
            #expect(recovered.count == ids.count - failures)
            #expect(Set(recovered.map(\.gameID)) == Set(ids).subtracting(damaged))
        } else {
            #expect(library.temporary && library.problem?.contains("6 records") == true)
            #expect(backups.isEmpty)
            #expect(try Data(contentsOf: file) == before)
        }
    }

    @Test func cancellingOpenDoesNotIsolateAnAnalysis() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("test.sqlite")
        _ = try populate(file, failures: 1)
        let before = try Data(contentsOf: file)
        // Cancel as soon as SQLite returns an analysis row, without racing
        // the scheduler or depending on the speed of the test machine.
        let load = Task.detached {
            try Connection.transaction(path: file.path) { db in
                sqlite3_trace_v2(db.handle, UInt32(SQLITE_TRACE_ROW), { _, _, statement, _ in
                    if let statement, let sql = sqlite3_sql(OpaquePointer(statement)),
                       String(cString: sql).contains("game_analysis") {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                    return 0
                }, nil)
                _ = try LocalStore.snapshot(db, recover: true)
            }
        }
        await #expect(throws: CancellationError.self) { try await load.value }
        #expect(try Data(contentsOf: file) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["test.sqlite"])
    }
}
