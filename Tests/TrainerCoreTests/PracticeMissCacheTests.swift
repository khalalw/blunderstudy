import Foundation
import Testing
@testable import TrainerCore

struct PracticeMissCacheTests {
    private let board = Position()
    private let miss = Assessment(best: "e2e4", bestLine: ["e2e4", "e7e5"], playedLine: ["d2d4", "d7d5"],
                                  verdict: "Miss", detail: "", stable: true, grade: .miss,
                                  searchProfile: .init(.standard), comparisonBudgets: [200_000, 600_000],
                                  puzzleFeedback: .strongerMove)

    private func key(_ policy: PracticeMissCache.Policy = .puzzle, solution: String = "e2e4",
                     played: String = "d2d4") throws -> PracticeMissCache.Key {
        let request = try EngineAnalysis.request(URL(fileURLWithPath: "/bin/sh"), board.fen, [], played,
                                                 puzzleSolution: solution)
        return .init(search: request, policy: policy)
    }

    @Test func onlyCompatibleVerifiedMissesAreReusable() async throws {
        let cache = PracticeMissCache()
        let move = try #require(board.parse("d4"))
        let valid = try key()
        await cache.update(valid, with: miss, on: board, for: move)
        #expect(await cache.lookup(valid, on: board, for: move) == miss)
        for different in try [key(.mixed), key(.plans), key(.review), key(.reference),
                              key(solution: "g1f3"), key(played: "b1c3")] {
            #expect(await cache.lookup(different, on: board, for: move) == nil)
        }
        #expect(await cache.lookup(valid, on: board.playing(move), for: move) == nil)
        var incomplete = miss
        incomplete.comparisonBudgets = [200_000]
        var sound = miss
        sound.grade = .sound
        let unclear = Assessment(best: miss.best, bestLine: miss.bestLine, playedLine: miss.playedLine,
                                 verdict: "Unclear", detail: "", stable: false)
        for invalid in [incomplete, sound, unclear] {
            await cache.update(valid, with: invalid, on: board, for: move)
            #expect(await cache.lookup(valid, on: board, for: move) == nil)
        }
        var deep = miss
        deep.comparisonBudgets = [600_000, 1_200_000]
        await cache.update(valid, with: deep, on: board, for: move)
        #expect(await cache.lookup(valid, on: board, for: move) == deep)
    }

    #if os(macOS)
    @Test func diskCacheIsBoundToEngineAndSurvivesDamageByFallingBack() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let move = try #require(board.parse("d4"))
        let valid = try key()
        func open(_ byte: UInt8 = 1) -> PracticeMissCache {
            PracticeMissCache(directory: folder, digest: Data(repeating: byte, count: 32))
        }
        await open().update(valid, with: miss, on: board, for: move)
        #expect(await open().lookup(valid, on: board, for: move) == miss)
        #expect(await open(2).lookup(valid, on: board, for: move) == nil)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let file = try #require(files.first)
        let data = try Data(contentsOf: file)
        #expect(data.range(of: Data(board.fen.utf8)) == nil)
        #expect(data.range(of: Data(valid.search.executable.path.utf8)) == nil)
        for damage in [Data(data.dropLast()), Data(repeating: 32, count: 70_000)] {
            try damage.write(to: file)
            #expect(await open().lookup(valid, on: board, for: move) == nil)
        }
        await open().update(valid, with: miss, on: board, for: move)
        #expect(await open().lookup(valid, on: board, for: move) == miss)
        var changed = miss
        changed.grade = .sound
        await open().update(valid, with: changed, on: board, for: move)
        #expect(await open().lookup(valid, on: board, for: move) == nil)
    }
    #endif
}
