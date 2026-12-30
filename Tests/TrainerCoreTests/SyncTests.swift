import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import TrainerCore

@MainActor
struct SyncTests {
    private let now = Date(timeIntervalSince1970: 1_744_070_400) // April 2025
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("Library.sqlite") }

    private func row(_ id: Int, end: Date, speed: String = "rapid", rated: Bool = true,
                     clock: String = "600+5") -> [String: Any] {
        let link = "https://www.chess.com/game/live/\(id)"
        return ["url": link, "white": ["username": "Student", "result": "win"],
                "black": ["username": "Example", "result": "resigned"],
                "rules": "chess", "time_control": clock, "time_class": speed, "rated": rated,
                "end_time": Int(end.timeIntervalSince1970), "pgn": """
                [White "Student"]
                [Black "Example"]
                [Link "\(link)"]
                [TimeControl "\(clock)"]

                1.e4 e5 2.Nf3 Nc6 1-0
                """]
    }

    private func fixture(_ rows: [[String: Any]]) throws -> ArchiveFetch {
        let root = ChessSync.base("student")
        let groups = Dictionary(grouping: rows) { row in
            ChessSync.month(Date(timeIntervalSince1970: Double(row["end_time"] as! Int)))
        }
        let pages = try groups.mapValues { try JSONSerialization.data(withJSONObject: ["games": $0]) }
        let index = try JSONSerialization.data(withJSONObject: ["archives": pages.keys.map { root + $0 }])
        return { request in
            let url = try #require(request.url)
            #expect(request.value(forHTTPHeaderField: "User-Agent") == blunderstudyUserAgent)
            if url.absoluteString == root + "archives" { return ArchiveResponse(data: index) }
            let month = String(url.absoluteString.suffix(7))
            #expect(url.absoluteString == root + month)
            if request.value(forHTTPHeaderField: "If-None-Match") == month { return ArchiveResponse(status: 304) }
            return ArchiveResponse(data: try #require(pages[month]), etag: month)
        }
    }

    @Test func clientIdentifiesThePublicProjectOnly() {
        #expect(blunderstudyUserAgent == "Blunderstudy (macOS; +https://github.com/khalalw/blunderstudy)")
    }

    private func connected() async -> Library {
        let library = Library()
        await library.open(file: file)
        library.connectSync(" Student ", authorizationConfirmed: true, now: now)
        return library
    }

    @Test func localNameDoesNotStartSyncOrHistoryWindow() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = Library()
        await lib.open(file: file)
        let invalid = lib.saveLocalUsername("../student")
        #expect(!invalid)
        let saved = lib.saveLocalUsername(" Student ")
        #expect(saved)
        let reopened = Library()
        await reopened.open(file: file)
        #expect(reopened.syncState.username == "student")
        #expect(!reopened.syncState.connected && reopened.syncState.since == nil)
        await reopened.refresh(manual: true, now: now) { _ in
            Issue.record("An offline username must never trigger a request")
            throw SyncFailure.invalid
        }
        let cleared = reopened.saveLocalUsername(nil)
        #expect(cleared && reopened.syncState.username == nil)
        reopened.connectSync("student", authorizationConfirmed: false, now: now)
        #expect(!reopened.syncState.authorized && !reopened.syncState.connected)
        reopened.connectSync("student", authorizationConfirmed: true, now: now)
        #expect(reopened.syncState.authorized)
        reopened.setSyncPaused(true, disconnect: true)
        #expect(!reopened.syncState.authorized)
        reopened.connectSync("another", authorizationConfirmed: true, now: now)
        #expect(!reopened.syncState.authorized)
        let overwritten = reopened.saveLocalUsername("another")
        #expect(!overwritten && reopened.syncState.username == "student")
    }

    @Test func cutoffBackfillNewerFirstAndTombstone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await connected()
        let start = now.addingTimeInterval(-90 * 86400)
        let fetch = try fixture([row(101, end: start.addingTimeInterval(-1)), row(102, end: start),
                                 row(103, end: now), row(104, end: start.addingTimeInterval(-86400 * 40))])
        await lib.refresh(now: now, spacing: .zero, fetch: fetch)
        #expect(lib.syncState.lastSuccess == now)
        #expect(lib.games.count == 2)
        #expect(lib.nextAnalysis(session: UUID())?.gameID == "chesscom-live-103")
        await lib.refresh(manual: true, now: now, spacing: .zero, fetch: fetch)
        #expect(lib.analyses.count == 2)
        await lib.refresh(manual: true, allHistory: true, now: now, spacing: .zero, fetch: fetch)
        #expect(lib.games.count == 4)
        let removed = try #require(lib.games.first)
        lib.remove(removed)
        let restored = Library()
        await restored.open(file: file)
        #expect(restored.syncState.allHistory)
        await restored.refresh(manual: true, now: now, spacing: .zero) { request in
            var unconditional = request
            unconditional.setValue(nil, forHTTPHeaderField: "If-None-Match")
            return try await fetch(unconditional)
        }
        #expect(restored.games.count == 3)
        #expect(restored.analyses[removed.id] == nil)
        #expect(restored.syncState.deleted.contains(removed.id))
    }

    @Test(arguments: [true, false]) func linkInEitherOrder(fileFirst: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await connected()
        let source = row(105, end: now, speed: "blitz", rated: false, clock: "180")
        let fetch = try fixture([source])
        let raw = Data((try #require(source["pgn"] as? String) + "\n").utf8)
        func importFile() throws {
            let batch = ImportBatch(report: PGN.parse(raw), existing: lib.games)
            #expect(batch.games.count == 1)
            lib.confirmImport(batch.matching("Student", fallback: .black))
        }
        if fileFirst { try importFile() }
        await lib.refresh(now: now, spacing: .zero, fetch: fetch)
        if !fileFirst { try importFile() }
        let restored = Library()
        await restored.open(file: file)
        let entry = try #require(restored.games.first)
        #expect(entry.synced && entry.hasFile && !entry.automaticPractice)
        #expect(restored.analyses.count == 1 && restored.games.count == 1)
        #expect(entry.game.raw == raw)
        let date = now.addingTimeInterval(86400)
        let exercise = Exercise.game(entry.id, 2)
        let analyses = try confirmedPracticeAnalyses([entry])
        #expect(restored.practice.queue(personal: true, library: [entry], minutes: 10, now: date, analyses: analyses).isEmpty)
        restored.edit { $0.scheduleReview(exercise, days: 1, now: now) }
        #expect(restored.practice.queue(personal: true, library: [entry], minutes: 10,
                                        now: date.addingTimeInterval(-1), analyses: analyses).isEmpty)
        #expect(restored.practice.queue(personal: true, library: [entry], minutes: 10, now: date, analyses: analyses) == [exercise])
        restored.removeSyncedData()
        let final = Library()
        await final.open(file: file)
        #expect(final.games.first?.synced == false)
        #expect(final.games.first?.game.raw == raw)
        #expect(final.practice.reviewList == [exercise])
        #expect(final.analyses.count == 1)
    }

    #if DEBUG
    @Test func attachingLocalOnlyFileRevokesAnInFlightReport() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = await connected()
        let source = row(105, end: now)
        await library.refresh(now: now, spacing: .zero, fetch: try fixture([source]))
        let item = try #require(library.games.first)
        let generation = try #require(library.analyses[item.id]?.generation)
        let pgn = try #require(source["pgn"] as? String)
        let raw = Data(("[OriginalLocalOnly \"yes\"]\n" + pgn).utf8)
        let files = ImportBatch(report: PGN.parse(raw), existing: library.games).matching("Student", fallback: .black)
        try await OfflineAnalysisCoverageTests().withEngine { engine, _ in
            let worker = BatchWorker(testExecutable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [],
                                     name: "Stockfish simulation", digest: String(repeating: "0", count: 64))
            let plan = BatchPlan(startedAt: .distantPast, stopAt: nil, hourlyUSDMills: 0,
                                 budgetUSDCents: 0, allowCompletedGames: true, persistent: true)
            engine.useBatchWorker(worker, plan: plan)
            #expect(plan.permits(item))
            await #expect(throws: CancellationError.self) {
                try await library.buildReport(for: item, using: engine, onVerifying: {
                    library.confirmImport(files)
                })
            }
            let updated = try #require(library.gamesByID[item.id])
            #expect(updated.imported == item.imported && !plan.permits(updated))
            #expect(library.analyses[item.id]?.generation == generation && library.reportingGames.isEmpty)
            // Contacting the failing worker would have disabled the private pool.
            #expect(engine.remoteScreening && engine.workerReturned == 0)
            try await library.checkMove(1, in: item, using: engine)
            #expect(library.analyses[item.id]?.reportMove(at: 1)?.engine == engine.name)
            #expect(engine.remoteScreening)
        }
    }
    #endif

    @Test func ratingsAndControlsStaySeparate() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await connected()
        let fetch = try fixture([row(301, end: now, clock: "600"), row(302, end: now),
                                 row(303, end: now, clock: "900+10"), row(304, end: now, rated: false),
                                 row(305, end: now, speed: "bullet", clock: "60"), row(306, end: now, speed: "blitz", clock: "180")])
        await lib.refresh(now: now, spacing: .zero, fetch: fetch)
        #expect(Set(lib.games.filter(\.automaticPractice).map(\.timeControl)) == ["10+0", "10+5", "15+10", "3+0"])
        #expect(Set(lib.games.map(MaterialPool.init)).count == 6)
        #expect(lib.analyses.count == 6)
        let pool = MaterialPool(try #require(lib.games.first))
        let data = GameDashboard(games: lib.games, analyses: lib.analyses, pool: pool, days: 30, now: now)
        #expect(data.wins == 1 && data.history.screened == 0 && data.resolved == 0)
        let later = GameDashboard(games: lib.games, analyses: [:], pool: pool, days: 30, now: now.addingTimeInterval(31 * 86400))
        #expect(later.items.isEmpty)
        lib.removeSyncedData()
        #expect(lib.games.isEmpty && lib.analyses.isEmpty)
    }

    @Test func retryPauseOfflineAndSafety() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await connected()
        #expect(!SyncState().authorized)
        #expect(ChessSync.username("../user") == nil)
        let bad = Data(#"{"archives":["https://example.invalid/2025/03"]}"#.utf8)
        #expect(throws: SyncFailure.self) { try ChessSync.months(bad, name: "student", since: nil) }
        await lib.refresh(now: now) { _ in ArchiveResponse(status: 429, retryAfter: "120") }
        #expect(lib.syncState.failure == .limited)
        #expect(lib.syncState.nextCheck == now.addingTimeInterval(120))
        await lib.refresh(manual: true, now: now) { _ in Issue.record("Ignored retry delay"); throw SyncFailure.server }
        let later = now.addingTimeInterval(121)
        await lib.refresh(now: later) { _ in throw URLError(.notConnectedToInternet) }
        #expect(lib.syncState.failure == .offline)
        #expect(lib.syncState.lastSuccess == nil)
        let fetch = try fixture([row(401, end: now)])
        await lib.refresh(manual: true, now: later, spacing: .zero) { request in
            await lib.setSyncPaused(true)
            return try await fetch(request)
        }
        #expect(lib.syncState.paused && lib.games.isEmpty && lib.syncState.lastSuccess == nil)
        lib.setSyncPaused(false)
        await lib.refresh(manual: true, now: later, spacing: .zero, fetch: fetch)
        #expect(lib.games.count == 1 && lib.syncState.failure == nil)
    }

    @Test func invalidMonthDoesNotAdvance() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await connected()
        var invalid = row(502, end: now)
        invalid["status"] = "playing"
        let fetch = try fixture([row(501, end: now), invalid])
        await lib.refresh(now: now, spacing: .zero, fetch: fetch)
        #expect(lib.games.isEmpty && lib.syncState.validators.isEmpty)
        #expect(lib.syncState.failure == .invalid)
    }
}
