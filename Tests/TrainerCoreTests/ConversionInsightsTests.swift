import Foundation
import Testing
@testable import TrainerCore

struct ConversionInsightsTests {
    private func checked(_ item: LibraryGame, _ scores: [(Int, Int)?]) throws -> GameAnalysis {
        var job = GameAnalysis(item)
        for (ply, pair) in zip(item.playerPlies, scores) {
            guard let (before, after) = pair else { continue }
            let played = item.game.moves[ply]
            let other = item.game.positions[ply].legalMoves.first { $0 != played }
            let best = before == after ? played : try #require(other)
            let move = GameReportTests().move(played: played.uci, best: best.uci, before: before, after: after)
            try job.record(move, at: ply, in: item)
        }
        return job
    }

    @Test func eachQuestionUsesItsOwnFirstPositionBeforeFiltering() async throws {
        let item = try InsightsTests().game("""
        1.e4 {[%clk 0:05:00]} e5 2.Nf3 {[%clk 0:02:00]} Nc6
        3.Bb5 {[%clk 0:00:59]} a6 4.Ba4 {[%clk 0:00:05]} Nf6 5.O-O Be7 6.Re1
        """, id: 1, clock: "600+0", result: "0-1")
        let job = try checked(item, [(1000, 1000), (1900, 1600), (1950, 1050),
                                     (80, 80), (1990, 900), (1990, 1990)])
        let pool = MaterialPool(item)
        func rows(_ clock: ConversionInsights.Clock? = nil) async -> [ConversionInsights.Row] {
            let report = await ConversionInsights(items: [item, item], analyses: [item.id: job], practice: Practice(),
                                                  pool: pool, clock: clock)
            #expect(report.games == 1 && report.evaluated == 1)
            return report.rows
        }
        let all = await rows()
        #expect(all.map(\.id) == [.conversion, .resilience, .recovery])
        #expect(all.map(\.resolved) == [1, 1, 1])
        #expect(all.map(\.successes) == [0, 0, 1])
        #expect(all.map { $0.examples.first?.moment.ply } == [2, 6, 4])
        #expect(all.last?.examples.first?.regained?.ply == 8)
        #expect(all.allSatisfy { $0.rate == nil })
        let times = ConversionInsights.Clock.options(for: pool)
        let five = await rows(times[0])
        #expect(five.map(\.resolved) == [1, 0, 0])
        let two = await rows(times[1])
        #expect(two.map(\.successes) == [0, 0, 1])
        let low = await rows(try #require(times.first { $0.label == "Under 10 s" }))
        #expect(low.allSatisfy { $0.examples.isEmpty })
    }

    @Test(arguments: ["1-0", "0-1", "1/2-1/2"])
    func outcomesUseBlackPerspectiveIncludingUntimedGames(result: String) async throws {
        let item = try InsightsTests().game("1.e4 e5 2.Nf3 Nc6", id: 2, side: .black, clock: "-", result: result)
        let job = try checked(item, [(100, 100), (1900, 1900)])
        let pool = MaterialPool(item)
        let report = await ConversionInsights(items: [item], analyses: [item.id: job], practice: Practice(), pool: pool,
                                              side: .black, clock: ConversionInsights.Clock.options(for: pool).last)
        #expect(report.rows.map(\.successes) == [result == "0-1" ? 1 : 0, result != "1-0" ? 1 : 0, 0])
        #expect(report.rows[1].examples.first?.moment.ply == 1)
        #expect(report.rows[1].examples.first?.time == nil)
    }

    @Test func recoveryRequiresEvidenceInsteadOfTheFinalResult() async throws {
        let item = try InsightsTests().game("1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5", id: 1)
        func row(_ scores: [(Int, Int)?], practice: Practice = Practice()) async throws -> ConversionInsights.Row {
            let job = try checked(item, scores)
            let report = await ConversionInsights(items: [item], analyses: [item.id: job], practice: practice,
                                                  pool: MaterialPool(item))
            return try #require(report.rows.last)
        }
        let slip = (1900, 1000), even = (1000, 1000), win = (1900, 1900)
        let unknown = try await row([slip, nil, even])
        #expect(unknown.unknown == 1 && unknown.resolved == 0)
        let never = try await row([slip, even, even])
        #expect(never.successes == 0 && never.resolved == 1)
        let recovered = try await row([slip, nil, win])
        #expect(recovered.successes == 1 && recovered.unknown == 0)
        var practice = Practice()
        practice.toggleFinding(.skill(.opening), at: .game(item.id, 4))
        let disputed = try await row([slip, even, win], practice: practice)
        #expect(disputed.unknown == 1)
        practice.toggleFinding(.conversion, at: .game(item.id, 0))
        let excluded = try await row([slip, even, win], practice: practice)
        #expect(excluded.examples.isEmpty)
    }

    @Test func filtersScopeGamesAndKeepTheFirstPhase() async throws {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let fixture = InsightsTests()
        let moves = "1.e4 a5 2.Nf3" + InsightsTests.intoMiddlegame
        let sample = try (0..<10).map {
            try fixture.game(moves, id: 100 + $0, end: now.addingTimeInterval(-Double($0)))
        }
        let other = try fixture.game(moves, id: 110, clock: "600+0", end: now)
        let old = try fixture.game(moves, id: 111, end: now.addingTimeInterval(-8 * 86400))
        let items = sample + [sample[0], other, old]
        var jobs = [String: GameAnalysis]()
        for item in items {
            var scores = [(Int, Int)?](repeating: nil, count: item.playerPlies.count)
            scores[1] = (1950, 1950)
            scores[10] = (1950, 1000)
            scores[11] = (900, 900)
            scores[12] = (1900, 1900)
            jobs[item.id] = try checked(item, scores)
        }
        func report(_ phase: Skill?, _ side: BoardPerspective = .white) async -> ConversionInsights {
            await ConversionInsights(items: items, analyses: jobs, practice: Practice(), pool: MaterialPool(sample[0]),
                                     days: 7, side: side, phase: phase, now: now)
        }
        let all = await report(nil)
        #expect(all.games == 10 && all.evaluated == 10)
        #expect(all.rows.first?.rate == 1)
        #expect(all.rows.first?.examples.map { $0.moment.item.id } == sample.map(\.id))
        let middle = await report(.middle)
        #expect(middle.rows.map(\.resolved) == [0, 0, 10])
        #expect(middle.rows.last?.rate == 1)
        let black = await report(nil, .black)
        #expect(black.games == 0)
    }
}
