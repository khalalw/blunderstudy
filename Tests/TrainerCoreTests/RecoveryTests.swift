import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct RecoveryTests {
    @Test func linkedDamageAndInvalidContinuationsStraddleRecoveryLimit() async throws {
        let (items, jobs) = try startupGames(count: 5, analyses: 5, plies: 16)
        var games = items.map(\.record)
        // One bad link on identical bytes and one malformed, independent export.
        games[0].sync?.owners = ["outsider"]
        games[1].sync = SyncLink(archive: games[1].archive, raw: games[1].raw.dropLast(3),
                                 received: games[1].imported, hasFile: true)
        for failures in [5, 6] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("test.sqlite")
            let store = try LocalStore(file: file)
            var analyses = jobs
            // A pair of rejected games orphans both analyses. Corrupt a late
            // move in one or two more jobs without damaging their game records.
            for i in 2..<(failures - 2) {
                let json = String(decoding: try JSONEncoder().encode(jobs[i]), as: UTF8.self)
                let bad = json.replacingOccurrences(of: items[i].game.moves[4].uci, with: "a1a1")
                analyses[i] = try JSONDecoder().decode(GameAnalysis.self, from: Data(bad.utf8))
            }
            try store.save(adding: games, practice: JSONEncoder().encode(Practice()), revision: 0, analyses: analyses)
            var snapshot = try store.snapshot(recover: true)
            _ = try Library.validated(&snapshot)
            #expect(snapshot.damagedGames == Set(games.prefix(2).map(\.id)))
            #expect(snapshot.damagedAnalyses == Set(games.prefix(failures - 2).map(\.id)))
            #expect(snapshot.failureCount == failures)
            #expect(snapshot.permitsIsolation == (failures == 5))

            let library = Library()
            await library.open(file: file)
            try #require(library.ready && library.temporary == (failures == 6))
            #expect(library.games.map(\.record) == Array(games.dropFirst(2).reversed()))
            #expect(Set(library.analyses.keys) == Set(games.dropFirst(failures - 2).map(\.id)))
            let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("Before-recovery-") }
            #expect(backups.count == (failures == 5 ? 1 : 0))
            let original = try LocalStore(file: backups.first ?? file).snapshot(recover: true)
            #expect(original.games == snapshot.games && original.analyses.count == jobs.count && original.revision == 1)
            if failures == 5 {
                let recovered = try store.read()
                #expect(recovered.games == library.games.map(\.record) && recovered.analyses.count == 2)
            }
        }
    }

    @Test func cancellationBetweenSerialValidationRecordsThrows() async throws {
        let validation = Task {
            try Library.validationMap(Array(0..<32), workers: 1) { index in
                if index == 0 { withUnsafeCurrentTask { $0?.cancel() } }
                return index
            }
        }
        await #expect(throws: CancellationError.self) { try await validation.value }
    }

    @Test func parallelValidationMatchesSerialRecoveryInRecordOrder() throws {
        let entries = try (0..<65).map { n -> LibraryGame in
            let raw = Data("[Event \"Fixture \(n)\"]\n\n1.f3 e5 2.g4 Qh4# 0-1".utf8)
            return LibraryGame(game: try #require(PGN.parse(raw).games.first), side: .white, imported: .distantPast)
        }
        var serial = LocalStore.Snapshot(revision: 7)
        serial.games = entries.map(\.record)
        var duplicate = entries[0].record
        duplicate.side = .black
        serial.games.insert(duplicate, at: 42)
        serial.games.insert(StoredGame(id: "damaged", raw: Data(), imported: .now, side: .black), at: 2)
        serial.analyses = entries.reversed().map(GameAnalysis.init)
        let orphan = try ThinkingTests().timed()
        serial.analyses.append(GameAnalysis(orphan))
        var parallel = serial
        let a = try Library.validated(&serial, workers: 1)
        let b = try Library.validated(&parallel, workers: 4)
        #expect(a.0.map(\.record) == entries.map(\.record))
        #expect(a.0.map(\.record) == b.0.map(\.record))
        #expect(a.2.mapValues(\.generation) == b.2.mapValues(\.generation))
        #expect(b.2.count == entries.count)
        #expect(parallel.damagedGames == [entries[0].id, "damaged"])
        #expect(parallel.damagedAnalyses == [orphan.id])
        #expect(parallel.damagedGames == serial.damagedGames)
        #expect(parallel.damagedAnalyses == serial.damagedAnalyses)
        #expect(parallel.skipped == serial.skipped && parallel.protected == serial.protected)
        #expect(parallel.permitsIsolation == serial.permitsIsolation)
    }

    @Test func cancelledLoadLeavesDamagedAndValidGamesUntouched() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("test.sqlite")
        let store = try LocalStore(file: file)
        let good = try ThinkingTests().timed()
        let bad = StoredGame(id: "damaged", raw: Data(), imported: .now, side: .black)
        try store.save(adding: [good.record, bad], practice: JSONEncoder().encode(Practice()), revision: 0)
        let library = Library()
        let load = Task {
            var snapshot = try store.snapshot(recover: true)
            #expect(throws: CancellationError.self) { try Library.validated(&snapshot) }
            #expect(snapshot.failureCount == 0)
            await library.open(file: file)
        }
        load.cancel()
        try await load.value
        #expect(!library.ready && library.busy == nil && library.problem == nil)
        let saved = try store.read()
        #expect(saved.revision == 1 && saved.games == [bad, good.record])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["test.sqlite"])
    }

    @Test func badRowsAreIsolatedWithOriginalsAndNoStaleWrites() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("test.sqlite")
        let store = try LocalStore(file: file)
        let good = try ThinkingTests().timed()
        let other = try MixedDecisionTests().fixture("1.f3 e5 2.g4 Qh4# 0-1")
        let bad = StoredGame(id: "unplayable", raw: Data("1.e9 1-0".utf8), imported: .now, side: .white)
        let study = try #require(Study(item: good, ply: 0, title: "Valid"))
        var broken = try #require(Study(item: good, ply: 0, title: "Broken"))
        broken.path = ["e2e7"]
        var practice = Practice()
        practice.notebook = [broken, study]
        practice.start(items: [.game(bad.id, 0)], minutes: 5)
        try store.save(adding: [good.record, other.record, bad], practice: JSONEncoder().encode(practice),
                       revision: 0, analyses: [GameAnalysis(good), GameAnalysis(other)])
        try Connection.transaction(path: file.path) { db in
            try db.run("UPDATE game_analysis SET record = X'ff' WHERE id = ?", key: good.id)
            try db.run("INSERT INTO games VALUES ('wrongID', ?)", data: JSONEncoder().encode(good.record))
            try db.run("INSERT INTO games VALUES ('unreadable', X'ff')")
        }
        let stale = try store.snapshot(recover: true)
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && !library.temporary)
        #expect(library.problem?.contains("3 games") == true)
        #expect(library.problem?.contains("studies") == true)
        #expect(library.games.count == 2 && library.gamesByID[good.id]?.game.raw == good.game.raw)
        #expect(library.analyses[good.id] == nil && library.analyses[other.id] != nil)
        #expect(library.practice.studies.map(\.id) == [study.id] && library.practice.active == nil)
        #expect(throws: StorageError.self) { try store.isolate(stale, keeping: practice) }
        let copies = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-recovery-") }
        try #require(copies.count == 1)
        let before = try LocalStore(file: copies[0]).snapshot(recover: true)
        #expect(before.revision == stale.revision && before.games.contains(bad))
        #expect(before.damagedGames == ["wrongID", "unreadable"] && before.damagedAnalyses.contains(good.id))
        #expect(before.practice?.studies.count == 2)
        library.remove(other)
        #expect(library.gamesByID[other.id] == nil && library.gamesByID.count == 1)
        let reopened = Library()
        await reopened.open(file: file)
        #expect(reopened.ready && reopened.problem == nil && reopened.games.count == 1)
        #expect(reopened.practice.studies.map(\.id) == [study.id])
    }

    @Test func protectedPracticeLeavesVerifiedGamesUsableWithoutWriting() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("test.sqlite")
        let store = try LocalStore(file: file)
        let good = try ThinkingTests().timed()
        try store.save(adding: [good.record], practice: Data([0xff]), revision: 0)
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && library.temporary && library.problem != nil)
        #expect(library.gamesByID[good.id] != nil)
        library.remove(good)
        let saved = try store.read()
        #expect(saved.practice == Data([0xff]) && saved.revision == 1 && saved.games == [good.record])
    }

    @Test func widespreadFailuresPreserveEveryLiveRow() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("test.sqlite")
        let store = try LocalStore(file: file)
        let good = try ThinkingTests().timed()
        var practice = Practice()
        practice.notebook = [try #require(Study(item: good, ply: 0, title: "Retained"))]
        try store.save(adding: [good.record], practice: JSONEncoder().encode(practice),
                       revision: 0, analyses: [GameAnalysis(good)])
        try Connection.transaction(path: file.path) { db in
            for n in 0..<5 { try db.run("INSERT INTO games VALUES (?, X'ff')", key: "failed-\(n)") }
            try db.run("UPDATE game_analysis SET record = X'ff'")
        }
        let snapshot = try store.snapshot(recover: true)
        #expect(snapshot.failureCount == 6 && !snapshot.permitsIsolation)
        #expect(throws: StorageError.self) { try store.isolate(snapshot, keeping: practice) }
        for _ in 0..<2 {
            let library = Library()
            await library.open(file: file)
            try #require(library.ready && library.temporary && library.problem?.contains("6 records") == true)
            #expect(library.games.count == 1 && library.practice.studies.count == 1)
            library.remove(good)
            let intact = try store.snapshot(recover: true)
            #expect(intact.revision == 1 && intact.failureCount == 6 && intact.games == [good.record])
            #expect(intact.practice?.studies.count == 1)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["test.sqlite"])
    }

    @Test func simultaneousPracticeFailuresCountTowardRecoveryLimit() {
        var data = LocalStore.Snapshot(revision: 0)
        data.skipped = ["attempts": 3, "studies": 2]
        #expect(data.permitsIsolation)
        data.skipped["endgame records"] = 1
        #expect(!data.permitsIsolation)
    }

    @Test func lastUnplayableGameStaysOnDisk() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("test.sqlite")
        let store = try LocalStore(file: file)
        let bad = StoredGame(id: "unplayable", raw: Data("1.e9 1-0".utf8), imported: .now, side: .white)
        try store.save(adding: [bad], practice: JSONEncoder().encode(Practice()), revision: 0)
        let library = Library()
        await library.open(file: file)
        #expect(library.ready && library.temporary && library.problem?.contains("1 record") == true)
        let intact = try store.snapshot()
        #expect(intact.revision == 1 && intact.games == [bad])
    }

    @Test func invalidObservationDoesNotConsumeAnotherRowsSequence() throws {
        let item = try ThinkingTests().timed()
        var log = ObservationLog()
        log.select(.exercise(.game(item.id, 0)), session: UUID(), mode: .daily, position: item.game.positions[0],
                   family: "test", pool: nil, guided: false, retry: false, now: .now)
        var bad = log.records[0]
        bad.move = "invalid"
        log.records.insert(bad, at: 0)
        var practice = Practice()
        practice.measurements = log
        var skipped = [String: Int]()
        practice.isolateInvalid(in: [item.id: item], skipped: &skipped)
        #expect(skipped["training observations"] == 1)
        #expect(practice.measurements?.records.count == 1)
        #expect(practice.measurements?.valid(in: [item.id: item]) == true)
    }
}
