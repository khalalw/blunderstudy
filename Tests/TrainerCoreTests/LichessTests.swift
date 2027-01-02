import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct LichessTests {
    private let now = Date(timeIntervalSince1970: 1_735_689_600 + 86400 * 4)
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("Library.sqlite") }
    private let day = 86400.0

    private func row(_ id: String = "Ab12Cd34", offset: Int = 0, speed: String = "blitz",
                     rated: Bool = true) -> [String: Any] {
        let clock = speed == "rapid" ? 600 : 180
        return [
            "id": id, "variant": "standard", "rated": rated, "speed": speed,
            "players": ["white": ["user": ["name": "Guest", "id": "guest"]],
                        "black": ["user": ["name": "Student", "id": "student"]]],
            "clock": ["initial": clock, "increment": 0],
            "clocks": [clock * 100, clock * 100, 15791, 15501, 15500],
            "createdAt": 1_735_689_600_000 + offset,
            "lastMoveAt": 1_735_689_645_123 + offset,
            "status": "resign", "winner": "black", "moves": "e4 e5 Nf3 Nc6",
            "pgn": """
            [Site "https://lichess.org/game/\(id)"]
            [GameId "\(id)"]
            [White "Guest"]
            [Black "Student"]
            [UTCDate "2025.01.01"]
            [UTCTime "00:00:00"]
            [TimeControl "\(clock)+0"]
            [Result "0-1"]

            1. e4 e5 2. Nf3 { [%clk 0:02:38] } Nc6 0-1
            """
        ]
    }

    private func stream(_ rows: [[String: Any]]) throws -> ArchiveResponse {
        var data = Data()
        for row in rows {
            data.append(try JSONSerialization.data(withJSONObject: row))
            data.append(10)
        }
        return ArchiveResponse(data: data)
    }

    private func open(connected: Bool = false) async -> Library {
        let library = Library()
        await library.open(file: file)
        if connected { library.connectLichess(" Student ", confirmed: true, now: now) }
        return library
    }

    @Test func finishedExportIdentityReplayAndPositionPractice() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open()
        lib.connectLichess("../invalid", confirmed: true)
        lib.connectLichess("student", confirmed: false)
        #expect(lib.lichessState == nil)
        lib.connectLichess(" STUDENT ", confirmed: true, now: now)
        let reply = try stream([row("Blitz001", offset: 900), row("Rapid001", speed: "rapid"), row("Casual01", rated: false)])
        let since = String(Int64((now.timeIntervalSince1970 - 90 * day) * 1000))
        await lib.refreshLichess(now: now) { request in
            let url = try #require(request.url)
            #expect(url.scheme == "https" && url.host == "lichess.org" && url.path == "/api/games/user/student")
            let params = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let query = Dictionary(uniqueKeysWithValues: params.map { ($0.name, $0.value ?? "") })
            #expect(query["since"] == since && query["ongoing"] == "false" && query["finished"] == "true")
            #expect(query["pgnInJson"] == "true" && query["clocks"] == "true" && query["evals"] == "false")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "User-Agent") == blunderstudyUserAgent)
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/x-ndjson")
            return reply
        }
        let restored = await open()
        #expect(restored.lichessState?.lastSuccess == now)
        #expect(restored.analyses.count == 3)
        #expect(restored.nextAnalysis(session: UUID())?.gameID == "lichess-Blitz001")
        #expect(restored.games.allSatisfy { $0.syncedFromLichess && $0.side == .black && !$0.hasFile })
        #expect(Set(restored.games.filter(\.automaticPractice).map(\.game.speed)) == ["blitz", "rapid"])
        #expect(Set(restored.games.map(MaterialPool.init)).count == 3)
        let item = try #require(restored.games.first { $0.id == "lichess-Rapid001" })
        #expect(item.game.lichess?.moveClocks == [60000, 60000, 15791, 15501])
        #expect(item.game.clocks[2] == "0:02:38")
        #expect(item.game.replayClocks[2] == "0:02:37.91")
        #expect(item.game.playedAt == Date(timeIntervalSince1970: 1_735_689_645.123))
        #expect(item.game.finishedAt == nil && !item.transferEligible)
        let analyses = try Dictionary(uniqueKeysWithValues: restored.games.map { ($0.id, try confirmedPracticeAnalysis($0, at: 3)) })
        let queue = restored.practice.queue(personal: true, library: restored.games, minutes: 10, now: now, analyses: analyses)
        // Two distinct games offer exactly the same position for Black.
        #expect(queue.count == 1 && queue.first?.sourcePly == 3 && queue.first?.gameID != "lichess-Casual01")
        await restored.refreshLichess(now: now) { _ in Issue.record("Unexpected automatic request"); return reply }
    }

    @Test func rejectsContradictionsWithoutAdvancingOrSavingPartialPages() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open(connected: true)
        let mismatches: [String: Any] = [
            "id": "WrongID1", "status": "started", "winner": "white", "moves": "e4 e5",
            "lastMoveAt": 1, "lastFen": Position().fen, "clock": ["initial": 5, "increment": 0],
            "players": ["black": ["user": ["id": "other", "name": "Other"]], "white": [:]]
        ]
        for (key, value) in mismatches {
            var bad = row()
            bad[key] = value
            let reply = try stream([row("First001", offset: 500), bad])
            await lib.refreshLichess(manual: true, now: now) { _ in reply }
            #expect(lib.lichessState?.failure == .invalid && lib.lichessState?.lastSuccess == nil)
            #expect(lib.games.isEmpty && lib.analyses.isEmpty)
        }
        let partial = try stream([row()]).data.dropLast()
        await lib.refreshLichess(manual: true, now: now) { _ in ArchiveResponse(data: partial) }
        #expect(lib.games.isEmpty && lib.lichessState?.failure == .invalid)
        var unavailable = row()
        unavailable["clocks"] = [18000, 18000, -1, 15791]
        let reply = try stream([unavailable])
        await lib.refreshLichess(manual: true, now: now) { _ in reply }
        let item = try #require(lib.games.first)
        #expect(item.game.lichess?.moveClocks == nil)
        #expect(item.game.replayClocks.allSatisfy { $0 == nil })
    }

    @Test func rechecksStoredLichessOwnershipSideAndProviderRecord() async throws {
        let data = try stream([row()]).data
        let page = try await LichessSync.parse(data, name: "student", since: nil, until: Int64.max, now: now, limit: 2)
        var entry = try #require(page.items.first?.record)
        entry.sync?.username = "student"
        entry.sync?.owners = ["student", "guest"]
        var wrongSide = entry
        wrongSide.side = .white
        var stranger = entry
        stranger.sync?.owners = ["student", "unknown"]
        var wrongBoard = entry
        wrongBoard.sync?.lichess?.lastFen = Position().fen
        var wrongSource = entry
        let text = String(decoding: entry.raw, as: UTF8.self)
        let changed = text.replacingOccurrences(of: "GameId \"Ab12Cd34\"", with: "GameId \"WrongID1\"")
        wrongSource.sync = SyncLink(archive: nil, raw: Data(changed.utf8), received: now, hasFile: true,
                                    lichess: entry.sync?.lichess, username: "student")
        let cases = [(entry, true), (wrongSide, false), (stranger, false), (wrongBoard, false), (wrongSource, false)]
        for (sample, accepted) in cases {
            var snapshot = LocalStore.Snapshot(revision: 0)
            snapshot.games = [sample]
            let games = try Library.validated(&snapshot).0
            #expect(games.map(\.record) == (accepted ? [entry] : []))
            #expect(snapshot.failureCount == (accepted ? 0 : 1))
        }
    }

    @Test func backfillResumesAfterThrottleAndRechecksLateFinishes() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open(connected: true)
        let first = try stream([row("First001", offset: 900), row("Second02", offset: 500)])
        let second = try stream([row("Second02", offset: 500), row("Third003")])
        let last = try stream([row("Third003")])
        await lib.refreshLichess(manual: true, allHistory: true, now: now, spacing: .zero, limit: 2) { request in
            let url = try #require(request.url?.absoluteString)
            #expect(!url.contains("since="))
            return url.contains("until=1735689600501") ? ArchiveResponse(status: 429, retryAfter: "3") : first
        }
        let restored = await open()
        #expect(restored.lichessState?.nextCheck == now.addingTimeInterval(60))
        #expect(restored.lichessState?.lastSuccess == nil && restored.games.count == 2)
        await restored.refreshLichess(manual: true, now: now) { _ in Issue.record("Throttle bypass"); return last }
        await restored.refreshLichess(now: now.addingTimeInterval(60), spacing: .zero, limit: 2) { request in
            let url = try #require(request.url?.absoluteString)
            if url.contains("until=1735689600501") { return second }
            #expect(url.contains("until=1735689600001"))
            return last
        }
        #expect(restored.games.count == 3 && restored.lichessState?.lastSuccess == now)
        let item = try #require(restored.games.first { $0.id == "lichess-Third003" })
        #expect(restored.deletion(of: item).suppressesSync)
        restored.remove(item)
        let late = try stream([row("Late0001"), row("Third003")])
        await restored.refreshLichess(now: now.addingTimeInterval(day)) { request in
            #expect(request.url?.absoluteString.contains("since=1735430400000") == true)
            return late
        }
        #expect(restored.games.count == 3 && restored.analyses[item.id] == nil)
        #expect(restored.games.contains { $0.id == "lichess-Late0001" })
        await restored.refreshLichess(now: now.addingTimeInterval(31 * day)) { request in
            #expect(request.url?.absoluteString.contains("since=") == false)
            return late
        }
        #expect(restored.games.count == 3 && restored.analyses.count == 3)
    }

    @Test(arguments: [true, false]) func fileLinkAndIndependentRemoval(fileFirst: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open(connected: true)
        let source = row()
        let text = try #require(source["pgn"] as? String)
        let raw = Data((text.replacingOccurrences(of: "/game/", with: "/") + "\n").utf8)
        func add() {
            let batch = ImportBatch(report: PGN.parse(raw), existing: lib.games)
            lib.confirmImport(batch.matching("student", fallback: .white))
        }
        if fileFirst { add() }
        let reply = try stream([source, row("OnlySync")])
        await lib.refreshLichess(now: now) { _ in reply }
        if !fileFirst { add() }
        await lib.refreshLichess(manual: true, now: now) { _ in reply }
        lib.connectSync("student", authorizationConfirmed: true, now: now)
        let stored = await open()
        #expect(stored.games.count == 2 && stored.analyses.count == 2)
        let linked = try #require(stored.games.first { $0.hasFile })
        #expect(linked.game.sync?.raw == Data(text.utf8) && linked.game.raw == raw)
        stored.removeSyncedData()
        #expect(stored.lichessState?.connected == true && stored.games.count == 2)
        stored.connectSync("student", authorizationConfirmed: true, now: now)
        stored.removeSyncedData(lichess: true)
        let final = await open()
        #expect(final.syncState.authorized && final.lichessState == nil)
        #expect(final.games.count == 1 && final.analyses.count == 1)
        #expect(final.games.first?.game.raw == raw && final.games.first?.synced == false)
    }

    @Test func legacyFileKeepsExerciseIDsAndMatesUseKnownFinish() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var source = row()
        let moves = "f3 e5 g4 Qh4#"
        let text = try #require(source["pgn"] as? String)
        let roster = try #require(text.components(separatedBy: "\n\n").first)
        source["pgn"] = roster + "\n\n1. f3 e5 2. g4 Qh4# 0-1"
        source["moves"] = moves
        source["status"] = "mate"
        let raw = Data((try #require(source["pgn"] as? String)).utf8)
        let parsed = try #require(PGN.parse(raw).games.first)
        let oldID = parsed.legacyFingerprint
        let record = StoredGame(id: oldID, raw: raw, imported: now, side: .black)
        let store = try LocalStore(file: file)
        try store.save(adding: [record], practice: JSONEncoder().encode(Practice()), revision: 0)
        let lib = await open(connected: true)
        let reply = try stream([source])
        await lib.refreshLichess(now: now) { _ in reply }
        let reopened = await open()
        let merged = try #require(reopened.games.first)
        #expect(reopened.games.count == 1 && merged.synced && merged.hasFile)
        #expect(merged.id == oldID && reopened.analyses[oldID]?.gameID == oldID)
        #expect(merged.transferEligible && merged.game.finishedAt == Date(timeIntervalSince1970: 1_735_689_645.123))
        reopened.remove(merged)
        await reopened.refreshLichess(manual: true, now: now) { _ in reply }
        #expect(reopened.games.isEmpty)
    }

    @Test func cancelledTaskCannotCommitOrOverwriteChessSync() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open(connected: true)
        let reply = try stream([row()])
        let work = Task {
            await lib.refreshLichess(now: now) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return reply
            }
        }
        await work.value
        #expect(lib.games.isEmpty && lib.lichessState?.lastSuccess == nil && lib.lichessProgress == nil)
        await lib.refreshLichess(now: now) { _ in
            await lib.connectSync("student", authorizationConfirmed: true)
            return reply
        }
        let restored = await open()
        #expect(restored.syncState.authorized && restored.lichessState?.lastSuccess == now)
    }

    @Test func denialOfflineAndInterruptedRequests() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open(connected: true)
        let reply = try stream([row()])
        await lib.refreshLichess(now: now) { _ in throw URLError(.notConnectedToInternet) }
        #expect(lib.lichessState?.failure == .offline && lib.lichessState?.nextCheck != nil)
        await lib.refreshLichess(manual: true, now: now) { _ in ArchiveResponse(status: 403) }
        #expect(lib.lichessState?.failure == .denied && lib.lichessState?.nextCheck == nil)
        await lib.refreshLichess(now: now) { _ in Issue.record("Unattended retry on denial"); return reply }
        await lib.refreshLichess(manual: true, now: now) { _ in
            await lib.setLichessPaused(true, disconnect: true)
            return reply
        }
        lib.connectLichess("different", confirmed: true, now: now)
        #expect(lib.games.isEmpty && lib.lichessState?.connected == false)
        lib.connectLichess("student", confirmed: true, now: now)
        await lib.refreshLichess(manual: true, now: now) { _ in
            await lib.removeSyncedData(lichess: true)
            return reply
        }
        #expect(lib.games.isEmpty && lib.lichessState == nil)
    }
}
