import Foundation
import Testing
@testable import TrainerCore

struct CompareInsightsTests {
    private let fixture = InsightsTests()
    private let moves = "1.e4 {[%clk 0:05:00]} e5 2.Nf3 {[%clk 0:02:00]} Nc6 3.Bc4 Bc5 4.c3 Nf6 5.d3"

    @Test func adjacentPeriodsAreDisjointAndPoolBound() async throws {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let undated = try fixture.game(moves, id: 50)
        let periods: [(Int, CompareInsights.Period, CompareInsights.Period)] =
            [(7, .week, .priorWeek), (30, .month, .priorMonth), (90, .quarter, .priorQuarter)]
        for (days, current, prior) in periods {
            let seconds = days * 86400
            let ages = [0, seconds, seconds + 1, 2 * seconds, 2 * seconds + 1, -1]
            let games = try ages.enumerated().map { i, age in
                try fixture.game(moves, id: i + 1, end: now.addingTimeInterval(-Double(age)))
            }
            let other = try fixture.game(moves, id: 10, clock: "300+0", end: now)
            var a = CompareInsights.Filter(), b = CompareInsights.Filter()
            a.period = current
            b.period = prior
            let report = await CompareInsights(items: games + [other, games[0]], analyses: [:], practice: Practice(),
                                               pool: MaterialPool(games[0]), metric: .score, a: a, b: b, now: now)
            #expect(report.sharedGames == 0)
            #expect(report.a.examples.map(\.moment.item.id) == [games[0].id, games[1].id])
            #expect(report.b.examples.map(\.moment.item.id) == [games[2].id, games[3].id])
            #expect(!current.includes(undated.game, now: now) && !prior.includes(undated.game, now: now))
        }
    }

    @Test func scoreUsesWholeGamesAndShowsOverlapAcrossColorAndFamily() async throws {
        let games = try (0...10).map { index in
            let black = index == 9
            let line = index == 10 ? "1.e4 c5" : moves
            let result = index < 6 || black ? "1-0" : index == 6 ? "1/2-1/2" : "0-1"
            let pgn = """
            [White "\(black ? "Guest" : "Student")"]
            [Black "\(black ? "Student" : "Guest \(index)")"]
            [TimeControl "600+0"]

            \(line) \(result)
            """
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            return LibraryGame(game: game, side: black ? .black : .white, imported: .now)
        }
        let pool = MaterialPool(games[0])
        #expect(CompareInsights.families(in: games, pool: pool) == ["Italian Game", "Sicilian Defense"])
        var a = CompareInsights.Filter(phase: .end)
        a.clock = ConversionInsights.Clock.options(for: pool).first
        a.opening = "Italian Game"
        var b = a
        b.side = .white
        let report = await CompareInsights(items: games, analyses: [:], practice: Practice(),
                                           pool: pool, metric: .score, a: a, b: b)
        #expect(report.a.games == 10 && report.a.value == 0.65)
        #expect(report.sharedGames == 9 && report.b.games == 9 && report.b.value == nil)
        #expect(report.a.examples.allSatisfy { $0.moment.ply == 8 })
    }

    @Test func missAndLossSamplesUseGradedChoicesAndSeparateEvidence() async throws {
        let items = try (1...3).map { try fixture.game(moves, id: $0) }
        var jobs = [String: GameAnalysis]()
        for item in items {
            var job = GameAnalysis(item)
            for ply in item.playerPlies {
                let played = item.game.moves[ply].uci
                let best = ply == 0 ? "d2d4" : played
                var result = GameReportTests().move(played: played, best: best, before: 1000,
                                                    after: ply == 0 ? 550 : 1000).assessment
                if ply != 8 {
                    func standing(_ cp: Int) throws -> ReviewStanding {
                        let top = try #require(SearchLine("info depth 18 score cp 0 wdl 100 800 100 pv \(best)"))
                        let actual = try #require(SearchLine("info depth 18 score cp \(cp) wdl 0 550 450 pv \(played)"))
                        return ReviewStanding(Comparison(best: top, played: ply == 0 ? actual : top, practiceTolerance: false))
                    }
                    result.reviewEvidence = try ReviewEvidence(early: standing(-200), late: standing(-300),
                                                               playedWasBest: played == best)
                }
                try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: ply, in: item)
            }
            jobs[item.id] = job
        }
        let pool = MaterialPool(items[0])
        var practice = Practice()
        practice.toggleFinding(.skill(.opening), at: .game(items[2].id, 2))
        practice.toggleFinding(.skill(.opening), at: .game(items[2].id, 4))
        func compare(_ metric: CompareInsights.Metric, _ count: Int) async -> CompareInsights {
            var b = CompareInsights.Filter(phase: .opening)
            b.clock = ConversionInsights.Clock.options(for: pool).first
            return await CompareInsights(items: Array(items.prefix(count)), analyses: jobs, practice: practice,
                                         pool: pool, metric: metric, a: .init(), b: b)
        }
        let thin = await compare(.misses, 2)
        #expect(thin.a.examples.count == 10 && thin.a.value == nil)
        let misses = await compare(.misses, 3)
        #expect(misses.a.value == 3.0 / 13 && misses.b.examples.count == 2)
        #expect(misses.b.examples.allSatisfy { $0.moment.ply == 2 && $0.time == 30_000 })
        let losses = await compare(.loss, 3)
        #expect(losses.a.examples.count == 10 && losses.a.examples.allSatisfy { $0.moment.ply != 8 })
        let value = try #require(losses.a.value)
        #expect(abs(value - 0.3 * (50 - ReviewEvaluation.winPercent(-200))) < 0.0001)
        #expect(losses.b.value == nil)
    }

    @Test func conversionAndTacticsLinkToThePlayersTurnAndMatchTheirReports() async throws {
        let items = try (0..<10).map { try fixture.game(moves, id: $0 + 1, result: $0 < 6 ? "1-0" : "0-1") }
        var jobs = [String: GameAnalysis]()
        for item in items {
            var job = GameAnalysis(item)
            let reviews = GameReportTests()
            try job.recordReply(reviews.move(played: "e7e5", best: "c7c5", before: 1000, after: 100), at: 1, in: item)
            try job.record(reviews.move(played: "g1f3", best: "g1f3", before: 1900, after: 1900), at: 2, in: item)
            try job.record(reviews.move(played: "f1c4", best: "f1c4", before: 1900, after: 1900), at: 4, in: item)
            jobs[item.id] = job
        }
        let pool = MaterialPool(items[0]), practice = Practice()
        let conversion = await ConversionInsights(items: items, analyses: jobs, practice: practice, pool: pool)
        let tactics = await TacticalInsights(items: items, analyses: jobs, practice: practice, pool: pool)
        for metric in [CompareInsights.Metric.conversion, .tactics] {
            let report = await CompareInsights(items: items, analyses: jobs, practice: practice, pool: pool,
                                               metric: metric, a: .init(phase: .opening), b: .init(phase: .middle))
            let expected = metric == .conversion ? conversion.rows.first?.rate : tactics.yourReplies.fullRate
            #expect(expected != nil && report.a.value == expected)
            #expect(report.a.examples.count == 10 && report.b.examples.isEmpty)
            #expect(report.a.examples.allSatisfy { $0.moment.ours && $0.moment.ply == 2 && $0.time == 30_000 })
        }
    }
}
