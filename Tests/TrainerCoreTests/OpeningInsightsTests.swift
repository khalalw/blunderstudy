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
        #expect(report.rows.count == 4)
        #expect(report.rows.prefix(2).map(\.side) == [.white, .black])
        #expect(report.rows.prefix(2).map(\.name) == ["White total", "Black total"])
        #expect(report.rows.prefix(2).allSatisfy { $0.isAll && $0.path.isEmpty && $0.games == 1 })
        #expect(Set(report.rows.map(\.id)).count == 4)
        for row in report.rows.dropFirst(2) {
            #expect(!row.isAll)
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
        let row = try #require(report.rows.first { !$0.isAll })
        #expect(row.name == "Queen's Gambit" && row.path == item.game.moves)
        #expect(row.wins == 1 && row.short == 1 && row.evaluated == 0)
        #expect(row.graded == 1 && row.misses == 1)
        #expect(row.decisions.map(\.ply) == [30])
        let example = try #require(row.examples.first)
        #expect(example.endedEarly && example.balance == nil && example.review?.ply == 30)
    }

    // Both comparisons are from the mover's perspective. Give the alternative and
    // played move distinct scores to catch using the wrong side of the boundary.
    private func review(_ item: LibraryGame, at ply: Int, best: (Int, Int) = (200, 200),
                        played: (Int, Int) = (-200, -200)) throws -> ReviewedMove {
        let move = item.game.moves[ply]
        let other = try #require(item.game.positions[ply].legalMoves.first { $0 != move })
        func standing(_ top: Int, _ actual: Int) throws -> ReviewStanding {
            let a = try #require(SearchLine("info depth 18 score cp \(top) wdl 300 700 0 pv \(other.uci)"))
            let b = try #require(SearchLine("info depth 18 score cp \(actual) wdl 0 700 300 pv \(move.uci)"))
            return ReviewStanding(Comparison(best: a, played: b, practiceTolerance: false))
        }
        var result = GameReportTests().move(played: move.uci, best: other.uci, before: 1300, after: 700).assessment
        result.reviewEvidence = try ReviewEvidence(early: standing(best.0, played.0), late: standing(best.1, played.1),
                                                   playedWasBest: false)
        return ReviewedMove(assessment: result, engine: "Fixture", checked: .now)
    }

    private func row(_ item: LibraryGame, _ job: GameAnalysis, practice: Practice = Practice()) async throws -> OpeningInsights.Row {
        let report = await OpeningInsights(items: [item], analyses: [item.id: job], practice: practice,
                                           pool: MaterialPool(item))
        return try #require(report.rows.first { !$0.isAll })
    }

    @Test(arguments: [BoardPerspective.white, .black], [BoardPerspective.white, .black])
    func playedCentipawnsUseThePlayersPerspectiveBeforeResolvingDisagreement(
        mover: BoardPerspective, side: BoardPerspective
    ) async throws {
        let line = mover == .white ? "1.e4 b5 2.d3 h5 3.g4 f5 4.e5" : nimzo
        let item = try InsightsTests().game(line, id: 1, side: side)
        let ply = mover == .white ? 6 : 13
        try #require(item.game.phases.openingEnd == ply + 1)
        let sign = mover == side ? 1 : -1
        let cases: [(Int, Int, OpeningInsights.Balance?)] = [
            (50, 50, .better), (0, 0, .equal), (-50, -50, .worse), (-49, 49, .equal),
            (49, 50, nil), (50, 49, nil), (-50, 50, nil), (-49, -50, .worse), (-50, -49, .equal)
        ]
        for (early, late, expected) in cases {
            var job = GameAnalysis(item)
            let move = try review(item, at: ply, played: (early * sign, late * sign))
            if mover == side { try job.record(move, at: ply, in: item) }
            else { try job.recordReply(move, at: ply, in: item) }
            let result = try await row(item, job)
            #expect(result.examples.first?.balance == expected, "early \(early), late \(late)")
            #expect(result.evaluated == (expected == nil ? 0 : 1))
            #expect(result.short == 0 && result.examples.first?.review?.ply == ply)
            if mover == .black {
                #expect(result.name == "Nimzo-Indian Defense" && result.path == item.game.moves)
            }
        }
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func playerOnlyReviewsUseBestScoresOnTheFirstMiddlegameBoard(side: BoardPerspective) async throws {
        let moves = side == .white ? "\(nimzo) O-O" : "1.e4 Nf6 2.a4 a5 3.d4 c5 4.f4 g5 5.e5 Ng8"
        let item = try InsightsTests().game(moves, id: 1, side: side)
        let next = try #require(item.game.phases.openingEnd)
        try #require(item.game.positions[next].turn == side && next == item.game.moves.count - 1)
        let cases: [(Int, Int, OpeningInsights.Balance?)] = [
            (50, 60, .better), (50, 49, nil), (-49, -50, .worse), (-50, -49, .equal)
        ]
        for (early, late, expected) in cases {
            var job = GameAnalysis(item)
            try job.record(review(item, at: next, best: (early, late)), at: next, in: item)
            let result = try await row(item, job)
            #expect(result.examples.first?.balance == expected, "early \(early), late \(late)")
            #expect(result.examples.first?.review?.ply == next - 1)
            #expect(result.graded == 0 && result.misses == 0)
        }

        var job = GameAnalysis(item)
        try job.record(review(item, at: next), at: next, in: item)
        var practice = Practice()
        practice.toggleFinding(.skill(.middle), at: .game(item.id, next))
        #expect(try await row(item, job, practice: practice).evaluated == 0)

        // A split on the opponent's edge leaves the primary review unusable.
        let split = try review(item, at: next - 1, played: (-50, -49))
        try job.recordReply(split, at: next - 1, in: item)
        #expect(try await row(item, job).better == 1)
        // A usable played score takes priority even when the next review disagrees.
        let confirmed = try review(item, at: next - 1, played: (50, 50))
        try job.recordReply(confirmed, at: next - 1, in: item)
        #expect(try await row(item, job).worse == 1)
    }

    @Test func unstableOrDisputedNextMoveCannotSupplyTheOpeningBalance() async throws {
        let item = try InsightsTests().game("1.e4 Nf6 2.a4 a5 3.d4 c5 4.f4 g5 5.e5 Ng8", id: 1, side: .black)
        let next = try #require(item.game.phases.openingEnd)
        var job = GameAnalysis(item)
        var unstable = try review(item, at: next).assessment
        unstable.scores = .init(earlyBest: 999, earlyPlayed: 700, best: 1300, played: 700, agreed: true)
        try job.record(.init(assessment: unstable, engine: "Fixture", checked: .now), at: next, in: item)
        #expect(try await row(item, job).evaluated == 0)

        // White's pawn push attacked the knight on f6.
        let board = item.game.positions[next]
        let targets = board.newTargets(after: item.game.positions[next - 1])
        try #require(!targets.isEmpty)
        var valid = try review(item, at: next).assessment
        valid.material = MaterialReview(targets, .uncertain, "Fixture")
        try job.record(.init(assessment: valid, engine: "Fixture", checked: .now), at: next, in: item)
        #expect(try await row(item, job).better == 1)
        job.toggleDispute(next)
        try #require(job.disputed(next))
        #expect(try await row(item, job).evaluated == 0)
    }

    @Test func legacyBestScoresResolveOnlyEqualAndWorseSplits() async throws {
        let item = try InsightsTests().game("\(nimzo) O-O", id: 1)
        let next = try #require(item.game.phases.openingEnd)
        let cases: [(Int, Int, OpeningInsights.Balance?)] = [
            (1150, 1150, .better), (1149, 1150, nil), (851, 850, .worse), (850, 851, .equal)
        ]
        for (early, late, expected) in cases {
            var job = GameAnalysis(item)
            var result = GameReportTests().move(played: "e1g1", best: "a2a3", before: late, after: 500).assessment
            result.scores = .init(earlyBest: early, earlyPlayed: 500, best: late, played: 500, agreed: true)
            try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: next, in: item)
            let report = try await row(item, job)
            #expect(report.examples.first?.balance == expected, "early \(early), late \(late)")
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
            return try #require(report.rows.first { !$0.isAll })
        }
        let full = try await row()
        #expect(full.games == 10 && full.draws == 1 && full.score == (side == .white ? 0.65 : 0.35))
        #expect(full.evaluated == 10 && full.better == (side == .white ? 2 : 4))
        #expect(full.equal == 4 && full.worse == (side == .white ? 4 : 2))
        #expect(full.betterRate == (side == .white ? 0.2 : 0.4))
        #expect(full.worseRate == (side == .white ? 0.4 : 0.2))
        #expect(full.misses == (side == .white ? 0 : 10))
        items.removeLast()
        let thin = try await row()
        #expect(thin.score == nil && thin.betterRate == nil && thin.worseRate == nil)
        items.append(try fixture.game("1.d4 Nf6 2.c4 e6 3.Nc3 Bb4", id: 20, side: side, result: "0-1"))
        let short = try await row()
        #expect(short.games == 10 && short.score == full.score && short.short == 1)
        #expect(short.evaluated == 9 && short.betterRate == nil && short.worseRate == nil)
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
        let row = try #require(report.rows.first { !$0.isAll })
        #expect(row.games == 2 && row.evaluated == 0 && row.misses == 4 && row.recurring.isEmpty)
        #expect(row.examples.first?.review?.ply == 41)
    }

    @Test func recurringMissSpansOpeningsWithAnExampleFromEachFamily() async throws {
        let fixture = InsightsTests()
        let italian = "1.e4 e5 2.Nf3 Nc6 3.Bc4"
        let items = try [fixture.game(italian, id: 1), fixture.game(italian, id: 2),
                         fixture.game("1.e4 e5 2.Nf3 Nc6 3.Bb5", id: 3),
                         fixture.game("1.e4 e5 2.Nc3", id: 4)]
        var jobs = [String: GameAnalysis]()
        for item in items {
            var job = GameAnalysis(item)
            let move = item.game.moves[2].uci
            try job.record(GameReportTests().move(played: move, best: "d2d4", before: 1200, after: 500),
                           at: 2, in: item)
            jobs[item.id] = job
        }
        var practice = Practice()
        func report() async -> OpeningInsights {
            await OpeningInsights(items: items + [items[0]], analyses: jobs, practice: practice,
                                  pool: MaterialPool(items[0]))
        }
        let rows = await report().rows
        #expect(rows.count == 4)
        let all = try #require(rows.first)
        #expect(all.isAll && all.name == "White total" && all.games == 4)
        #expect(all.choices == rows.dropFirst().reduce(0) { $0 + $1.choices })
        #expect(all.graded == 4 && all.misses == 4 && all.missRate == nil)
        #expect(Set(all.decisions.map(\.id)) == Set(items.map { Exercise.game($0.id, 2) }))
        #expect(all.recurring.count == 1 && all.recurring.first?.games == 3)
        let link = try #require(all.recurring.first?.example)
        #expect(items.prefix(3).contains { $0.id == link.item.id } && link.ply == 2)
        for name in ["Italian Game", "Ruy Lopez"] {
            let row = try #require(rows.first { $0.name == name })
            #expect(row.recurring.count == 1)
            let miss = try #require(row.recurring.first)
            #expect(miss.games == 3 && miss.example.ply == 2)
            #expect(row.examples.contains { $0.id == miss.example.item.id })
        }
        // Nc3 is a different move from the same board. Excluding the Ruy Lopez
        // leaves just two distinct games with the Nf3 miss.
        #expect(rows.first { $0.name == "Vienna Game" }?.recurring.isEmpty == true)
        practice.toggleFinding(.skill(.opening), at: .game(items[2].id, 2))
        let corrected = await report()
        #expect(corrected.rows.allSatisfy { $0.recurring.isEmpty })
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
        let all = try #require(white.rows.first)
        #expect(all.isAll && all.side == .white && all.games == 3 && all.missRate == 0.25)
        #expect(Set(all.examples.map(\.id)) == Set(items.map(\.id)))
        let row = try #require(white.rows.first { !$0.isAll })
        #expect(row.name == "Italian Game" && row.games == 3 && row.graded == 12)
        #expect(row.misses == 3 && row.missRate == 0.25)
        #expect(row.recurring.count == 1 && row.recurring.first?.games == 3 && row.recurring.first?.example.ply == 0)
        practice.toggleFinding(.skill(.opening), at: .game(items[0].id, 0))
        let revised = await report(.white)
        let after = try #require(revised.rows.first { !$0.isAll })
        #expect(revised.rows.first?.graded == 11 && revised.rows.first?.recurring.isEmpty == true)
        #expect(after.graded == 11 && after.misses == 2 && after.recurring.isEmpty)
        #expect(after.decisions.allSatisfy { $0.ours && $0.id != .game(items[0].id, 0) })
    }
}
