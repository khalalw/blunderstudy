import Foundation
import Testing
@testable import TrainerCore

struct GameFlowInsightsTests {
    private let exchanges = """
    1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 4.Bxc6 dxc6 5.Nxe5 Qd4 6.Nf3 Qxe4+ 7.Qe2 Qxe2+
    8.Kxe2 {[%clk 0:00:39]} Be6 9.Nc3 {[%clk 0:00:27]} O-O-O 10.d3 Nf6 11.Bg5 Be7
    12.Bxf6 Bxf6 13.Ne4 Bd5 14.Nxf6 gxf6 15.Rhe1
    """

    private func row(_ item: LibraryGame, _ job: GameAnalysis, _ practice: Practice = Practice()) async throws
        -> GameFlowInsights.Row {
        let report = await GameFlowInsights(items: [item], analyses: [item.id: job], practice: practice,
                                            pool: MaterialPool(item))
        return try #require(report.rows.first { !$0.opening.isAll })
    }

    @Test func allOpeningsCombinesFilteredGamesBeforeApplyingRateMinimums() async throws {
        let nimzo = "d4 Nf6 c4 e6 Nc3 Bb4 Qc2 b6 e3 Bb7 Nf3 Ne4 Bd3 f5 O-O"
        let items = try (0..<12).map { i in
            let black = i == 10
            let result = i < 5 ? "1-0" : i == 5 ? "1/2-1/2" : "0-1"
            let text = """
            [White "\(black ? "Guest" : "Student")"]
            [Black "\(black ? "Student" : "Guest \(i)")"]
            [EndDate "\(i == 11 ? "2025.01.01" : "2025.01.20")"]
            [EndTime "\(10 + i):00:00"]
            [Timezone "UTC"]

            \(i.isMultiple(of: 2) ? nimzo : exchanges) \(result)
            """
            let game = try #require(PGN.parse(Data(text.utf8)).games.first)
            return LibraryGame(game: game, side: black ? .black : .white, imported: .now)
        }
        let now = try #require(items[10].game.playedAt)
        let fixture = GameReportTests()
        var jobs = [String: GameAnalysis]()
        for (i, item) in items.prefix(10).enumerated() {
            var job = GameAnalysis(item)
            if i.isMultiple(of: 2) {
                let slip = fixture.move(played: "e1g1", best: "a2a3", before: 1300, after: 700)
                try job.record(slip, at: 14, in: item)
            } else {
                for ply in [14, 16, 28] {
                    let move = item.game.moves[ply].uci
                    try job.record(fixture.move(played: move, best: move, before: 1300, after: 1300), at: ply, in: item)
                }
            }
            jobs[item.id] = job
        }
        func report(side: BoardPerspective?) async -> [GameFlowInsights.Row] {
            await GameFlowInsights(items: items + [items[0]], analyses: jobs, practice: Practice(),
                                   pool: MaterialPool(items[0]), days: 7, side: side, now: now).rows
        }
        let both = await report(side: nil)
        #expect(both.prefix(2).map(\.opening.side) == [.white, .black])
        #expect(both.prefix(2).allSatisfy { $0.opening.isAll })
        let black = await report(side: .black)
        #expect(black.first?.examples.map(\.id) == [items[10].id])
        let white = await report(side: .white)
        let total = try #require(white.first)
        let families = white.dropFirst()
        #expect(total.opening.isAll && total.opening.side == .white && families.count == 2)
        #expect(total.examples.map(\.id) == items.prefix(10).reversed().map(\.id))
        #expect(total.opening.games == 10 && total.opening.score == 0.55 && total.opening.betterRate == 1)
        #expect(total.winsFromBetter == 5 && total.winRate == 0.5)
        #expect(total.endgames == 5 && total.endBetter == 5)
        #expect(total.graded == 10 && total.misses == 5 && total.missRate == 0.5)
        #expect(families.allSatisfy { !$0.opening.isAll && $0.winRate == nil && $0.missRate == nil && $0.opening.score == nil })
        #expect(total.choices == families.reduce(0) { $0 + $1.choices })
        let examples = families.flatMap(\.examples)
        #expect(total.examples.compactMap(\.slip).count == 5)
        #expect(Set(total.examples.compactMap(\.slip?.id)) == Set(examples.compactMap(\.slip?.id)))
        #expect(Set(total.examples.flatMap(\.decisions).map(\.id)) == Set(examples.flatMap(\.decisions).map(\.id)))
    }

    @Test func winsFromConfirmedOpeningEdgesAndMiddleMissesHaveIndependentSamples() async throws {
        let line = "d4 Nf6 c4 e6 Nc3 Bb4 Qc2 b6 e3 Bb7 Nf3 Ne4 Bd3 f5 O-O"
        var items = [LibraryGame]()
        var jobs = [String: GameAnalysis]()
        for i in 1...11 {
            let result = i <= 5 || i == 11 ? "1-0" : i == 6 ? "1/2-1/2" : "0-1"
            let item = try InsightsTests().game(line, id: i, result: result)
            try #require(item.game.phases.openingEnd == 14)
            items.append(item)
            var job = GameAnalysis(item)
            // The first middlegame review supplies the opening balance on this same board.
            if i != 11 {
                let start = i == 1 ? 1000 : 1300
                let move = GameReportTests().move(played: "e1g1", best: "a2a3", before: start, after: 700)
                try job.record(move, at: 14, in: item)
            } else {
                let move = GameReportTests().move(played: "f7f5", best: "d7d6", before: 1500, after: 700)
                try job.recordReply(move, at: 13, in: item)
            }
            jobs[item.id] = job
        }
        let other = try InsightsTests().game(line, id: 12, clock: "300")
        func report() async throws -> GameFlowInsights.Row {
            let flow = await GameFlowInsights(items: items + [items[0], other], analyses: jobs, practice: Practice(),
                                              pool: MaterialPool(items[0]))
            return try #require(flow.rows.first { !$0.opening.isAll })
        }
        let full = try await report()
        #expect(full.opening.games == 11 && full.opening.better == 10 && full.opening.equal == 1)
        #expect(full.opening.wins == 6 && full.winsFromBetter == 5 && full.winRate == 0.5)
        #expect(full.endgames == 0 && full.endEvaluated == 0)
        #expect(full.choices == 11 && full.graded == 10 && full.misses == 10 && full.missRate == 1)
        #expect(full.examples.compactMap(\.slip).count == 9)
        items.removeLast()
        let thin = try await report()
        #expect(thin.opening.better == 9 && thin.winRate == nil && thin.missRate == 1)
        items.removeLast()
        let sparse = try await report()
        #expect(sparse.graded == 9 && sparse.missRate == nil)
    }

    @Test func forcedRecaptureIsExcludedEvenWithAGrade() async throws {
        let item = try InsightsTests().game("""
        1.h3 h6 2.Rh2 g6 3.Na3 b6 4.e4 e5 5.Nf3 Nc6 6.Bb5 a6 7.Bxc6 dxc6
        8.Nxe5 Qd4 9.Nf3 Qxe4+ 10.Qe2 Qxe2+ 11.Kxe2
        """, id: 1)
        try #require(item.game.phases.at(20) == .middle && item.game.positions[20].legalMoves.count == 1)
        var job = GameAnalysis(item)
        try job.record(GameReportTests().move(played: "e1e2", best: "e1e2", before: 1000, after: 1000),
                       at: 20, in: item)
        let result = try await row(item, job)
        #expect(result.graded == 0 && result.examples.first?.decisions.isEmpty == true)
    }

    @Test func firstObservedSlipCanBeSoundAndUsesTheClockBeforeTheMove() async throws {
        let item = try InsightsTests().game(exchanges, id: 1)
        try #require(item.game.phases.middlegameStart == 15)
        var job = GameAnalysis(item)
        let fixture = GameReportTests()
        try job.record(fixture.move(played: "b1c3", best: "d2d3", before: 1150, after: 1100), at: 16, in: item)
        try job.record(fixture.move(played: "d2d3", best: "a2a3", before: 1400, after: 650), at: 18, in: item)
        let initial = try await row(item, job)
        #expect(initial.graded == 2 && initial.misses == 1)
        let example = try #require(initial.examples.first)
        #expect(example.decisions.map(\.missed) == [false, true])
        #expect(example.slip?.moment.ply == 16 && example.slip?.time == 3900 && example.slip?.after == .equal)
        var practice = Practice()
        practice.toggleFinding(.skill(.middle), at: .game(item.id, 16))
        let revised = try await row(item, job, practice)
        let slip = try #require(revised.examples.first?.slip)
        #expect(slip.moment.ply == 18 && slip.time == 2700 && slip.after == .worse)
        #expect(revised.graded == 1 && revised.choices == initial.choices)

        var unstable = fixture.move(played: "d2d3", best: "a2a3", before: 1400, after: 650).assessment
        unstable.scores = .init(earlyBest: 1800, earlyPlayed: 650, best: 1400, played: 650, agreed: true)
        try job.record(.init(assessment: unstable, engine: "Fixture", checked: .now), at: 18, in: item)
        let uncertain = try await row(item, job, practice)
        #expect(uncertain.examples.first?.slip == nil)
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func endgameUsesTheTransitionBoardAndOnlyTheMoverCountsThatChoice(side: BoardPerspective) async throws {
        let item = try InsightsTests().game(exchanges, id: 1, side: side)
        try #require(item.game.phases.endgameStart == 28)
        var job = GameAnalysis(item)
        let fixture = GameReportTests()
        let transition = fixture.move(played: "g7f6", best: "d5e6", before: 1300, after: 700)
        if side == .black {
            try job.record(transition, at: 27, in: item)
        } else {
            let white = fixture.move(played: "h1e1", best: "a1e1", before: 1000, after: 500)
            try job.record(white, at: 28, in: item)
            let fallback = try await row(item, job)
            #expect(fallback.endEqual == 1 && fallback.graded == 0)
            var practice = Practice()
            practice.toggleFinding(.skill(.end), at: .game(item.id, 28))
            let disputed = try await row(item, job, practice)
            #expect(disputed.endgames == 1 && disputed.endEvaluated == 0)
            try job.recordReply(transition, at: 27, in: item)
        }
        let summary = try await row(item, job)
        #expect(summary.endgames == 1 && summary.endEvaluated == 1)
        #expect(summary.endBetter == (side == .white ? 1 : 0) && summary.endWorse == (side == .white ? 0 : 1))
        #expect(summary.graded == (side == .white ? 0 : 1) && summary.graded == summary.misses)
        let example = try #require(summary.examples.first)
        #expect(example.endgame?.ply == 27 && example.endBalance == (side == .white ? .better : .worse))
        #expect(example.slip?.moment.ply == (side == .black ? 27 : nil))
    }
}
