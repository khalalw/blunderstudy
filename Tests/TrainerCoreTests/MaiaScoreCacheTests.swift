#if os(macOS)
import Foundation
import CryptoKit
import Testing
@testable import TrainerCore

struct MaiaScoreCacheTests {
    private func query(_ level: Int, link: String = "?") throws -> MaiaMistake {
        let pgn = """
        [Link "\(link)"]
        [TimeControl "300"]
        [SetUp "1"]
        [FEN "k7/8/2K5/8/8/8/8/7R b - - 0 1"]
        [BlackElo "\(level)"]
        [Result "1-0"]

        1... Ka7 1-0
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        return MaiaMistake(moment: .init(item: item, ply: 0), best: "a8b8")
    }

    private actor Predictions {
        private(set) var attempts = [Int]()

        func predict(_ input: MaiaInput, failures: Set<Int> = [], pause: Int? = nil) async throws -> MaiaPolicy {
            attempts.append(input.mover)
            if failures.contains(input.mover) { throw MaiaOpponent.Failure.invalidResponse }
            if input.mover == pause { try await Task.sleep(for: .seconds(10)) }
            let best = try #require(input.indices.first { $0.key.uci == "a8b8" })
            var logits = [Float](repeating: 0, count: 4352)
            logits[best.value] = 1
            return try MaiaPolicy(input: input, logits: logits)
        }
    }

    @MainActor @Test func skipsBadPositionsAndKeepsWarmAndNewScoresAfterThreeConsecutiveFailures() async throws {
        let predictions = Predictions()
        let ranker = MaiaRanker { try await predictions.predict($0, failures: [1202, 1203, 1205, 1206, 1207]) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var cache = MaiaScoreCache(file: file)
        let rows = try (1200...1209).map { try query($0) }
        let score = MaiaScore(best: "a8b8", first: "a8b8", rank: 1)
        cache.insert(score, for: rows[0])
        cache.insert(score, for: rows[9])
        cache.flush()
        var published = [[Exercise: MaiaScore]]()
        var input = rows
        input.insert(rows[2], at: 3) // A duplicate must not exhaust the retry limit.
        await cache.collect(input, ranker: ranker) { published.append($0) }
        let attempts = await predictions.attempts
        #expect(attempts == [1201, 1202, 1203, 1204, 1205, 1206, 1207])
        func results(_ indices: [Int]) -> [Exercise: MaiaScore] {
            Dictionary(uniqueKeysWithValues: indices.map { (rows[$0].moment.id, score) })
        }
        #expect(published == [results([0, 9]), results([0, 1, 4, 9])])
        var loaded = MaiaScoreCache(file: file)
        #expect(rows.indices.filter { loaded.lookup(rows[$0]) != nil } == [0, 1, 4, 9])

        let repaired = MaiaRanker { try await predictions.predict($0) }
        await loaded.collect(rows, ranker: repaired) { published.append($0) }
        #expect(published.last == results(Array(rows.indices)))
    }

    @Test func cancellationFlushesCompletedScoresAndStopsBeforeTheNextRequest() async throws {
        let predictions = Predictions()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = try (1200...1202).map { try query($0) }
        let ranker = MaiaRanker { try await predictions.predict($0, pause: 1201) }
        let task = Task {
            var cache = MaiaScoreCache(file: file)
            await cache.collect(rows, ranker: ranker) { scores in #expect(scores.isEmpty) }
        }
        defer { task.cancel() }
        for _ in 0..<300 {
            if await predictions.attempts.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        await task.value
        let attempts = await predictions.attempts
        #expect(attempts == [1200, 1201])
        let saved = MaiaScoreCache(file: file)
        #expect(saved.lookup(rows[0])?.rank == 1)
        #expect(saved.lookup(rows[1]) == nil)
    }

    @Test func convertedLevelRescoresOnceAndKeepsTheRawLevelCached() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        // The same history and solution at the raw rating reproduce the pre-conversion key.
        let raw = try query(1200)
        let converted = try query(1200, link: "https://www.chess.com/game/live/12345")
        let previous = MaiaScore(best: raw.best, first: "a8a7", rank: 2)
        var cache = MaiaScoreCache(file: file)
        cache.insert(previous, for: raw)
        cache.flush()

        let predictions = Predictions()
        let ranker = MaiaRanker { try await predictions.predict($0) }
        var loaded = MaiaScoreCache(file: file)
        #expect(loaded.lookup(raw) == previous)
        #expect(loaded.lookup(converted) == nil)
        await loaded.collect([raw, converted], ranker: ranker) { _ in }
        var reopened = MaiaScoreCache(file: file)
        await reopened.collect([raw, converted], ranker: ranker) { _ in }
        #expect(await predictions.attempts == [1556])
        #expect(reopened.lookup(raw) == previous)
        #expect(reopened.lookup(converted)?.first == "a8b8")
        #expect(try reopened.lookup(query(1556)) == reopened.lookup(converted))
    }

    @Test func oldLauncherCacheMissesAndCanBeRepopulated() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let request = try query(1200)
        let score = MaiaScore(best: "a8b8", first: "a8b8", rank: 1)
        let old = ["v1", "9334017e4aff32de8be261f8c1a26f4fa0a99dc22aa8494465d7f1c12279f00e",
                   request.moment.position.fen, "", "1200", request.best]
        let key = Data(SHA256.hash(data: Data(old.joined(separator: "\n").utf8))).base64EncodedString()
        try JSONEncoder().encode([key: score]).write(to: file)
        var cache = MaiaScoreCache(file: file)
        #expect(cache.lookup(request) == nil)
        cache.insert(score, for: request)
        cache.flush()
        #expect(MaiaScoreCache(file: file).lookup(request) == score)
    }

    @Test func cacheRebuildsAndDoesNotStoreTheGameOrLevel() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("scores.json")
        let fixtures = MaiaMistakeTests()
        func mistake(_ level: String) throws -> MaiaMistake {
            let item = try fixtures.game(white: level)
            return MaiaMistake(moment: .init(item: item, ply: 2), best: "e2e4")
        }
        let query = try mistake("1739")
        let score = MaiaScore(best: query.best, first: "d2d4", rank: 3)
        var cache = MaiaScoreCache(file: file)
        #expect(cache.lookup(query) == nil)
        cache.insert(score, for: query)
        cache.flush()
        let raw = try String(contentsOf: file, encoding: .utf8)
        #expect(!raw.contains("Alpha") && !raw.contains("1739") && !raw.contains("g2g4"))
        let loaded = MaiaScoreCache(file: file)
        #expect(loaded.lookup(query) == score)
        #expect(try loaded.lookup(mistake("1740")) == nil)
        #expect(loaded.lookup(.init(moment: query.moment, best: "e2e3")) == nil)
        cache.insert(.init(best: query.best, first: "a2a8", rank: 2), for: query)
        #expect(cache.lookup(query) == nil)
        cache.insert(.init(best: query.best, first: "e2e4", rank: 3), for: query)
        #expect(cache.lookup(query) == nil)
        try Data("corrupt".utf8).write(to: file)
        #expect(MaiaScoreCache(file: file).lookup(query) == nil)
    }
}
#endif
