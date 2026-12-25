import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct LichessGameExportTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let now = Date(timeIntervalSince1970: 1_735_700_000)
    private let id = "Ab12Cd34"
    private var pgn: String {
        """
        [Site "https://lichess.org/\(id)"]
        [White "Guest"]
        [Black "Student"]
        [UTCDate "2025.01.01"]
        [UTCTime "00:00:00"]
        [TimeControl "180+0"]
        [Result "0-1"]

        1. e4 e5 2. Nf3 { [%clk 0:02:38] } Nc6 0-1

        """
    }

    private func reply(_ edits: [String: Any] = [:]) throws -> ArchiveResponse {
        let fields: [String: Any] = [
            "id": id, "variant": "standard", "rated": false, "speed": "blitz",
            "players": ["white": ["user": ["id": "guest", "name": "Guest"]],
                        "black": ["user": ["id": "student", "name": "Student"]]],
            "createdAt": 1_735_689_600_000, "lastMoveAt": 1_735_689_645_123,
            "clock": ["initial": 180, "increment": 0], "status": "resign", "winner": "black",
            "moves": "e4 e5 Nf3 Nc6", "pgn": pgn
        ]
        return ArchiveResponse(data: try JSONSerialization.data(withJSONObject: fields.merging(edits) { _, new in new }))
    }

    private func open() async -> Library {
        let library = Library()
        await library.open(file: folder.appendingPathComponent("Library.sqlite"))
        return library
    }

    @Test func anonymousExportIsOnlyAPreview() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = await open()
        let revision = library.changeNumber
        let response = try reply()
        let game = try await library.fetchLichessGame(id: id, now: now) { request in
            let url = try #require(request.url)
            #expect(url.scheme == "https" && url.host == "lichess.org" && url.path == "/game/export/Ab12Cd34")
            #expect(url.query?.contains("pgnInJson=true") == true && url.query?.contains("evals=false") == true)
            #expect(request.httpMethod == "GET" && request.httpBody == nil)
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
            #expect(request.value(forHTTPHeaderField: "User-Agent") == blunderstudyUserAgent)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return response
        }
        #expect(game.raw == Data(pgn.utf8) && game.sync == nil && game.id == "lichess-\(id)")
        #expect(library.changeNumber == revision && library.pending == nil && library.games.isEmpty)
        #expect(library.lichessAccounts.isEmpty && library.analyses.isEmpty && library.lichessProgress == nil)
    }

    @Test func refusesPrivateOrMalformedIDsAndUnverifiedGames() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = await open()
        for value in [id + "abcd", "ABC/1234", "ABC?1234", "abcdefg", "ABCé1234"] {
            do {
                _ = try await library.fetchLichessGame(id: value, now: now) { _ in
                    Issue.record("Sent an invalid game ID")
                    return ArchiveResponse()
                }
                Issue.record("Accepted an invalid game ID")
            } catch SyncFailure.invalid {}
        }
        var responses = try ["created", "started", "aborted", "noStart", "unknownFinish", "other"].map {
            try reply(["status": $0])
        }
        for changes in [["id": id.lowercased()], ["variant": "atomic"], ["winner": "white"],
                        ["moves": "e4 e5"], ["pgn": pgn.replacingOccurrences(of: id, with: "Other123")],
                        ["pgn": pgn.replacingOccurrences(of: "0-1", with: "*")],
                        ["pgn": pgn.replacingOccurrences(of: "Nf3", with: "Nf5")], ["pgn": pgn + "\n" + pgn]] {
            responses.append(try reply(changes))
        }
        responses.append(ArchiveResponse(data: Data(repeating: 32, count: 1024 * 1024) + (try reply().data)))
        for response in responses {
            do {
                _ = try await library.fetchLichessGame(id: id, now: now) { _ in response }
                Issue.record("Accepted an unverified game")
            } catch SyncFailure.invalid {}
        }
        #expect(library.pending == nil && library.games.isEmpty && library.lichessProgress == nil)
    }

    @Test func cancellationReleasesTheProviderAndPreventsOverlappingSync() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = await open()
        library.connectLichess("student", confirmed: true, now: now)
        let response = try reply()
        let instant = now
        let task = Task {
            try await library.fetchLichessGame(id: id, now: instant) { _ in
                await library.refreshLichess(manual: true, now: instant) { _ in
                    Issue.record("Overlapping history request")
                    return ArchiveResponse()
                }
                withUnsafeCurrentTask { $0?.cancel() }
                return response
            }
        }
        do {
            _ = try await task.value
            Issue.record("Delivered a canceled export")
        } catch is CancellationError {}
        #expect(library.games.isEmpty && library.pending == nil && library.lichessProgress == nil)
        #expect(library.lichessState?.lastSuccess == nil)
    }

    @Test(arguments: [3, 120]) func throttleSurvivesRestartAndAlsoBlocksSync(seconds: Int) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = await open()
        do {
            _ = try await library.fetchLichessGame(id: id, now: now) { _ in
                ArchiveResponse(status: 429, retryAfter: String(seconds))
            }
            Issue.record("Ignored throttle")
        } catch SyncFailure.limited {}
        let reopened = await open()
        let deadline = now.addingTimeInterval(Double(max(60, seconds)))
        #expect(reopened.lichessRetryAfter == deadline && reopened.lichessAccounts.isEmpty)
        reopened.connectLichess("student", confirmed: true, now: now)
        let blocked: ArchiveFetch = { _ in Issue.record("Retried too early"); return ArchiveResponse() }
        await reopened.refreshLichess(manual: true, now: now, fetch: blocked)
        do {
            _ = try await reopened.fetchLichessGame(id: id, now: deadline.addingTimeInterval(-1), fetch: blocked)
            Issue.record("Bypassed the provider delay")
        } catch SyncFailure.limited {}
        let response = try reply()
        _ = try await reopened.fetchLichessGame(id: id, now: deadline) { _ in response }
        #expect(reopened.games.isEmpty && reopened.pending == nil)
    }
}
