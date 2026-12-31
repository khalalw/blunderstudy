import Foundation
import Testing
@testable import TrainerCore

struct TacticalInsightsTests {
    private func record(_ item: LibraryGame, _ job: inout GameAnalysis, at ply: Int,
                        best: Int, played: Int, engine: String = "Fixture", budgets: [Int]? = nil) throws {
        let actual = item.game.moves[ply]
        let candidate = item.game.positions[ply].legalMoves.first { $0 != actual }
        let top = best == played ? actual : try #require(candidate)
        var result = GameReportTests().move(played: actual.uci, best: top.uci, before: best, after: played).assessment
        result.comparisonBudgets = budgets
        let review = ReviewedMove(assessment: result, engine: engine, checked: .now)
        if item.game.positions[ply].turn == item.side {
            try job.record(review, at: ply, in: item)
        } else {
            try job.recordReply(review, at: ply, in: item)
        }
    }

    @Test func theMistakeIsFixedBeforeScoringTheReply() async throws {
        let item = try InsightsTests().game("1.e4 e5 2.Nf3 Nc6", id: 1, side: .black)
        var source = GameAnalysis(item)
        try record(item, &source, at: 0, best: 1000, played: 300)
        func report(_ played: Int?, best: Int = 1700, engine: String = "Fixture", budgets: [Int]? = nil)
            async throws -> TacticalInsights {
            var job = source
            if let played {
                try record(item, &job, at: 1, best: best, played: played, engine: engine, budgets: budgets)
            }
            return await TacticalInsights(items: [item], analyses: [item.id: job], practice: Practice(),
                                          pool: MaterialPool(item))
        }
        let cases: [(Int?, ReplyEffect)] = [(nil, .unknown), (1700, .full), (1680, .full),
                                            (1201, .partial), (1200, .unknown), (1061, .unknown), (1060, .missed)]
        for (score, effect) in cases {
            let data = try await report(score)
            let row = data.yourReplies
            #expect(row.examples.count == 1 && row.resolved == (effect.classified ? 1 : 0))
            let example = try #require(row.examples.first)
            #expect(example.mistake.ply == 0 && example.reply?.ply == 1 && example.effect == effect)
            if let score, effect.classified { #expect(example.loss == Double(1700 - score) / 20) }
            #expect(row.fullRate == nil && row.missedRate == nil && row.averageLoss == nil)
        }
        let incompatible = try await report(1700, engine: "Other")
        let differentBudgets = try await report(1700, budgets: [200_000, 600_000])
        let noGain = try await report(1000, best: 1000)
        for data in [incompatible, differentBudgets, noGain] {
            #expect(data.yourReplies.examples.first?.effect == .unknown && data.yourReplies.resolved == 0)
        }
    }

    @Test func filtersUseThePlayersOwnTurnAndClockOnEitherSide() async throws {
        let moves = "1.e4 {[%clk 0:04:50]} e5 {[%clk 0:01:30]} 2.Nf3 Nc6"
        for side in [BoardPerspective.white, .black] {
            let item = try InsightsTests().game(moves, id: 1, side: side, clock: "600+0")
            let other = try InsightsTests().game(moves, id: 2, side: side, clock: "600+5")
            var jobs = [String: GameAnalysis]()
            for game in [item, other] {
                var job = GameAnalysis(game)
                try record(game, &job, at: 2, best: 1000, played: 300)
                try record(game, &job, at: 3, best: 1700, played: 1700)
                jobs[game.id] = job
            }
            let pool = MaterialPool(item)
            let ranges = ConversionInsights.Clock.options(for: pool)
            func report(_ clock: ConversionInsights.Clock?, phase: Skill = .opening,
                        practice: Practice = Practice()) async -> TacticalInsights {
                await TacticalInsights(items: [item, item, other], analyses: jobs, practice: practice,
                                       pool: pool, side: side, phase: phase, clock: clock)
            }
            let matching = await report(ranges[side == .white ? 1 : 2])
            let row = side == .white ? matching.theirReplies : matching.yourReplies
            #expect(matching.games == 1 && row.full == 1 && row.examples.count == 1)
            #expect(row.examples.first?.time == (side == .white ? 29000 : 9000))
            let wrongClock = await report(ranges[0])
            let wrongPhase = await report(nil, phase: .middle)
            var practice = Practice()
            if side == .white { practice.pairDisputes = [.game(item.id, 2): .now] }
            else { practice.toggleFinding(.skill(.opening), at: .game(item.id, 3)) }
            let disputed = await report(nil, practice: practice)
            for omitted in [wrongClock, wrongPhase, disputed] {
                #expect(omitted.theirReplies.resolved == 0 && omitted.yourReplies.resolved == 0)
            }
        }
    }

    @Test func forcedAndAbsentRepliesCannotCountAsEscapes() async throws {
        let pgn = "[SetUp \"1\"]\n[FEN \"7k/6pp/8/8/8/8/8/K5Q1 w - - 0 1\"]\n\n1.Qxg7+ Kxg7 0-1"
        let forced = LibraryGame(game: try #require(PGN.parse(Data(pgn.utf8)).games.first), side: .white, imported: .now)
        let absent = try InsightsTests().game("1.e4", id: 1, result: "0-1")
        for (item, effect) in [(forced, ReplyEffect.forced), (absent, .absent)] {
            var job = GameAnalysis(item)
            try record(item, &job, at: 0, best: 1000, played: 300)
            let report = await TacticalInsights(items: [item], analyses: [item.id: job], practice: Practice(),
                                                pool: MaterialPool(item))
            let example = try #require(report.theirReplies.examples.first)
            #expect(example.effect == effect && (example.reply == nil) == (effect == .absent))
            #expect(report.theirReplies.resolved == 0 && report.theirReplies.missed == 0)
        }
    }

    @Test func partialPunishmentsAndZeroCostResponsesStayInTheDenominator() async throws {
        let line = "1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 4.Ba4 Nf6 5.O-O Be7 6.Re1 b5"
        let items = try (1...3).map { try InsightsTests().game(line, id: $0, side: .black) }
        var jobs = [String: GameAnalysis]()
        for (game, score) in zip(items, [1700, 1300, 1000]) {
            var job = GameAnalysis(game)
            for ply in game.playerPlies {
                try record(game, &job, at: ply - 1, best: 1000, played: 300)
                try record(game, &job, at: ply, best: 1700, played: score)
            }
            jobs[game.id] = job
        }
        let pool = MaterialPool(items[0])
        let two = await TacticalInsights(items: Array(items.prefix(2)), analyses: jobs, practice: Practice(), pool: pool)
        #expect(two.yourReplies.resolved == 12 && two.yourReplies.fullRate == nil && two.yourReplies.averageLoss == nil)
        let three = await TacticalInsights(items: items, analyses: jobs, practice: Practice(), pool: pool)
        let row = three.yourReplies
        #expect(row.resolved == 18 && row.full == 6 && row.partial == 6 && row.missed == 6)
        #expect(row.fullRate == 1.0 / 3 && row.missedRate == 1.0 / 3)
        #expect(row.averageLoss == 55.0 / 3)

        // Dropping sound replies more often than misses can skew either rate.
        for unknown in [3, 4] {
            var incomplete = jobs
            let last = items[2]
            var job = GameAnalysis(last)
            for (index, ply) in last.playerPlies.enumerated() {
                try record(last, &job, at: ply - 1, best: 1000, played: 300)
                if index >= unknown { try record(last, &job, at: ply, best: 1700, played: 1000) }
            }
            incomplete[last.id] = job
            let sample = await TacticalInsights(items: items, analyses: incomplete, practice: Practice(), pool: pool)
            #expect(sample.yourReplies.unknown == unknown && sample.yourReplies.full == 6)
            #expect((sample.yourReplies.fullRate == nil) == (unknown == 4))
            #expect((sample.yourReplies.averageLoss == nil) == (unknown == 4))
        }
    }

    @Test func aVerifiedWorkerMissCanHaveASoundReplyFromTheSameWorker() async throws {
        let item = try InsightsTests().game("1.e4 e5", id: 1, side: .black)
        var job = GameAnalysis(item)
        try record(item, &job, at: 0, best: 1000, played: 300, engine: "Fixture · verified locally")
        try record(item, &job, at: 1, best: 1700, played: 1700)
        let report = await TacticalInsights(items: [item], analyses: [item.id: job], practice: Practice(),
                                            pool: MaterialPool(item))
        #expect(report.yourReplies.full == 1 && report.reviewedBothSides == 1)
    }

    @Test func currentGradesSelectMistakesButExpectedScoresMeasureRetainedGains() async throws {
        let item = try InsightsTests().game("1.e4 e5", id: 1, side: .black)
        var job = GameAnalysis(item)
        func move(_ ply: Int, _ best: Int, _ played: Int, _ cp: Int, _ actual: Int) throws -> ReviewedMove {
            let chosen = item.game.moves[ply].uci
            let top = try #require(item.game.positions[ply].legalMoves.first { $0.uci != chosen })
            var result = GameReportTests().move(played: chosen, best: top.uci, before: best, after: played).assessment
            func line(_ score: Int, _ cp: Int, _ uci: String) throws -> SearchLine {
                let wdl = "\(score / 2) 0 \(1000 - score / 2)"
                return try #require(SearchLine("info depth 18 score cp \(cp) wdl \(wdl) pv \(uci)"))
            }
            let pair = try ReviewStanding(Comparison(best: line(best, cp, top.uci), played: line(played, actual, chosen),
                                                     practiceTolerance: false))
            result.reviewEvidence = ReviewEvidence(early: pair, late: pair, playedWasBest: false)
            return ReviewedMove(assessment: result, engine: "Fixture", checked: .now)
        }
        try job.recordReply(move(0, 1000, 500, 20, -100), at: 0, in: item)
        try job.record(move(1, 1500, 1000, 100, 0), at: 1, in: item)
        #expect(job.grade(at: 0) == .miss && job.grade(at: 1) == .sound)
        let report = await TacticalInsights(items: [item], analyses: [item.id: job], practice: Practice(),
                                            pool: MaterialPool(item))
        #expect(report.yourReplies.missed == 1 && report.theirReplies.examples.isEmpty)
        #expect(report.yourReplies.examples.first?.loss == 25)
    }

    @Test func exactComparisonsRequireMatchingBoardsAndDoNotInventALossInPoints() {
        let source = TacticalInsights.Evidence.table(before: .win, after: .loss)
        let partial = source.compare(.table(before: .win, after: .draw))
        #expect(partial.0 == .partial && partial.1 == nil)
        #expect(source.compare(.table(before: .draw, after: .draw)).0 == .unknown)
        #expect(source.compare(.table(before: .win, after: .loss)).0 == .missed)
        #expect(source.compare(.table(before: .win, after: .win)).0 == .full)
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func aCompletedMatingReplyCountsFromSavedStockfishReviews() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let pgn = "1.e4 e5 2.Qh5 Nc6 3.Bc4 Nf6 4.Qxf7# 1-0"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item])
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: path))
        defer { engine.disconnect() }
        for ply in [5, 6] { try await library.checkMove(ply, in: item, using: engine) }
        let report = await TacticalInsights(items: [item], analyses: library.analyses, practice: Practice(),
                                            pool: MaterialPool(item))
        #expect(report.yourReplies.full == 1)
        #expect(report.yourReplies.examples.first?.reply?.san == "Qxf7#")
    }
}
