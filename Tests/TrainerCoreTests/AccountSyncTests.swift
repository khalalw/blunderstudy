import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import TrainerCore

@MainActor
struct AccountSyncTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let now = Date(timeIntervalSince1970: 1_735_700_000)

    private func open() async -> Library {
        let library = Library()
        await library.open(file: folder.appendingPathComponent("Library.sqlite"))
        return library
    }

    private func connected() async throws -> Library {
        let library = await open()
        for name in ["testone", "testtwo"] {
            try #require(library.addChessAccount(name, authorizationConfirmed: true, now: now))
            try #require(library.addLichessAccount(name, confirmed: true, now: now))
        }
        return library
    }

    private func chess(_ name: String, id: Int, shared: Bool = false) throws -> ArchiveFetch {
        let root = ChessSync.base(name)
        let month = root + "2025/01"
        let index = try JSONSerialization.data(withJSONObject: ["archives": [month]])
        let link = "https://www.chess.com/game/live/\(id)"
        let white = shared ? "testone" : name
        let black = shared ? "testtwo" : "Guest"
        let row: [String: Any] = [
            "url": link, "white": ["username": white, "result": "win"],
            "black": ["username": black, "result": "resigned"],
            "rules": "chess", "time_control": "600+5", "time_class": "rapid", "rated": true,
            "end_time": 1_735_689_645, "pgn": """
            [White "\(white)"]
            [Black "\(black)"]
            [Link "\(link)"]
            [TimeControl "600+5"]

            1. e4 e5 2. Nf3 Nc6 1-0
            """
        ]
        let page = try JSONSerialization.data(withJSONObject: ["games": [row]])
        return { request in
            if request.url?.absoluteString == root + "archives" { return ArchiveResponse(data: index) }
            #expect(request.url?.absoluteString == month)
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == nil)
            return ArchiveResponse(data: page, etag: name)
        }
    }

    private func lichess(_ name: String, id: String, opponent: String = "guest") throws -> ArchiveResponse {
        let row: [String: Any] = [
            "id": id, "variant": "standard", "rated": true, "speed": "rapid",
            "players": ["white": ["user": ["name": opponent, "id": opponent]],
                        "black": ["user": ["name": name, "id": name]]],
            "clock": ["initial": 600, "increment": 5],
            "createdAt": 1_735_689_600_000, "lastMoveAt": 1_735_689_645_000,
            "status": "resign", "winner": "black", "moves": "d4 d5 c4 c6", "pgn": """
            [Site "https://lichess.org/game/\(id)"]
            [White "\(opponent)"]
            [Black "\(name)"]
            [UTCDate "2025.01.01"]
            [UTCTime "00:00:00"]
            [TimeControl "600+5"]

            1. d4 d5 2. c4 c6 0-1
            """
        ]
        var data = try JSONSerialization.data(withJSONObject: row)
        data.append(10)
        return ArchiveResponse(data: data)
    }

    @Test func singleAccountSnapshotPreservesBindingsAndDeletionHistory() throws {
        // Freeze the old wire format independently of today's encoder.
        let legacy = Data("""
        {
          "username":"testone", "authorizedUsername":"testone", "connected":true, "paused":false,
          "generation":"00000000-0000-0000-0000-000000000001", "allHistory":false, "since":750000000,
          "validators":{"2025/01":{"etag":"first"}}, "deleted":["chesscom-live-701"], "retries":0,
          "lichessExportRetry":760000000,
          "lichess":{
            "username":"testtwo", "connected":true, "paused":true, "cutoff":1735689600000,
            "generation":"00000000-0000-0000-0000-000000000002", "allHistory":true, "retries":0
          }
        }
        """.utf8)
        let migrated = try SyncAccounts.read(legacy)
        let stored = try SyncAccounts.read(JSONEncoder().encode(migrated))
        #expect(stored.chess.compactMap(\.username) == ["testone"])
        #expect(stored.chess.first?.authorized == true)
        #expect(stored.chess.first?.validators["2025/01"]?.etag == "first")
        #expect(stored.lichess.map(\.username) == ["testtwo"])
        #expect(stored.lichess.first?.paused == true && stored.lichess.first?.allHistory == true)
        #expect(stored.deleted == ["chesscom-live-701"])
        #expect(stored.lichessRetryAfter == Date(timeIntervalSinceReferenceDate: 760_000_000))
    }

    @Test func namesAndConsentAreScopedToEachProviderAndAccount() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open()
        #expect(!lib.addChessAccount("TestOne", authorizationConfirmed: false))
        #expect(!lib.addLichessAccount("TestOne", confirmed: false))
        for site in [false, true] {
            #expect(!lib.addOfflineAccount("../TestOne", lichess: site))
            try #require(lib.addOfflineAccount(" TestOne ", lichess: site))
            #expect(!lib.addOfflineAccount("TESTONE", lichess: site))
        }
        let stored = await open()
        #expect(stored.chessAccounts.first?.offlineOnly == true)
        #expect(stored.lichessAccounts.first?.offlineOnly == true)
        let unexpected: ArchiveFetch = { _ in Issue.record("Unexpected network request"); throw SyncFailure.invalid }
        await stored.refresh(manual: true, username: "testone", now: now, fetch: unexpected)
        await stored.refreshLichess(manual: true, username: "testone", now: now, fetch: unexpected)
        for name in ["TestOne", " TestTwo "] {
            try #require(stored.addChessAccount(name, authorizationConfirmed: true, now: now))
            try #require(stored.addLichessAccount(name, confirmed: true, now: now))
        }
        #expect(!stored.addChessAccount("TESTTWO", authorizationConfirmed: true))
        #expect(!stored.addLichessAccount("testtwo", confirmed: true))
        try #require(stored.setAccountPaused(true, username: "testone", lichess: false, disconnect: true))
        try #require(stored.setAccountPaused(true, username: "testtwo", lichess: true))
        let restored = await open()
        #expect(restored.chessAccounts.compactMap(\.username).sorted() == ["testone", "testtwo"])
        #expect(restored.lichessAccounts.map(\.username).sorted() == ["testone", "testtwo"])
        #expect(restored.chessAccounts.filter(\.authorized).compactMap(\.username) == ["testtwo"])
        #expect(restored.lichessAccounts.filter(\.paused).map(\.username) == ["testtwo"])
        #expect(restored.lichessAccounts.allSatisfy { $0.connected })
        await restored.refresh(manual: true, username: "testone", now: now, fetch: unexpected)
        await restored.refreshLichess(manual: true, username: "testtwo", now: now, fetch: unexpected)
        #expect(!restored.addChessAccount("testone", authorizationConfirmed: false))
        try #require(restored.setAccountPaused(false, username: "testtwo", lichess: true))
        try #require(restored.addChessAccount("testone", authorizationConfirmed: true, now: now))
        #expect(restored.chessAccounts.allSatisfy { $0.authorized })
    }

    @Test(arguments: [true, false])
    func checkpointsAndRemovalFollowTheSelectedAccount(deleteLichess: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = try await connected()
        for (index, name) in ["testone", "testtwo"].enumerated() {
            let fetch = try chess(name, id: 701 + index)
            let reply = try lichess(name, id: "Fixture\(index)")
            await lib.refresh(allHistory: index == 1, username: name, now: now, spacing: .zero, fetch: fetch)
            await lib.refreshLichess(allHistory: index == 0, username: name, now: now) { request in
                #expect(request.url?.path == "/api/games/user/\(name)")
                return reply
            }
        }
        let stored = await open()
        #expect(stored.chessAccounts.filter(\.allHistory).compactMap(\.username) == ["testtwo"])
        #expect(stored.lichessAccounts.filter(\.allHistory).map(\.username) == ["testone"])
        for account in stored.chessAccounts {
            #expect(account.validators["2025/01"]?.etag == account.username)
        }
        #expect(stored.games.count == 4 && stored.analyses.count == 4)
        try #require(stored.removeAccount(username: "testone", lichess: false, deleteGames: !deleteLichess))
        try #require(stored.removeAccount(username: "testtwo", lichess: true, deleteGames: deleteLichess))
        let restored = await open()
        #expect(restored.chessAccounts.compactMap(\.username) == ["testtwo"])
        #expect(restored.lichessAccounts.map(\.username) == ["testone"])
        let keptID = deleteLichess ? "chesscom-live-701" : "lichess-Fixture1"
        let ids: Set<String> = [keptID, "chesscom-live-702", "lichess-Fixture0"]
        #expect(Set(restored.games.map(\.id)) == ids)
        #expect(Set(restored.analyses.keys) == ids)
        let retained = try #require(restored.games.first { $0.id == keptID })
        #expect(retained.side == (deleteLichess ? .white : .black))
        #expect(retained.syncUsername == (deleteLichess ? "testone" : "testtwo"))
    }

    @Test(arguments: [false, true], ["testone", "testtwo"])
    func aSharedGameKeepsItsFirstPerspectiveUntilBothSourcesAreDeleted(lichessSite: Bool, firstRemoval: String) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = try await connected()
        let reply = try lichess("testtwo", id: "Shared01", opponent: "testone")
        for name in ["testtwo", "testone"] {
            if lichessSite {
                await lib.refreshLichess(username: name, now: now) { _ in reply }
            } else {
                let fetch = try chess(name, id: 703, shared: true)
                await lib.refresh(username: name, now: now, spacing: .zero, fetch: fetch)
            }
        }
        let game = try #require(lib.games.first)
        #expect(lib.games.count == 1 && lib.analyses.count == 1)
        #expect(game.syncUsernames == ["testone", "testtwo"])
        let exercise = Exercise.game(game.id, 2)
        try #require(lib.edit { $0.scheduleReview(exercise, days: 1, now: now) })
        let stored = await open()
        try #require(stored.removeAccount(username: firstRemoval, lichess: lichessSite, deleteGames: true))
        let remaining = firstRemoval == "testone" ? "testtwo" : "testone"
        let restored = await open()
        let item = try #require(restored.games.first)
        #expect(item.syncUsername == "testtwo" && item.side == .black)
        #expect(item.syncUsernames == [remaining] && item.game.raw == game.game.raw)
        #expect(restored.analyses.count == 1 && restored.practice.reviewList == [exercise])
        try #require(restored.removeAccount(username: remaining, lichess: lichessSite, deleteGames: true))
        let empty = await open()
        #expect(empty.games.isEmpty && empty.analyses.isEmpty && empty.practice.reviewList.isEmpty)
    }

    @Test func legacyHistoryAndSecondaryBoardExportSurviveProfileRemoval() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try lichess("testone", id: "Legacy01")
        let page = try await LichessSync.parse(old.data, name: "testone", since: nil,
                                               until: Int64(now.timeIntervalSince1970 * 1000), now: now, limit: 2)
        let legacy = try #require(page.items.first)
        #expect(legacy.record.sync?.username == nil)
        var state = SyncState()
        state.lichess = .disconnected("testone", at: now)
        let store = try LocalStore(file: folder.appendingPathComponent("Library.sqlite"))
        try store.save(adding: [legacy.record], practice: JSONEncoder().encode(Practice()), revision: 0,
                       sync: JSONEncoder().encode(state))

        let lib = await open()
        try #require(lib.addLichessAccount("testtwo", confirmed: true, now: now))
        let reply = try lichess("testtwo", id: "Board002")
        try await lib.importLichessBoardGame(id: "Board002", username: "testtwo", side: .black,
                                             moves: legacy.game.moves, result: "0-1", input: .chessnut, now: now) { _ in reply }
        try #require(lib.removeAccount(username: "testone", lichess: true))
        let restored = await open()
        #expect(!restored.temporary && restored.problem == nil)
        #expect(restored.lichessAccounts.map(\.username) == ["testtwo"])
        #expect(restored.lichessAccounts.first?.lastSuccess == nil)
        #expect(restored.gamesByID[legacy.id]?.game.raw == legacy.game.raw)
        #expect(restored.gamesByID[legacy.id]?.syncUsername == "testone")
        #expect(restored.gamesByID["lichess-Board002"]?.lichessBoardInput == .chessnut)
        #expect(restored.gamesByID["lichess-Board002"]?.syncUsername == "testtwo")
    }

    @Test func busyLibraryStillRecordsRateLimits() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = try await connected()
        let revision = lib.practiceChangeNumber
        await lib.refreshLichess(now: now, spacing: .zero) { _ in
            await MainActor.run { lib.busy = "Checking moves…" }
            return ArchiveResponse(status: 429, retryAfter: "180")
        }
        lib.busy = nil
        #expect(lib.practiceChangeNumber == revision)
        let restored = await open()
        #expect(restored.lichessRetryAfter == now.addingTimeInterval(180))
        await restored.refreshLichess(manual: true, username: "testtwo", now: now) { _ in
            Issue.record("Bypassed a provider delay received during another operation")
            throw SyncFailure.invalid
        }
    }

    @Test func latePageCannotCommitToARecreatedAccount() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = try await connected()
        let reply = try lichess("testtwo", id: "LatePage")
        let original = try #require(lib.lichessAccounts.first { $0.username == "testtwo" })
        let time = now
        await lib.refreshLichess(username: "testtwo", now: time) { _ in
            try await MainActor.run {
                try #require(lib.removeAccount(username: "testtwo", lichess: true))
                try #require(lib.addLichessAccount("testtwo", confirmed: true, now: time))
            }
            return reply
        }
        let restored = await open()
        #expect(restored.games.isEmpty && restored.analyses.isEmpty)
        #expect(restored.lichessAccounts.count == 2)
        let replacement = try #require(restored.lichessAccounts.first { $0.username == "testtwo" })
        #expect(replacement.generation != original.generation)
        #expect(restored.lichessAccounts.allSatisfy { $0.lastSuccess == nil && $0.failure == nil })
    }

    @Test func requestsAreSerialAndThrottlingSurvivesAccountRemoval() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = try await connected()
        let time = now
        let unexpected: ArchiveFetch = { _ in Issue.record("Concurrent or throttled request"); throw SyncFailure.invalid }
        await lib.refresh(username: "testone", now: time) { _ in
            await lib.refresh(manual: true, username: "testtwo", now: time, fetch: unexpected)
            return ArchiveResponse(status: 429, retryAfter: "120")
        }
        await lib.refreshLichess(username: "testtwo", now: time) { _ in
            await lib.refreshLichess(manual: true, username: "testone", now: time, fetch: unexpected)
            return ArchiveResponse(status: 429, retryAfter: "3")
        }
        try #require(lib.removeAccount(username: "testone", lichess: false, deleteGames: true))
        try #require(lib.removeAccount(username: "testtwo", lichess: true, deleteGames: true))
        let restored = await open()
        let later = time.addingTimeInterval(60)
        #expect(restored.chessRetryAfter == time.addingTimeInterval(120))
        #expect(restored.lichessRetryAfter == later)
        await restored.refreshLichess(manual: true, username: "testone", now: time, fetch: unexpected)
        await restored.refreshLichess(username: "testone", now: later) { _ in ArchiveResponse() }
        #expect(restored.lichessAccounts.first?.lastSuccess == later)
        await restored.refresh(manual: true, username: "testtwo", now: later, fetch: unexpected)
        let retry = time.addingTimeInterval(120)
        await restored.refresh(username: "testtwo", now: retry) { _ in
            ArchiveResponse(data: Data(#"{"archives":[]}"#.utf8))
        }
        #expect(restored.chessAccounts.first?.lastSuccess == retry)
    }
}
