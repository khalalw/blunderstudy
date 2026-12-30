import Foundation
import Testing
@testable import TrainerCore

struct ReviewSearchTests {
    typealias Key = ReviewSearchCache.Key

    private func key(_ nodes: Int = 20_000, moves: [String] = [], history: String = "",
                     profile: AnalysisProfile = .init(.standard)) -> Key {
        Key(position: "position fen " + Position().fen + history, profile: profile, nodes: nodes, allowed: moves)
    }

    private func line(_ move: String = "e2e4") throws -> SearchLine {
        try #require(SearchLine("info depth 10 score cp 20 wdl 100 900 0 pv " + move))
    }

    @Test func historyRestrictionsBudgetSettingsAndEviction() async throws {
        let cache = ReviewSearchCache(capacity: 5)
        let result = try line()
        let board = Position()
        let repeated = key(history: " moves g1f3 g8f6 f3g1 f6g8")
        let keys = [key(), key(200_000), key(moves: [result.root]), repeated, key(profile: .init(.quick))]
        for entry in keys { _ = try await cache.line(for: entry, on: board) { result } }
        #expect(await cache.searches == 5)
        _ = try await cache.line(for: key(), on: board) { throw CancellationError() }
        #expect(await cache.hits == 1)
        _ = try await cache.line(for: key(600_000), on: board) { result }
        _ = try await cache.line(for: key(), on: board) { result }
        #expect(await cache.searches == 7)
    }

    @Test func invalidAndCancelledResultsAreNeverPublished() async throws {
        let cache = ReviewSearchCache()
        let result = try line(), illegal = try line("e7e5")
        let board = Position()
        for (entry, invalid) in [(key(), illegal), (key(moves: ["d2d4"]), result)] {
            await #expect(throws: EngineProbe.Failure.invalidResponse) {
                try await cache.line(for: entry, on: board) { invalid }
            }
        }
        let cancelled = Task {
            try await cache.line(for: key(), on: board) {
                withUnsafeCurrentTask { $0?.cancel() }
                return result
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        _ = try await cache.line(for: key(), on: board) { result }
        #expect(await cache.searches == 4)
        #expect(await cache.hits == 0)
    }

    @Test func overlappingRequestsShareASearchAndWaitingCanBeCancelled() async throws {
        let cache = ReviewSearchCache()
        let result = try line(), entry = key(), board = Position()
        let (signal, start) = AsyncStream<Void>.makeStream()
        let (gate, finish) = AsyncStream<Void>.makeStream()
        let owner = Task {
            try await cache.line(for: entry, on: board) {
                start.finish()
                for await _ in gate {}
                return result
            }
        }
        for await _ in signal {}
        let cancelled = Task { try await cache.line(for: entry, on: board) { result } }
        let waiting = Task { try await cache.line(for: entry, on: board) { result } }
        await Task.yield()
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        finish.finish()
        let first = try await owner.value, second = try await waiting.value
        #expect(first == second)
        #expect(await cache.searches == 1)
        #expect(await cache.hits == 1)
    }

    @MainActor @Test func engineChangeDropsReuse() {
        let engine = LocalEngine()
        let first = engine.reviewCache
        engine.disconnect()
        #expect(engine.reviewCache !== first)
    }
}
