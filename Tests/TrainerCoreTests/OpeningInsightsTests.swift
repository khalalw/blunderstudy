import Foundation
import Testing
@testable import TrainerCore

struct OpeningInsightsTests {
    // Returning the knights home delays the same opening without crossing a phase boundary.
    private let delay = """
    1.Nf3 Nf6 2.Nh4 Nh5 3.Nf3 Nf6 4.Ng1 Ng8 5.Nc3 Nc6 6.Na4 Na5 7.Nc3 Nc6 8.Nb1 Nb8
    9.Nf3 Nf6 10.Nc3 Nc6 11.Na4 Na5 12.Nc3 Nc6 13.Nb1 Nb8 14.Ng1 Ng8
    """
    // The last move crosses the mixedness threshold and reaches a named variation.
    private let nimzo = "d4 Nf6 c4 e6 Nc3 Bb4 Qc2 b6 e3 Bb7 Nf3 Ne4 Bd3 f5"

    @Test func namesAndExplorerPathsStopWhenWhiteFinishesDevelopment() async throws {
        func game(_ side: BoardPerspective) throws -> LibraryGame {
            let text = """
            [White "\(side == .white ? "Student" : "Opponent")"]
            [Black "\(side == .black ? "Student" : "Opponent")"]
            [Opening "Danish Gambit"]
            [ECO "C21"]

            1.e4 e5 2.d4 exd4 3.Nf3 Nc6 4.Nc3 Nf6 5.Bc4 Ng8 6.Bf4 Nf6 7.Qe2 Ng8
            8.Qd1 Nf6 9.Bc1 Ng8 10.Bf1 Nf6 11.Nb1 Ng8 12.Ng1 Nb8 13.c3 1-0
            """
            let game = try #require(PGN.parse(Data(text.utf8)).games.first)
            #expect(game.phases.openingEnd == 13)
            #expect(game.openingName == "C21 · Danish Gambit")
            return LibraryGame(game: game, side: side, imported: .now)
        }
        let white = try game(.white), black = try game(.black)
        var job = GameAnalysis(white)
        let late = GameReportTests().move(played: "c2c3", best: "d1d4", before: 1300, after: 500)
        try job.record(late, at: 24, in: white)
        let items = [white, black, white]
        let pool = MaterialPool(white)
        let report = await OpeningInsights(items: items, analyses: [white.id: job], practice: Practice(), pool: pool)
        #expect(report.rows.count == 2)
        for row in report.rows {
            #expect(row.name == "Four Knights Game" && row.games == 1)
            #expect(row.wins == (row.side == .white ? 1 : 0))
            #expect(row.graded == 0 && row.evaluated == 0 && row.score == nil)
            #expect(row.choices == (row.side == .white ? 7 : 6))
            #expect(row.short == 0 && row.examples.first?.review?.ply == 12)
            #expect(row.path == Array(white.game.moves.prefix(8)))
            let node = OpeningExplorer(games: items, analyses: [:], pool: pool, side: row.side, days: nil, path: row.path)
            #expect(node.reached == 1 && node.openingName?.contains(row.name) == true)
        }
    }

    @Test func noTransitionKeepsLaterOpeningMovesAndResultsWithoutAComparison() async throws {
        let item = try InsightsTests().game("\(delay) 15.d4 d5 16.c4", id: 1)
        #expect(item.game.phases.openingEnd == nil)
        var job = GameAnalysis(item)
        let fixture = GameReportTests()
        try job.recordReply(fixture.move(played: "d7d5", best: "g8f6", before: 1300, after: 500), at: 29, in: item)
        try job.record(fixture.move(played: "c2c4", best: "e2e4", before: 1500, after: 800), at: 30, in: item)
        let report = await OpeningInsights(items: [item], analyses: [item.id: job], practice: Practice(),
                                           pool: MaterialPool(item))
        let row = try #require(report.rows.first)
        #expect(row.name == "Queen's Gambit" && row.path == item.game.moves)
        #expect(row.wins == 1 && row.short == 1 && row.evaluated == 0)
        #expect(row.graded == 1 && row.misses == 1)
        let example = try #require(row.examples.first)
        #expect(example.endedEarly && example.better == nil && example.review?.ply == 30)
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func playedCentipawnsMustAgreeOnThePlayersEdge(mover: BoardPerspective) async throws {
        let line = mover == .white ? "1.e4 b5 2.d3 h5 3.g4 f5 4.e5" : nimzo
        let item = try InsightsTests().game(line, id: 1)
        let ply = mover == .white ? 6 : 13
        try #require(item.game.phases.openingEnd == ply + 1)
        let played = item.game.moves[ply].uci
        func standing(_ cp: Int) throws -> ReviewStanding {
            let score = mover == .white ? cp : -cp
            let move = try #require(SearchLine("info depth 18 score cp \(score) wdl 100 800 100 pv \(played)"))
            return ReviewStanding(Comparison(best: move, played: move, practiceTolerance: false))
        }
        for (early, late, evaluated, better) in [(50, 60, 1, 1), (49, 50, 0, 0), (49, 0, 1, 0)] {
            var job = GameAnalysis(item)
            var result = GameReportTests().move(played: played, best: played, before: 1000, after: 1000).assessment
            result.reviewEvidence = try ReviewEvidence(early: standing(early), late: standing(late), playedWasBest: true)
            let review = ReviewedMove(assessment: result, engine: "Fixture", checked: .now)
            if mover == .white { try job.record(review, at: ply, in: item) }
            else { try job.recordReply(review, at: ply, in: item) }
            let report = await OpeningInsights(items: [item], analyses: [item.id: job], practice: Practice(),
                                               pool: MaterialPool(item))
            let row = try #require(report.rows.first)
            #expect(row.evaluated == evaluated && row.better == better)
            #expect(row.short == 0 && row.examples.first?.review?.ply == ply)
            if mover == .black {
                #expect(row.name == "Nimzo-Indian Defense" && row.path == item.game.moves)
            }
        }
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func resultAndCheckpointHaveIndependentDenominators(side: BoardPerspective) async throws {
        let fixture = InsightsTests()
        var jobs = [String: GameAnalysis]()
        var items = [LibraryGame]()
        for i in 0..<10 {
            let result = i < 6 ? "1-0" : i == 6 ? "1/2-1/2" : "0-1"
            let delayed = i.isMultiple(of: 2)
            let item = try fixture.game(delayed ? "\(delay) \(nimzo)" : nimzo, id: i + 1, side: side, result: result)
            let ply = delayed ? 41 : 13
            try #require(item.game.phases.openingEnd == ply + 1)
            items.append(item)
            var job = GameAnalysis(item)
            // Black's alternative is always good. Only the played line belongs to the checkpoint.
            let score = [850, 851, 1149, 1150, 1151][i % 5]
            let review = GameReportTests().move(played: "f7f5", best: "d7d6", before: 1700, after: score)
            if side == .black { try job.record(review, at: ply, in: item) }
            else { try job.recordReply(review, at: ply, in: item) }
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
        items.append(try fixture.game("1.d4 Nf6 2.c4 e6 3.Nc3 Bb4", id: 20, side: side, result: "0-1"))
        let short = try await row()
        #expect(short.games == 10 && short.score == full.score && short.short == 1)
        #expect(short.evaluated == 9 && short.betterRate == nil)
    }

    @Test func repeatedPositionsWithinGamesAndDisputedCheckpoints() async throws {
        let items = try (1...2).map { try InsightsTests().game("\(delay) \(nimzo)", id: $0, side: .black) }
        var jobs = [String: GameAnalysis]()
        var practice = Practice()
        for item in items {
            var job = GameAnalysis(item)
            // The same Nf6 twice in each game is four misses but only two games.
            for ply in [1, 17, 41] {
                let move = item.game.moves[ply].uci
                let review = GameReportTests().move(played: move, best: "d7d6", before: 1700, after: 1200)
                try job.record(review, at: ply, in: item)
            }
            // Respect corrections made under either the previous or current phase rule.
            practice.toggleFinding(.skill(item.id == items[0].id ? .middle : .opening), at: .game(item.id, 41))
            jobs[item.id] = job
        }
        let report = await OpeningInsights(items: items, analyses: jobs, practice: practice, pool: MaterialPool(items[0]))
        let row = try #require(report.rows.first)
        #expect(row.games == 2 && row.evaluated == 0 && row.misses == 4 && row.recurring.isEmpty)
        #expect(row.examples.first?.review?.ply == 41)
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
