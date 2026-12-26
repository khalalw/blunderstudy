#if os(macOS)
import Foundation
import CryptoKit
import Testing
@testable import TrainerCore

struct MaiaScoreCacheTests {
    private func query(_ level: Int) throws -> MaiaMistake {
        let pgn = """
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

    private let reply = """
    echo 'info depth 1 multipv 1 score cp 0 wdl 0 1000 0 pv a8b8'
    echo 'info depth 1 multipv 2 score cp 0 wdl 0 1000 0 pv a8a7'
    echo 'bestmove a8a7'
    """

    @MainActor @Test func skipsBadPositionsAndKeepsWarmAndNewScoresAfterThreeConsecutiveFailures() async throws {
        let fixture = try MaiaRankingTests.Fixture(go: """
            echo "$elo:$turns" >> "$0.started"
            case "$elo" in
              1202|1205|1206|1207) echo malformed ;;
              1203) exit 1 ;;
              *) \(reply) ;;
            esac
            """)
        defer { fixture.remove() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var cache = MaiaScoreCache(file: file)
        let rows = try (1200...1209).map(query)
        let score = MaiaScore(best: "a8b8", first: "a8b8", rank: 1)
        cache.insert(score, for: rows[0])
        cache.insert(score, for: rows[9])
        cache.flush()
        var published = [[Exercise: MaiaScore]]()
        var input = rows
        input.insert(rows[2], at: 3) // A duplicate must not exhaust the retry limit.
        await cache.collect(input, ranker: MaiaRanker(launcher: fixture.launcher)) { published.append($0) }
        let attempts = try String(contentsOf: fixture.marker, encoding: .utf8).split(separator: "\n")
        #expect(attempts == ["1201:1", "1202:2", "1203:1", "1204:1", "1205:2", "1206:1", "1207:1"])
        func results(_ indices: [Int]) -> [Exercise: MaiaScore] {
            Dictionary(uniqueKeysWithValues: indices.map { (rows[$0].moment.id, score) })
        }
        #expect(published == [results([0, 9]), results([0, 1, 4, 9])])
        var loaded = MaiaScoreCache(file: file)
        #expect(rows.indices.filter { loaded.lookup(rows[$0]) != nil } == [0, 1, 4, 9])

        let repaired = try MaiaRankingTests.Fixture(go: reply)
        defer { repaired.remove() }
        await loaded.collect(rows, ranker: MaiaRanker(launcher: repaired.launcher)) { published.append($0) }
        #expect(published.last == results(Array(rows.indices)))
    }

    @Test func cancellationFlushesCompletedScoresAndStopsBeforeTheNextRequest() async throws {
        let fixture = try MaiaRankingTests.Fixture(go: """
            echo "$elo" >> "$0.started"
            if [ "$elo" = 1200 ]; then
              \(reply)
            fi
            """)
        defer { fixture.remove() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = try (1200...1202).map(query)
        let ranker = MaiaRanker(launcher: fixture.launcher)
        let task = Task {
            var cache = MaiaScoreCache(file: file)
            await cache.collect(rows, ranker: ranker) { scores in #expect(scores.isEmpty) }
        }
        defer { task.cancel() }
        for _ in 0..<300 {
            if (try? String(contentsOf: fixture.marker, encoding: .utf8)) == "1200\n1201\n" { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        await task.value
        #expect(try String(contentsOf: fixture.marker, encoding: .utf8) == "1200\n1201\n")
        let saved = MaiaScoreCache(file: file)
        #expect(saved.lookup(rows[0])?.rank == 1)
        #expect(saved.lookup(rows[1]) == nil)
    }

    @Test func oldLauncherCacheMissesAndCanBeRepopulated() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let request = try query(1200)
        let score = MaiaScore(best: "a8b8", first: "a8b8", rank: 1)
        let old = ["v1", MaiaOpponent.local.sha256, request.moment.position.fen, "", "1200", request.best]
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
