import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct LichessBoardImportTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let now = Date(timeIntervalSince1970: 1_735_700_000)
    private let id = "Td01Bx92"
    private var pgn: String {
        """
        [Site "https://lichess.org/game/\(id)"]
        [White "TestOne"]
        [Black "TestTwo"]
        [UTCDate "2025.01.01"]
        [UTCTime "00:00:00"]
        [TimeControl "900+10"]
        [Result "0-1"]

        1. d4 d5 2. c4 c6 0-1
        """
    }
    private var game: Game { PGN.parse(Data(pgn.utf8)).games[0] }

    private func export(_ edits: [String: Any] = [:]) throws -> ArchiveResponse {
        let data: [String: Any] = [
            "id": id, "variant": "standard", "rated": true, "speed": "rapid",
            "players": ["white": ["user": ["id": "testone", "name": "TestOne"]],
                        "black": ["user": ["id": "testtwo", "name": "TestTwo"]]],
            "clock": ["initial": 900, "increment": 10], "clocks": [90000, 90000, 90500, 90900],
            "createdAt": 1_735_689_600_000, "lastMoveAt": 1_735_689_612_300,
            "status": "resign", "winner": "black", "moves": "d4 d5 c4 c6", "pgn": pgn
        ]
        var bytes = try JSONSerialization.data(withJSONObject: data.merging(edits) { _, edit in edit })
        bytes.append(10)
        return ArchiveResponse(data: bytes)
    }

    private func open() async -> Library {
        let library = Library()
        await library.open(file: folder.appendingPathComponent("Library.sqlite"))
        return library
    }

    @discardableResult
    private func add(_ library: Library, input: LichessBoardInput? = .chessnut, fetch: ArchiveFetch) async throws -> LibraryGame {
        try await library.importLichessBoardGame(id: id, username: "TestTwo", side: .black, moves: game.moves,
                                                  result: "0-1", input: input, now: now, fetch: fetch)
    }

    @Test func anonymousSingleExportRestoresWithoutEnablingHistory() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open()
        let reply = try export()
        let expectedBody = Data(id.utf8)
        let item = try await add(lib) { request in
            #expect(request.httpMethod == "POST" && request.httpBody == expectedBody)
            let url = try #require(request.url)
            #expect(url.scheme == "https" && url.host == "lichess.org" && url.path == "/api/games/export/_ids")
            #expect(url.query?.contains("pgnInJson=true") == true && url.query?.contains("evals=false") == true)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/x-ndjson")
            return reply
        }
        #expect(item.id == "lichess-\(id)" && item.side == .black && item.automaticPractice)
        let analyses = [item.id: try confirmedPracticeAnalysis(item, at: 3)]
        #expect(lib.practice.queue(personal: true, library: [item], minutes: 10, now: now,
                                   analyses: analyses) == [.game(item.id, 3)])
        try await add(lib, input: nil) { _ in reply }
        let restored = await open()
        #expect(restored.games.count == 1 && restored.analyses.count == 1)
        #expect(restored.lichessState?.username == "testtwo" && restored.lichessState?.connected == false)
        #expect(restored.lichessState?.lastSuccess == nil)
        #expect(restored.games.first?.lichessBoardInput == .chessnut)
        #expect(restored.games.first?.game.raw == Data(pgn.utf8))
        await restored.refreshLichess(manual: true, now: now) { _ in Issue.record("History was enabled"); return reply }
        restored.removeSyncedData(lichess: true)
        #expect(restored.games.isEmpty && restored.analyses.isEmpty && restored.lichessState == nil)
    }

    @Test(arguments: [LichessRapid.tenFive, LichessRapid(baseSeconds: 15, increment: 12)!])
    func rapidClockSurvivesCompletedGameImport(clock: LichessRapid) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open()
        let tag = "\(clock.baseSeconds)+\(clock.increment)"
        let source = pgn.replacingOccurrences(of: "900+10", with: tag)
        let reply = try export(["clock": ["initial": clock.baseSeconds, "increment": clock.increment],
                                "clocks": Array(repeating: clock.baseSeconds * 100, count: 4), "pgn": source])
        try await add(lib) { _ in reply }
        let reopened = await open()
        let item = try #require(reopened.games.first)
        #expect(item.timeControl == clock.label)
        #expect(item.game.tags["TimeControl"] == tag)
        #expect(item.game.raw == Data(source.utf8))
        #expect(item.automaticPractice && item.lichessBoardInput == .chessnut)
    }

    @Test func importedClockLabelsDoNotConfuseSecondsWithMinutes() throws {
        func entry(_ tag: String) throws -> LibraryGame {
            let file = pgn.replacingOccurrences(of: "900+10", with: tag)
            let parsed = try #require(PGN.parse(Data(file.utf8)).games.first)
            return LibraryGame(game: parsed, side: .black, imported: now)
        }
        let short = try entry("15+12")
        let long = try entry("900+12")
        #expect(short.timeControl == "0:15+12" && long.timeControl == "15+12")
        #expect(MaterialPool(short).label.contains(" · 0:15+12 · "))
        #expect(MaterialPool(long).label.contains(" · 15+12 · "))
        #expect(MaterialPool(short).control == "15+12" && MaterialPool(long).control == "900+12")
    }

    @Test(arguments: [true, false]) func historyAndBoardShareOneRecord(historyFirst: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open()
        let board = try export()
        let history = try export(["lastFen": game.positions.last!.fen])
        lib.connectLichess("testtwo", confirmed: true, now: now)
        if historyFirst { await lib.refreshLichess(now: now) { _ in history } }
        let cursor = lib.lichessState?.nextCheck
        try await add(lib, input: .mixed) { _ in board }
        #expect(lib.lichessState?.nextCheck == cursor)
        await lib.refreshLichess(manual: true, now: now) { _ in history }
        let reopened = await open()
        #expect(reopened.lichessState?.connected == true && reopened.lichessState?.failure == nil)
        #expect(reopened.games.count == 1 && reopened.games.first?.lichessBoardInput == .mixed)
        #expect(reopened.analyses.count == 1)
    }

    @Test func rejectNonterminalWrongIdentityAndDisagreements() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open()
        for changes in [["status": "started"], ["status": "aborted"], ["winner": "white"],
                        ["id": "td01Bx92"], ["moves": "d4 d5"], ["lastFen": Position().fen]] {
            let reply = try export(changes)
            do {
                try await add(lib) { _ in reply }
                Issue.record("Accepted contradictory export")
            } catch SyncFailure.invalid {}
        }
        let reply = try export()
        for (player, side, result, moves) in [("testtwo", BoardPerspective.white, "0-1", game.moves),
                                              ("another", .black, "0-1", game.moves),
                                              ("testtwo", .black, "1-0", game.moves),
                                              ("testtwo", .black, "0-1", Array(game.moves.dropLast()))] {
            do {
                try await lib.importLichessBoardGame(id: id, username: player, side: side, moves: moves,
                                                     result: result, input: .screen, now: now) { _ in reply }
                Issue.record("Accepted the wrong session")
            } catch SyncFailure.invalid {}
        }
        #expect(lib.games.isEmpty && lib.analyses.isEmpty && lib.lichessState == nil)
        lib.connectLichess("testone", confirmed: true, now: now)
        do {
            try await add(lib) { _ in Issue.record("Fetched for another account"); return reply }
            Issue.record("Changed account")
        } catch SyncFailure.conflict {}
    }

    @Test func deletionAccountChangeAndCancellationRevokeInFlightSaves() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open()
        let reply = try export()
        lib.connectLichess("testtwo", confirmed: true, now: now)
        do {
            try await add(lib) { _ in
                await lib.removeSyncedData(lichess: true)
                return reply
            }
            Issue.record("Recreated a removed account")
        } catch is CancellationError {}
        let task = Task {
            try await add(lib) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return reply
            }
        }
        do {
            _ = try await task.value
            Issue.record("Saved after cancellation")
        } catch is CancellationError {}
        #expect(lib.lichessState == nil && lib.games.isEmpty)
        let item = try await add(lib, input: .screen) { _ in reply }
        do {
            try await add(lib) { _ in
                await lib.remove(item)
                return reply
            }
            Issue.record("Reimported after deletion")
        } catch SyncFailure.conflict {}
        #expect(lib.games.isEmpty && lib.analyses.isEmpty && lib.lichessProgress == nil)
    }

    @Test func throttleSurvivesRestartWithoutBindingAnAccount() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = await open()
        do {
            try await add(lib) { _ in ArchiveResponse(status: 429, retryAfter: "120") }
            Issue.record("Ignored throttling")
        } catch SyncFailure.limited {}
        let reopened = await open()
        #expect(reopened.lichessState == nil && reopened.games.isEmpty)
        do {
            try await add(reopened) { _ in Issue.record("Retried early"); return ArchiveResponse() }
            Issue.record("Bypassed throttling")
        } catch SyncFailure.limited {}
        reopened.connectLichess("testtwo", confirmed: true, now: now)
        let reply = try export()
        await reopened.refreshLichess(manual: true, now: now) { _ in Issue.record("Retried via sync"); return reply }
        await reopened.refreshLichess(manual: true, now: now.addingTimeInterval(120)) { _ in reply }
        #expect(reopened.games.count == 1 && reopened.games.first?.lichessBoardInput == nil)
    }
}
