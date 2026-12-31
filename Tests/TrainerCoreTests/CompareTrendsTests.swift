import Foundation
import Testing
@testable import TrainerCore

struct CompareTrendsTests {
    private let now = Date(timeIntervalSince1970: 1_795_000_000)

    @Test func cancelledReportDoesNotPublishAPartialTrend() async throws {
        let item = try InsightsTests().game("1.e4 c5", id: 1, end: now)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await CompareInsights.Trends(items: [item], analyses: [:], practice: Practice(),
                                                pool: MaterialPool(item), metric: .score, filter: .init(),
                                                period: .week, now: now)
        }
        let report = await task.value
        #expect(report.points.isEmpty)
    }

    @Test func localCalendarBoundariesRetainEmptyPeriodsAndExcludeUnmatchedGames() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let instant = try #require(calendar.date(from: .init(year: 2026, month: 3, day: 11, hour: 12)))
        func game(_ id: Int, _ date: String = "?", _ time: String = "?", black: Bool = false,
                  clock: String = "600", rating: Int = 1600, moves: String = "1.e4 c5") throws -> LibraryGame {
            let pgn = """
            [White "\(black ? "Guest \(id)" : "Student")"]
            [Black "\(black ? "Student" : "Guest \(id)")"]
            [WhiteElo "\(black ? rating : 1400)"]
            [BlackElo "\(black ? 1400 : rating)"]
            [TimeControl "\(clock)"]
            [EndDate "\(date)"]
            [EndTime "\(time)"]
            [Timezone "UTC"]

            \(moves) 1-0
            """
            return LibraryGame(game: try #require(PGN.parse(Data(pgn.utf8)).games.first),
                               side: black ? .black : .white, imported: instant)
        }
        let items = try [
            game(1, "2025.10.01", "03:59:59"), game(2, "2025.10.01", "04:00:00"),
            game(3, "2025.12.22", "04:59:59"), game(4, "2025.12.22", "05:00:00"),
            game(5, "2026.03.09", "03:59:59"), game(6, "2026.03.09", "04:00:00"),
            game(7, "2026.03.11", "16:00:00"), game(8, "2026.03.11", "16:00:01"),
            game(9), game(10, black: true), game(11, clock: "300"), game(12, rating: 1400), game(13, moves: "1.d4 d5")
        ]
        var filter = CompareInsights.Filter(phase: .end, endgameType: .minor, period: .priorWeek,
                                            material: .behind, opponent: .higher)
        filter.opening = "Sicilian Defense"
        filter.side = .white
        func trends(_ period: ReportPeriod) async -> CompareInsights.Trends {
            await CompareInsights.Trends(items: items + [items[5], items[8]], analyses: [:], practice: Practice(),
                                         pool: MaterialPool(items[0]), metric: .score, filter: filter, period: period,
                                         now: instant, calendar: calendar)
        }
        let weekly = await trends(.week), monthly = await trends(.month)
        #expect(weekly.undated == 1 && monthly.undated == 1)
        #expect(weekly.points.map(\.sample.games) == [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2])
        #expect(monthly.points.map(\.sample.games) == [1, 0, 2, 0, 0, 3])
        #expect(weekly.points.first?.id == items[3].game.playedAt && monthly.points.first?.id == items[1].game.playedAt)
        let current = try #require(weekly.points.last)
        #expect(current.interval.start == items[5].game.playedAt)
        #expect(current.sample.examples.map(\.moment.item.id) == [items[6].id, items[5].id])
        let previous = try #require(weekly.points.dropLast().last)
        #expect(previous.interval.duration == 167 * 3600 && previous.interval.end == current.id)
        #expect(weekly.points.allSatisfy { $0.sample.value == nil && $0.lower == nil && $0.upper == nil })
    }

    @Test func onlyTheSelectedEndgameTypeContributesToTheRangeAndExamples() async throws {
        let games = try (1...20).map { try CompareDimensionsTests().changingEndgame($0) }
        let instant = try #require(games.first?.game.playedAt)
        var jobs = [String: GameAnalysis]()
        for (index, item) in games.enumerated() {
            var job = GameAnalysis(item)
            for ply in [1, 3] where ply == 1 || index < 19 {
                let played = item.game.moves[ply].uci
                let missed = (index < 10) == (ply == 1)
                let best = missed ? (ply == 1 ? "a2a3" : "b2b3") : played
                let move = GameReportTests().move(played: played, best: best, before: 1000, after: missed ? 500 : 1000)
                try job.record(move, at: ply, in: item)
            }
            jobs[item.id] = job
        }
        let pool = MaterialPool(games[0])
        let rook = CompareInsights.Filter(phase: .end, endgameType: .rook)
        let pawn = CompareInsights.Filter(phase: .end, endgameType: .pawn)
        let report = await CompareInsights(items: games, analyses: jobs, practice: Practice(), pool: pool,
                                           metric: .misses, a: rook, b: pawn, now: instant)
        #expect(report.gap?.assessment == .tooFew && report.sharedGames == 20)
        for (filter, sample) in [(rook, report.a), (pawn, report.b)] {
            let trends = await CompareInsights.Trends(items: games, analyses: jobs, practice: Practice(), pool: pool,
                                                      metric: .misses, filter: filter, period: .month, now: instant)
            let point = try #require(trends.points.last)
            #expect(point.sample.examples.map(\.id) == sample.examples.map(\.id))
            #expect(point.sample.games == 20 && point.contributors == (filter == rook ? 20 : 19))
            #expect(point.sample.value == (filter == rook ? 0.5 : 9.0 / 19))
            #expect((point.lower != nil && point.upper != nil) == (filter == rook))
        }
    }

    @Test func extremeScoresAndSmallSamplesRetainCountsWithoutRanges() async throws {
        for (total, wins) in [(9, 5), (19, 10), (20, 0), (20, 20)] {
            let games = try (0..<total).map {
                try InsightsTests().game("1.e4 e5", id: $0 + 1, result: $0 < wins ? "1-0" : "0-1", end: now)
            }
            let report = await CompareInsights.Trends(items: games, analyses: [:], practice: Practice(),
                                                     pool: MaterialPool(games[0]), metric: .score, filter: .init(),
                                                     period: .month, now: now)
            let point = try #require(report.points.last)
            #expect(point.contributors == total && point.sample.examples.count == total)
            #expect(point.sample.value == (total < 10 ? nil : Double(wins) / Double(total)))
            #expect(point.lower == nil && point.upper == nil)
        }
    }

    @Test func everyMeasureMatchesCompareAndResamplesWholeGames() async throws {
        let games = try (1...21).map {
            try InsightsTests().game("1.e4 b5 2.d3 h5 3.g4 f5 4.e5 Nc6 5.g5", id: $0,
                                    result: $0 > 10 ? "1-0" : "0-1", end: now)
        }
        var jobs = [String: GameAnalysis]()
        for (index, item) in games.prefix(20).enumerated() {
            var job = GameAnalysis(item)
            let missed = index < 10
            // The first ten games have four opening misses each. The next ten have one sound choice.
            for ply in (missed ? [0, 1, 2, 4, 6, 8] : [1, 2, 8]) {
                let played = item.game.moves[ply]
                let bad = missed || ply == 1
                let other = item.game.positions[ply].legalMoves.first { $0 != played }
                let best = bad ? try #require(other) : played
                let cp = ply == 1 ? 0 : 300
                func line(_ score: Int, _ move: Move) throws -> SearchLine {
                    try #require(SearchLine("info depth 18 score cp \(score) wdl 0 1000 0 pv \(move.uci)"))
                }
                let pair = try ReviewStanding(Comparison(best: line(cp, best), played: line(bad ? cp - 300 : cp, played),
                                                         practiceTolerance: false))
                var result = GameReportTests().move(played: played.uci, best: best.uci, before: 1000 + cp,
                                                    after: bad ? 700 + cp : 1000 + cp).assessment
                result.reviewEvidence = ReviewEvidence(early: pair, late: pair, playedWasBest: !bad)
                let review = ReviewedMove(assessment: result, engine: "Fixture", checked: .now)
                if ply == 1 { try job.recordReply(review, at: ply, in: item) }
                else { try job.record(review, at: ply, in: item) }
            }
            jobs[item.id] = job
        }
        let pool = MaterialPool(games[0])
        let filter = CompareInsights.Filter(phase: .opening, material: .even, opponent: .unknown)
        func trends(_ metric: CompareInsights.Metric, _ items: [LibraryGame]) async -> CompareInsights.Trends {
            await CompareInsights.Trends(items: items, analyses: jobs, practice: Practice(), pool: pool,
                                         metric: metric, filter: filter, period: .week, now: now)
        }
        for metric in CompareInsights.Metric.allCases {
            let report = await trends(metric, games)
            let point = try #require(report.points.last)
            let comparison = await CompareInsights(items: games, analyses: jobs, practice: Practice(), pool: pool,
                                                   metric: metric, a: filter, b: filter, now: now)
            #expect(point.sample.value == comparison.a.value && point.sample.counts == comparison.a.counts)
            #expect(point.sample.coverage == comparison.a.coverage)
            #expect(point.sample.examples.map(\.id) == comparison.a.examples.map(\.id))
            #expect(point.contributors == (metric == .score ? 21 : 20))
            let lower = try #require(point.lower), upper = try #require(point.upper)
            let value = try #require(point.sample.value)
            #expect(lower < value && upper > value)
            let repeatReport = await trends(metric, Array(games.reversed()))
            #expect(repeatReport.points.last?.lower == lower && repeatReport.points.last?.upper == upper)
            if metric == .misses || metric == .loss {
                let scale = metric == .misses ? 1.0 : ReviewEvaluation.winPercent(300) - 50
                #expect(abs(value / scale - 0.8) < 0.0001)
                // Drawing individual moves instead gives a substantially narrower interval.
                #expect(lower / scale < 0.66 && upper / scale > 0.89)
            }
        }
        jobs[games[19].id] = nil
        let thin = await trends(.misses, games)
        let point = try #require(thin.points.last)
        #expect(point.sample.games == 21 && point.sample.examples.count == 49 && point.contributors == 19)
        #expect(point.sample.value != nil && point.lower == nil && point.upper == nil)
    }
}
