import Foundation
import Testing
@testable import TrainerCore

struct OpeningInsightsTests {
    // Reach the Queen's Pawn Game on move 15, then the Queen's Gambit only on move 16.
    private let line = """
    1.Nf3 Nf6 2.Nh4 Nh5 3.Nf3 Nf6 4.Ng1 Ng8 5.Nc3 Nc6 6.Na4 Na5 7.Nc3 Nc6 8.Nb1 Nb8
    9.Nf3 Nf6 10.Nc3 Nc6 11.Na4 Na5 12.Nc3 Nc6 13.Nb1 Nb8 14.Ng1 Ng8 15.d4 d5
    """

    @Test func namesAndExplorerPathsStopAfterBlackFifteen() async throws {
        func game(_ side: BoardPerspective) throws -> LibraryGame {
            let text = """
            [White "\(side == .white ? "Student" : "Opponent")"]
            [Black "\(side == .black ? "Student" : "Opponent")"]
            [Opening "Later name"]
            [ECO "D06"]

            \(line) 16.c4 1-0
            """
            let game = try #require(PGN.parse(Data(text.utf8)).games.first)
            #expect(game.openingName == "D06 · Queen's Gambit")
            return LibraryGame(game: game, side: side, imported: .now)
        }
        let white = try game(.white), black = try game(.black)
        var job = GameAnalysis(white)
        let late = GameReportTests().move(played: "c2c4", best: "e2e4", before: 1300, after: 500)
        try job.record(late, at: 30, in: white)
        let items = [white, black, white]
        let pool = MaterialPool(white)
        let report = await OpeningInsights(items: items, analyses: [white.id: job], practice: Practice(), pool: pool)
        #expect(report.rows.count == 2)
        for row in report.rows {
            #expect(row.name == "Queen's Pawn Game" && row.games == 1)
            #expect(row.wins == (row.side == .white ? 1 : 0))
            #expect(row.graded == 0 && row.evaluated == 0 && row.score == nil)
            #expect(row.path.count <= 30)
            let node = OpeningExplorer(games: items, analyses: [:], pool: pool, side: row.side, days: nil, path: row.path)
            #expect(node.reached == 1 && node.openingName?.contains(row.name) == true)
        }
    }

    @Test func playedCentipawnsMustAgreeOnThePlayersEdge() async throws {
        let item = try InsightsTests().game(line, id: 1)
        func standing(_ cp: Int) throws -> ReviewStanding {
            let move = try #require(SearchLine("info depth 18 score cp \(cp) wdl 100 800 100 pv d7d5"))
            return ReviewStanding(Comparison(best: move, played: move, practiceTolerance: false))
        }
        for (early, late, evaluated, better) in [(-50, -60, 1, 1), (-49, -50, 0, 0), (-49, 0, 1, 0)] {
            var job = GameAnalysis(item)
            var result = GameReportTests().move(played: "d7d5", best: "d7d5", before: 1000, after: 1000).assessment
            result.reviewEvidence = try ReviewEvidence(early: standing(early), late: standing(late), playedWasBest: true)
            try job.recordReply(.init(assessment: result, engine: "Fixture", checked: .now), at: 29, in: item)
            let report = await OpeningInsights(items: [item], analyses: [item.id: job], practice: Practice(),
                                               pool: MaterialPool(item))
            let row = try #require(report.rows.first)
            #expect(row.evaluated == evaluated && row.better == better)
        }
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func resultAndCheckpointHaveIndependentDenominators(side: BoardPerspective) async throws {
        let fixture = InsightsTests()
        var jobs = [String: GameAnalysis]()
        var items = [LibraryGame]()
        for i in 0..<10 {
            let result = i < 6 ? "1-0" : i == 6 ? "1/2-1/2" : "0-1"
            let item = try fixture.game(line, id: i + 1, side: side, result: result)
            items.append(item)
            var job = GameAnalysis(item)
            // Black's alternative is always good. Only the played line belongs to the checkpoint.
            let score = [850, 851, 1149, 1150, 1151][i % 5]
            let review = GameReportTests().move(played: "d7d5", best: "g8f6", before: 1700, after: score)
            if side == .black { try job.record(review, at: 29, in: item) }
            else { try job.recordReply(review, at: 29, in: item) }
            jobs[item.id] = job
        }
        func row() async throws -> OpeningInsights.Row {
            let report = await OpeningInsights(items: items, analyses: jobs, practice: Practice(), pool: MaterialPool(items[0]))
            return try #require(report.rows.first)
        }
        let full = try await row()
        #expect(full.games == 10 && full.draws == 1 && full.score == (side == .white ? 0.65 : 0.35))
        #expect(full.evaluated == 10 && full.better == (side == .white ? 2 : 4))
        #expect(full.betterRate == (side == .white ? 0.2 : 0.4))
        #expect(full.misses == (side == .white ? 0 : 10))
        items.removeLast()
        let thin = try await row()
        #expect(thin.score == nil && thin.betterRate == nil)
        items.append(try fixture.game("1.d4 d5", id: 20, side: side, result: "0-1"))
        let short = try await row()
        #expect(short.games == 10 && short.score == full.score && short.short == 1)
        #expect(short.evaluated == 9 && short.betterRate == nil)
    }

    @Test func repeatedPositionsWithinGamesAndDisputedCheckpoints() async throws {
        let items = try (1...2).map { try InsightsTests().game(line, id: $0, side: .black) }
        var jobs = [String: GameAnalysis]()
        var practice = Practice()
        for item in items {
            var job = GameAnalysis(item)
            // The same Nf6 twice in each game is four misses but only two games.
            for ply in [1, 17, 29] {
                let move = item.game.moves[ply].uci
                let review = GameReportTests().move(played: move, best: "e7e5", before: 1700, after: 1200)
                try job.record(review, at: ply, in: item)
            }
            practice.toggleFinding(.skill(.middle), at: .game(item.id, 29))
            jobs[item.id] = job
        }
        let report = await OpeningInsights(items: items, analyses: jobs, practice: practice, pool: MaterialPool(items[0]))
        let row = try #require(report.rows.first)
        #expect(row.games == 2 && row.evaluated == 0 && row.misses == 4 && row.recurring.isEmpty)
        #expect(row.examples.first?.review?.ply == 29)
    }

    @Test func repeatCountsUseSeparateGamesAndOnlyUndisputedDecisionsInScope() async throws {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let fixture = InsightsTests()
        let moves = "1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 4.c3 Nf6"
        let items = try (1...3).map { try fixture.game(moves, id: $0, end: now) }
        let other = try fixture.game(moves, id: 4, clock: "600+0", end: now)
        let old = try fixture.game(moves, id: 5, end: now.addingTimeInterval(-8 * 86400))
        let sample = items + [other, old, items[0]]
        var jobs = [String: GameAnalysis]()
        for item in items {
            var job = GameAnalysis(item)
            for ply in item.playerPlies {
                let move = item.game.moves[ply].uci
                let review = GameReportTests().move(played: move, best: ply == 0 ? "d2d4" : move,
                                                    before: 1100, after: ply == 0 ? 600 : 1100)
                try job.record(review, at: ply, in: item)
            }
            jobs[item.id] = job
        }
        var practice = Practice()
        func report(_ side: BoardPerspective) async -> OpeningInsights {
            await OpeningInsights(items: sample, analyses: jobs, practice: practice, pool: MaterialPool(items[0]),
                                  days: 7, side: side, now: now)
        }
        let black = await report(.black)
        #expect(black.rows.isEmpty)
        let white = await report(.white)
        let row = try #require(white.rows.first)
        #expect(row.name == "Italian Game" && row.games == 3 && row.graded == 12)
        #expect(row.misses == 3 && row.missRate == 0.25)
        #expect(row.recurring.count == 1 && row.recurring.first?.games == 3 && row.recurring.first?.example.ply == 0)
        practice.toggleFinding(.skill(.opening), at: .game(items[0].id, 0))
        let revised = await report(.white)
        let after = try #require(revised.rows.first)
        #expect(after.graded == 11 && after.misses == 2 && after.recurring.isEmpty)
    }
}
