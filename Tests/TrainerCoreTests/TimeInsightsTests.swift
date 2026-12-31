import Foundation
import Testing
@testable import TrainerCore

struct TimeInsightsTests {
    private func checked(_ item: LibraryGame) throws -> GameAnalysis {
        var job = GameAnalysis(item)
        for ply in item.playerPlies {
            let move = item.game.moves[ply].uci
            let review = GameReportTests().move(played: move, best: move, before: 1100, after: 1100)
            try job.record(review, at: ply, in: item)
        }
        return job
    }

    @Test func onlyCountsTheSelectedPoolPeriodAndColor() throws {
        let fixture = InsightsTests()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let start = now.addingTimeInterval(-7 * 86400)
        let first = try fixture.game("1.e4 e5", id: 1, clock: "300+0", end: start)
        let other = try fixture.game("1.e4 e5", id: 2, clock: "300+2", end: now)
        let early = try fixture.game("1.e4 e5", id: 3, clock: "300", end: start.addingTimeInterval(-1))
        let future = try fixture.game("1.e4 e5", id: 4, clock: "300", end: now.addingTimeInterval(1))
        let unknownRating = try fixture.game("1.e4 e5", id: 5, clock: "300")
        let pgn = """
        [Link "https://www.chess.com/game/live/6"]
        [White "Student"]
        [Black "Opponent"]
        [TimeControl "300"]
        [Rated "yes"]

        1.e4 e5 1-0
        """
        let undated = LibraryGame(game: try #require(PGN.parse(Data(pgn.utf8)).games.first), side: .white, imported: now)
        func count(days: Int?, side: BoardPerspective?) -> Int {
            TimeInsights(items: [first, other, early, future, unknownRating, undated], analyses: [:], practice: Practice(),
                         pool: MaterialPool(first), days: days, side: side, metric: .remaining, now: now).games
        }
        #expect(count(days: 7, side: .white) == 1)
        #expect(count(days: 7, side: .black) == 0)
        #expect(count(days: nil, side: nil) == 3)
    }

    @Test func timeLeftUsesTheClockBeforeEachChoice() throws {
        let item = try InsightsTests().game("""
        1.e4 {[%clk 0:02:00]} e5 2.Nf3 {[%clk 0:01:59.99]} Nc6
        3.Bb5 {[%clk 0:01:00]} a6 4.Ba4 {[%clk 0:00:59.99]} Nf6
        5.O-O {[%clk 0:00:30]} Be7 6.Re1 {[%clk 0:00:29.99]} b5
        7.Bb3 {[%clk 0:00:10]} d6 8.c3 {[%clk 0:00:09.99]} O-O 9.h3
        """, id: 1, clock: "300")
        let report = TimeInsights(items: [item], analyses: [item.id: try checked(item)], practice: Practice(),
                                  pool: MaterialPool(item), metric: .remaining)
        #expect(report.total == 9 && report.missingClock == 1 && report.graded == 8)
        #expect(report.buckets.map { $0.examples.map(\.time) } == [
            [12000], [6000, 11999], [3000, 5999], [1000, 2999], [999]
        ])
        #expect(report.buckets.last?.examples.first?.id == .game(item.id, 16))
        #expect(report.buckets.allSatisfy { $0.rate == nil })
    }

    @Test func tenMinuteClockSplitsAtFiveAndTwoMinutes() throws {
        let item = try InsightsTests().game("""
        1.e4 {[%clk 0:05:00]} e5 2.Nf3 {[%clk 0:04:59.99]} Nc6
        3.Bb5 {[%clk 0:02:00]} a6 4.Ba4 {[%clk 0:01:59.99]} Nf6 5.O-O
        """, id: 1, clock: "600+0")
        let pool = MaterialPool(item)
        let empty = TimeInsights(items: [], analyses: [:], practice: Practice(), pool: pool, metric: .remaining)
        let report = TimeInsights(items: [item], analyses: [item.id: try checked(item)], practice: Practice(),
                                  pool: pool, metric: .remaining)
        #expect(report.buckets.map(\.label) == ["5 min or more", "2 to under 5 min", "1 to under 2 min",
                                                "30 to under 60 s", "10 to under 30 s", "Under 10 s"])
        #expect(empty.buckets.map(\.label) == report.buckets.map(\.label))
        #expect(report.buckets.map { $0.examples.map(\.time) } == [[30000], [12000, 29999], [11999], [], [], []])
        let spent = TimeInsights(items: [item], analyses: [:], practice: Practice(), pool: pool, metric: .spent)
        #expect(spent.buckets.map(\.label) == ["Under 1 s", "1 to under 3 s", "3 to under 10 s",
                                               "10 to under 30 s", "30 s or more"])
    }

    @Test(arguments: ["300+0", "180+2", "300+30", "600+bad", "?", "-"])
    func shortOrUnreadableClocksKeepFiveRanges(clock: String) throws {
        let item = try InsightsTests().game("1.e4 e5", id: 1, clock: clock)
        let report = TimeInsights(items: [item], analyses: [:], practice: Practice(),
                                  pool: MaterialPool(item), metric: .remaining)
        #expect(report.buckets.map(\.label) == ["2 min or more", "1 to under 2 min", "30 to under 60 s",
                                                "10 to under 30 s", "Under 10 s"])
    }

    @Test func groupBaseAloneDeterminesTheNumberOfRanges() throws {
        let missing = try GameReportTests().example(side: .white)
        let longer = try InsightsTests().game("1.e4 e5", id: 1, clock: "301+2")
        for (group, count) in [(missing, 5), (longer, 6)] {
            let report = TimeInsights(items: [], analyses: [:], practice: Practice(),
                                      pool: MaterialPool(group), metric: .remaining)
            #expect(report.buckets.count == count)
        }
    }

    @Test func clockChargesIncludeZeroAndKeepExactBoundaries() throws {
        let item = try InsightsTests().game("""
        1.e4 {[%clk 0:03:00]} c5 2.Nf3 {[%clk 0:03:00]} d6
        3.d4 {[%clk 0:02:59.01]} cxd4 4.Nxd4 {[%clk 0:02:58.01]} Nf6
        5.Nc3 {[%clk 0:02:55.02]} a6 6.Bg5 {[%clk 0:02:52.02]} e6
        7.f4 {[%clk 0:02:42.03]} Be7 8.Qf3 {[%clk 0:02:32.03]} Qc7
        9.O-O-O {[%clk 0:02:02.04]} Nbd7 10.g4 {[%clk 0:01:32.04]}
        """, id: 1, clock: "300+0")
        let report = TimeInsights(items: [item], analyses: [item.id: try checked(item)], practice: Practice(),
                                  pool: MaterialPool(item), side: .white, phase: .opening, metric: .spent)
        #expect(report.total == 10 && report.missingClock == 1)
        #expect(report.buckets.map { $0.examples.map(\.time) } == [
            [99, 0], [299, 100], [999, 300], [2999, 1000], [3000]
        ])
    }

    @Test func blackIncrementAndMissingFinalCharge() throws {
        let black = try InsightsTests().game("""
        1.e4 {[%clk 0:04:40]} c5 {[%clk 0:00:45]} 2.Nf3 d6 {[%clk 0:00:44]} 3.d4 cxd4 {[%clk 0:00:42]}
        """, id: 1, side: .black, clock: "300+2")
        let white = try InsightsTests().game("1.e4 c5", id: 2, clock: "300+2")
        var job = try checked(black)
        let reply = GameReportTests().move(played: "g1f3", best: "b1c3", before: 1100, after: 700)
        try job.recordReply(reply, at: 2, in: black)
        func report(_ metric: TimeInsights.Metric) -> TimeInsights {
            TimeInsights(items: [black, white], analyses: [black.id: job], practice: Practice(),
                         pool: MaterialPool(black), side: .black, metric: metric)
        }
        let left = report(.remaining)
        #expect(left.games == 1 && left.total == 3 && left.graded == 2)
        #expect(left.buckets[2].examples.map(\.time) == [4400, 4500])
        let spent = report(.spent)
        #expect(spent.graded == 1 && spent.missingClock == 2)
        #expect(spent.buckets[2].examples.first?.time == 300)
        #expect(spent.buckets[2].examples.first?.id == .game(black.id, 3))
        #expect(spent.buckets[2].misses == 0)
    }

    @Test func supportNeedsGradedChoicesAcrossDistinctGames() throws {
        let items = try (1...3).map { id in
            try InsightsTests().game("""
            1.e4 {[%clk 0:04:50]} e5 2.Nf3 {[%clk 0:04:40]} Nc6 3.Bb5 {[%clk 0:04:30]} a6
            4.Ba4 {[%clk 0:04:20]} Nf6 5.O-O {[%clk 0:04:10]} Be7 6.Re1
            """, id: id, clock: "300", end: Date(timeIntervalSince1970: 1_700_000_000 + Double(id)))
        }
        var jobs = [items[0].id: try checked(items[0]), items[1].id: try checked(items[1])]
        func report() -> TimeInsights {
            TimeInsights(items: items + items, analyses: jobs, practice: Practice(),
                         pool: MaterialPool(items[0]), metric: .remaining)
        }
        let partial = report()
        #expect(partial.games == 3 && partial.total == 18 && partial.missingClock == 3)
        #expect(partial.graded == 10 && partial.ungraded == 5)
        #expect(partial.buckets[0].games == 2 && partial.buckets[0].rate == nil)
        let newest = items[2]
        var job = GameAnalysis(newest)
        let miss = GameReportTests().move(played: "g1f3", best: "b1c3", before: 1100, after: 700)
        try job.record(miss, at: 2, in: newest)
        jobs[newest.id] = job
        let group = report().buckets[0]
        #expect(group.count == 11 && group.games == 3 && group.misses == 1)
        #expect(group.rate == 1.0 / 11)
        #expect(group.examples.first?.id == .game(newest.id, 2))
        #expect(group.examples.first?.missed == true)
    }

    @Test func correctionsAreExcludedAndCoverageDoesNotOverlap() throws {
        let fixture = MaterialTests()
        let item = try fixture.item("Nc3 {[%clk 0:04:00]} Nxh5 4.Nf3", control: "300",
                                    opening: "1.e4 {[%clk 0:04:55]} e5 2.Qh5 {[%clk 0:04:45]} Nf6")
        var job = GameAnalysis(item)
        let sound = GameReportTests().move(played: "d1h5", best: "d1h5", before: 1100, after: 1100)
        try job.record(sound, at: 2, in: item)
        var loss = fixture.search(fixture.neglected, loss: true).assessment
        loss.material = MaterialReview([39], .exposed, "Fixture",
                                       example: MaterialExample(neglect: fixture.neglected, defense: fixture.defended))
        try job.record(.init(assessment: loss, engine: "Fixture", checked: .now), at: 4, in: item)
        job.toggleDispute(4)
        var practice = Practice()
        practice.toggleFinding(.skill(.opening), at: .game(item.id, 2))
        let report = TimeInsights(items: [item], analyses: [item.id: job], practice: practice,
                                  pool: MaterialPool(item), metric: .remaining)
        #expect(report.total == 4 && report.disputed == 2 && report.ungraded == 1 && report.missingClock == 1)
        #expect(report.buckets.map(\.count) == [0, 0, 0, 0, 0])
    }

    @Test func phaseSelectionAndForcedReplies() throws {
        let long = try InsightsTests().game("1.e4 a5 2.Nf3" + InsightsTests.intoMiddlegame, id: 1)
        let middle = TimeInsights(items: [long], analyses: [:], practice: Practice(),
                                  pool: MaterialPool(long), phase: .middle, metric: .remaining)
        #expect(middle.total == 3 && middle.missingClock == 3)
        let data = Data("""
        [SetUp "1"]
        [FEN "5r1k/6pp/4Q2N/8/8/q7/5PPP/6K1 w - - 0 1"]

        1.Qg8+ Rxg8 2.Nf7# 1-0
        """.utf8)
        let game = try #require(PGN.parse(data).games.first)
        let forced = LibraryGame(game: game, side: .black, imported: .distantPast)
        let report = TimeInsights(items: [forced], analyses: [:], practice: Practice(),
                                  pool: MaterialPool(forced), metric: .remaining)
        #expect(report.games == 1 && report.total == 0)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MEASURE_HISTORY"] == "1"))
    func syntheticTimeInsightsPerformance() throws {
        let now = Date()
        let items = try (0..<3000).map { i in
            try InsightsTests().game("""
            1.e4 {[%clk 0:04:59]} e5 2.Nf3 {[%clk 0:04:57]} Nc6 3.Bb5 {[%clk 0:04:50]} a6
            4.Ba4 {[%clk 0:04:48]} Nf6 5.O-O {[%clk 0:04:39]} Be7 6.Re1 {[%clk 0:04:30]} b5
            """, id: i + 1, clock: "300", end: now.addingTimeInterval(-Double(i) * 10512))
        }
        let jobs = try Dictionary(uniqueKeysWithValues: items.map { ($0.id, try checked($0)) })
        for metric in TimeInsights.Metric.allCases {
            let start = ContinuousClock.now
            let report = TimeInsights(items: items, analyses: jobs, practice: Practice(),
                                      pool: MaterialPool(items[0]), metric: metric, now: now)
            print("Synthetic year · \(metric.rawValue) \(start.duration(to: .now))")
            #expect(report.games == 3000 && report.graded == 15000 && report.missingClock == 3000)
        }
    }
}
