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
        #expect(!report.sameSamples && report.gap == nil)
        #expect(report.a.examples.allSatisfy { $0.moment.ply == 8 })
        b.side = nil
        b.phase = nil
        b.clock = nil
        let same = await CompareInsights(items: games, analyses: [:], practice: Practice(),
                                         pool: pool, metric: .score, a: a, b: b)
        #expect(same.sameSamples && same.gap == nil)
    }

    private func twoOpenings(italianWins: Int, sicilianWins: Int, draws: Bool = false) throws -> [LibraryGame] {
        try (0..<40).map { i in
            let won = i < 20 ? i < italianWins : i - 20 < sicilianWins
            let result = won ? "1-0" : draws && i >= 20 ? "1/2-1/2" : "0-1"
            return try fixture.game(i < 20 ? moves : "1.e4 c5 2.Nf3", id: i + 1, result: result)
        }
    }

    @Test func disjointSamplesUsePercentagePointsForEveryMeasure() async throws {
        let games = try twoOpenings(italianWins: 3, sicilianWins: 17)
        var jobs = [String: GameAnalysis]()
        for item in games {
            var job = GameAnalysis(item)
            let won = item.game.tags["Result"] == "1-0"
            // Simulate a four-pawn swing. Only the eventual winners take the opportunity.
            func review(_ ply: Int, _ best: String, _ before: Int, _ after: Int) throws -> ReviewedMove {
                let played = item.game.moves[ply].uci
                let a = try #require(SearchLine("info depth 18 score cp \(before) wdl 500 500 0 pv \(best)"))
                let b = try #require(SearchLine("info depth 18 score cp \(after) wdl 0 500 500 pv \(played)"))
                let pair = ReviewStanding(Comparison(best: a, played: b, practiceTolerance: false))
                var result = GameReportTests().move(played: played, best: best, before: 1000 + before,
                                                    after: 1000 + after).assessment
                result.reviewEvidence = ReviewEvidence(early: pair, late: pair, playedWasBest: best == played)
                return ReviewedMove(assessment: result, engine: "Fixture", checked: .now)
            }
            try job.recordReply(review(1, "e7e6", 0, -400), at: 1, in: item)
            try job.record(review(2, won ? "g1f3" : "d2d4", 400, won ? 400 : 0), at: 2, in: item)
            jobs[item.id] = job
        }
        var a = CompareInsights.Filter(), b = CompareInsights.Filter()
        a.opening = "Italian Game"
        b.opening = "Sicilian Defense"
        for metric in CompareInsights.Metric.allCases {
            let report = await CompareInsights(items: games, analyses: jobs, practice: Practice(),
                                               pool: MaterialPool(games[0]), metric: metric, a: a, b: b)
            #expect(report.sharedGames == 0)
            let gap = try #require(report.gap)
            let expected = metric == .loss ? -0.7 * (ReviewEvaluation.winPercent(400) - 50)
                : metric == .misses ? -70.0 : 70.0
            #expect(abs(gap.value - expected) < 0.0001)
            let lower = try #require(gap.lower), upper = try #require(gap.upper)
            #expect(gap.assessment == .likely && lower < gap.value && upper > gap.value)
            #expect(expected > 0 ? lower > 0 : upper < 0)
        }
    }

    @Test func partialOverlapKeepsSharedGamesPairedAndIsRepeatable() async throws {
        let games = try twoOpenings(italianWins: 10, sicilianWins: 0, draws: true)
        var a = CompareInsights.Filter()
        a.opening = "Italian Game"
        func compare(_ items: [LibraryGame]) async -> CompareInsights {
            await CompareInsights(items: items, analyses: [:], practice: Practice(),
                                  pool: MaterialPool(games[0]), metric: .score, a: a, b: .init())
        }
        let report = await compare(games)
        #expect(report.sharedGames == 20 && report.a.games == 20 && report.b.games == 40)
        let gap = try #require(report.gap)
        #expect(gap.value == 0 && gap.assessment == .chance)
        // The extra games are all draws, so the same wins and losses move both rates together.
        let lower = try #require(gap.lower), upper = try #require(gap.upper)
        #expect(lower > -16 && lower < 0 && upper > 0 && upper < 16)
        for items in [games, Array(games.reversed())] {
            let repeatReport = await compare(items)
            #expect(repeatReport.gap == gap)
        }
    }

    @Test func smallGapsAndExtremeRatesRemainDistinct() async throws {
        #expect(CompareInsights.Gap(value: 5, lower: 0, upper: 10).assessment == .chance)
        #expect(CompareInsights.Gap(value: -5, lower: -10, upper: 0).assessment == .chance)
        var a = CompareInsights.Filter(), b = CompareInsights.Filter()
        a.opening = "Italian Game"
        b.opening = "Sicilian Defense"
        for (i, j) in [(10, 11), (0, 10), (10, 20)] {
            let games = try twoOpenings(italianWins: i, sicilianWins: j)
            let report = await CompareInsights(items: games, analyses: [:], practice: Practice(),
                                               pool: MaterialPool(games[0]), metric: .score, a: a, b: b)
            let gap = try #require(report.gap)
            if j - i == 1 {
                #expect(gap.assessment == .chance && abs(gap.value - 5) < 0.0001)
            } else {
                #expect(gap.assessment == .tooFew && gap.lower == nil && gap.upper == nil)
            }
        }
    }

    @Test func differentPhasesKeepAllDecisionsOfEachGameTogether() async throws {
        let games = try (1...20).map { try fixture.game("1.e4 b5 2.d3 h5 3.g4 f5 4.e5 Nc6 5.g5", id: $0) }
        var jobs = [String: GameAnalysis]()
        for (i, item) in games.enumerated() {
            var job = GameAnalysis(item)
            let missed = i < 10
            for ply in item.playerPlies where missed || ply == 0 || ply == 8 {
                let played = item.game.moves[ply]
                let alternative = item.game.positions[ply].legalMoves.first { $0 != played }
                let best = missed ? try #require(alternative) : played
                let move = GameReportTests().move(played: played.uci, best: best.uci, before: 1000,
                                                  after: missed ? 500 : 1000)
                try job.record(move, at: ply, in: item)
            }
            jobs[item.id] = job
        }
        func compare(_ practice: Practice) async -> CompareInsights {
            await CompareInsights(items: games, analyses: jobs, practice: practice, pool: MaterialPool(games[0]),
                                  metric: .misses, a: .init(phase: .opening), b: .init(phase: .middle))
        }
        var practice = Practice()
        let report = await compare(practice)
        #expect(report.sharedGames == 20 && !report.sameSamples)
        // Each missed game contributes four opening choices, each sound game just one.
        // For any resampled fraction p of missed games the gap is p − 4p / (1 + 3p), at least −1/3.
        let gap = try #require(report.gap)
        #expect(gap.assessment == .likely && abs(gap.value + 30) < 0.0001)
        let lower = try #require(gap.lower), upper = try #require(gap.upper)
        #expect(lower >= -33.334 && upper < 0)
        practice.toggleFinding(.skill(.opening), at: .game(games[19].id, 0))
        let thin = await compare(practice)
        #expect(thin.a.games == 20 && thin.a.examples.count == 49 && thin.b.examples.count == 20)
        #expect(thin.gap?.assessment == .tooFew && thin.gap?.lower == nil && thin.gap?.upper == nil)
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
