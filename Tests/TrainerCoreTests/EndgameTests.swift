import Foundation
import Testing
@testable import TrainerCore

@Suite(.serialized) struct EndgameTests {
    @Test func missingCoverageAndInterruptedSetup() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = tmp.appendingPathComponent("set-new")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let tables = EndgameTables(directory: tmp)
        #expect(await !tables.verified())
        try Data("set-new".utf8).write(to: tmp.appendingPathComponent("CURRENT"))
        #expect(await !tables.verified())
        #expect(!Position().smallEnding)
        #expect(try !Position(fen: "k7/8/8/8/8/8/8/4K2R w K - 0 1").smallEnding)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func corruptionRetiresAnOpenTable() async throws {
        let source = await EndgameTables.shared.directory
        let name = try String(contentsOf: source.appendingPathComponent("CURRENT"), encoding: .utf8)
            .trimmingCharacters(in: .newlines)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = tmp.appendingPathComponent("set-copy")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: folder)
        try Data("set-copy".utf8).write(to: tmp.appendingPathComponent("CURRENT"))
        let tables = EndgameTables(directory: tmp)
        let win = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 0 1")
        try #require(await tables.probe([win], at: 0) == .win)
        let file = folder.appendingPathComponent("KRvK.rtbw")
        var damaged = try Data(contentsOf: file)
        damaged[0] ^= 1
        try damaged.write(to: file, options: .atomic)
        #expect(await tables.probe([win], at: 0) == nil)
        await #expect(throws: EndgameTables.Failure.unavailable) {
            try await tables.read([win], at: 0)
        }
        damaged[0] ^= 1
        try damaged.write(to: file, options: .atomic)
        #expect(await tables.probe([win], at: 0) == .win)
        try FileManager.default.removeItem(at: file)
        #expect(await !tables.verified())
        #expect(await EndgameTables.shared.probe([win], at: 0) == .win)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func offlineRootAndHistory() async throws {
        let tables = EndgameTables.shared
        try #require(await tables.verified())
        let win = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 0 1")
        let loss = try Position(fen: "k7/8/1K6/8/8/8/8/7R b - - 0 1")
        let draw = try Position(fen: "7k/6r1/8/8/8/8/1R6/K7 w - - 0 1")
        let five = try Position(fen: "k7/8/1K6/8/8/8/7P/6Rr w - - 0 1")
        #expect(await tables.probe([win], at: 0) == .win)
        #expect(await tables.probe([loss], at: 0) == .loss)
        #expect(await tables.probe([draw], at: 0) == .draw)
        #expect(await tables.probe([five], at: 0) == .win)
        #expect(await tables.probe([Position()], at: 0) == nil)
        let transition = try Position(fen: "k7/8/1K6/8/8/8/6pP/6Rr w - - 0 1")
        let capture = try #require(transition.parse("Rxg2"))
        let covered = transition.playing(capture)
        #expect(await tables.probe([transition], at: 0) == nil)
        #expect(await tables.probe([transition,covered], at: 1) != nil)
        let ep = try Position(fen: "k7/8/1K6/3pP3/8/8/8/8 w - d6 0 10")
        let take = try #require(ep.parse("exd6"))
        #expect(await tables.probe([ep], at: 0) == .win)
        #expect(await tables.probe([ep, ep.playing(take)], at: 1) == .loss)
        let promote = try Position(fen: "k7/4P3/1K6/8/8/8/8/8 w - - 0 10")
        let knight = try #require(promote.parse("e8=N"))
        #expect(await tables.probe([promote], at: 0) == .win)
        #expect(await tables.probe([promote, promote.playing(knight)], at: 1) == .draw)
        let partial = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 99 50")
        #expect(await tables.probe([partial], at: 0) == nil)
        let mate = try Position(fen: "k6R/8/1K6/8/8/8/8/8 b - - 150 76")
        #expect(await tables.probe([mate], at: 0) == .loss)
        let automatic = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 150 76")
        #expect(await tables.probe([automatic], at: 0) == .automaticDraw)
        let cycle = ["b2b3","g7g6","b3b2","g6g7"]
        let moves = Array(repeating: cycle, count: 4).flatMap { $0 }
        let history = [draw] + (try #require(draw.replay(moves))).map(\.position)
        #expect(await tables.probe(history, at: 8) == .claimableDraw)
        #expect(await tables.probe(history, at: 16) == .automaticDraw)
        let extra = try #require(draw.replay(moves + ["b2b3"]))
        #expect(await tables.probe([draw] + extra.map(\.position), at: 17) == nil)
        let near = try Position(fen: "k7/8/1K6/8/8/8/7p/7R b - - 149 182")
        let beyond = [near] + (try #require(near.replay(["a8b8", "h1h2"]))).map(\.position)
        #expect(await tables.probe(beyond, at: 1) == .automaticDraw)
        #expect(await tables.probe(beyond, at: 2) == nil)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await tables.probe([win], at: 0)
        }
        #expect(await cancelled.value == nil)
        #expect(EndgameOutcome.loss.description(turn: .white, side: .black) == "Win for you")
    }
}
