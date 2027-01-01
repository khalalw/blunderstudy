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
        #expect(both.prefix(2).map(\.opening.name) == ["White total", "Black total"])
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
        let unwon = total.examples.filter { $0.unconverted != nil }
        #expect(unwon.count == total.opening.better - total.winsFromBetter)
        #expect(Set(unwon.map(\.id)) == Set(families.flatMap(\.examples).filter { $0.unconverted != nil }.map(\.id)))
        #expect(total.choices == families.reduce(0) { $0 + $1.choices })
        let examples = families.flatMap(\.examples)
        #expect(total.examples.compactMap(\.slip).count == 5)
        #expect(Set(total.examples.compactMap(\.slip?.id)) == Set(examples.compactMap(\.slip?.id)))
        #expect(Set(total.examples.flatMap(\.decisions).map(\.id)) == Set(examples.flatMap(\.decisions).map(\.id)))
    }

    private func heldEdge(_ item: LibraryGame) throws -> GameAnalysis {
        let start = try #require(item.game.phases.openingEnd)
        var job = GameAnalysis(item)
        for ply in item.playerPlies where ply >= start - 1 {
            let move = item.game.moves[ply].uci
            try job.record(GameReportTests().move(played: move, best: move, before: 1300, after: 1300),
                           at: ply, in: item)
        }
        return job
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
        let unconverted = full.examples.filter { $0.unconverted != nil }
        #expect(unconverted.count == full.opening.better - full.winsFromBetter)
        #expect(unconverted.filter { $0.opening.result == .draw }.count == 1)
        #expect(unconverted.filter { $0.opening.result == .loss }.count == 4)
        #expect(full.examples.allSatisfy { $0.queensAtEntry == nil })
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
        """, id: 1, result: "1/2-1/2")
        try #require(item.game.phases.at(20) == .middle && item.game.positions[20].legalMoves.count == 1)
        var job = GameAnalysis(item)
        try job.record(GameReportTests().move(played: "e1e2", best: "e1e2", before: 1000, after: 1000),
                       at: 20, in: item)
        let result = try await row(item, job)
        #expect(result.graded == 0 && result.examples.first?.decisions.isEmpty == true)

        var ahead = try heldEdge(item)
        let inconsistent = GameReportTests().move(played: "e1e2", best: "e1e2", before: 1300, after: 1000)
        try ahead.record(inconsistent, at: 20, in: item)
        let forced = try await row(item, ahead)
        #expect(forced.examples.first?.slip == nil)
        guard case .unknown? = forced.examples.first?.unconverted else {
            Issue.record("A forced reply cannot be blamed for the loss")
            return
        }
    }

    @Test func anOpeningEdgeWithNoLaterTurnIsUnresolved() async throws {
        let item = try InsightsTests().game("1.e4 b5 2.d3 h5 3.g4 f5 4.e5", id: 1, result: "1/2-1/2")
        try #require(item.game.phases.openingEnd == item.game.moves.count)
        let result = try await row(item, heldEdge(item))
        guard case .unknown? = result.examples.first?.unconverted else {
            Issue.record("The game stopped before the next player decision")
            return
        }
    }

    @Test func firstObservedSlipCanBeSoundAndUsesTheClockBeforeTheMove() async throws {
        let item = try InsightsTests().game(exchanges, id: 1, result: "0-1")
        try #require(item.game.phases.middlegameStart == 15)
        var job = GameAnalysis(item)
        let fixture = GameReportTests()
        try job.record(fixture.move(played: "e1e2", best: "e1e2", before: 1300, after: 1300), at: 14, in: item)
        try job.record(fixture.move(played: "d2d3", best: "a2a3", before: 1400, after: 650), at: 18, in: item)
        let gap = try await row(item, job)
        #expect(gap.examples.first?.slip?.moment.ply == 18)
        guard case .unknown? = gap.examples.first?.unconverted else {
            Issue.record("A later loss cannot explain what happened at the unreviewed turn")
            return
        }
        try job.record(fixture.move(played: "b1c3", best: "d2d3", before: 1150, after: 1100), at: 16, in: item)
        let initial = try await row(item, job)
        #expect(initial.graded == 2 && initial.misses == 1)
        let example = try #require(initial.examples.first)
        #expect(example.decisions.map(\.missed) == [false, true])
        #expect(example.slip?.moment.ply == 16 && example.slip?.time == 3900 && example.slip?.after == .equal)
        guard case let .lost(first)? = example.unconverted else { Issue.record("Expected a confirmed loss"); return }
        #expect(first.moment.ply == 16 && first.time == 3900 && first.grade == .sound && first.evaluation == nil)
        var practice = Practice()
        practice.toggleFinding(.skill(.middle), at: .game(item.id, 16))
        let revised = try await row(item, job, practice)
        let slip = try #require(revised.examples.first?.slip)
        #expect(slip.moment.ply == 18 && slip.time == 2700 && slip.after == .worse)
        guard case .unknown? = revised.examples.first?.unconverted else { Issue.record("Disputed edge"); return }
        #expect(revised.graded == 1 && revised.choices == initial.choices)

        var unstable = fixture.move(played: "d2d3", best: "a2a3", before: 1400, after: 650).assessment
        unstable.scores = .init(earlyBest: 1800, earlyPlayed: 650, best: 1400, played: 650, agreed: true)
        try job.record(.init(assessment: unstable, engine: "Fixture", checked: .now), at: 18, in: item)
        let uncertain = try await row(item, job, practice)
        #expect(uncertain.examples.first?.slip == nil)

        try job.record(fixture.move(played: "e1e2", best: "e1e2", before: 1000, after: 1000), at: 14, in: item)
        let equal = try await row(item, job)
        #expect(equal.examples.first?.unconverted == nil && equal.examples.first?.slip?.moment.ply == 16)
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func openingEdgeUsesTheDecisionPhaseAndThePlayersOwnScores(side: BoardPerspective) async throws {
        let item = try InsightsTests().game(exchanges, id: 1, side: side, result: "1/2-1/2")
        var job = try heldEdge(item)
        let intact = try await row(item, job)
        #expect(intact.examples.first?.queensAtEntry == 0)
        guard case .held? = intact.examples.first?.unconverted else { Issue.record("Expected a held edge"); return }

        // Black's capture enters the endgame. White chooses on the first endgame board.
        let ply = side == .white ? 28 : 27
        let played = item.game.moves[ply].uci
        let best = side == .white ? "a1e1" : "d5e6"
        func standing(_ cp: Int, _ after: Int = 0) throws -> ReviewStanding {
            let a = try #require(SearchLine("info depth 18 score cp \(cp) wdl 300 700 0 pv \(best)"))
            let b = try #require(SearchLine("info depth 18 score cp \(after) wdl 0 1000 0 pv \(played)"))
            return ReviewStanding(Comparison(best: a, played: b, practiceTolerance: false))
        }
        func outcome(_ early: ReviewStanding, _ late: ReviewStanding) async throws -> GameFlowInsights.Outcome? {
            var move = GameReportTests().move(played: played, best: best, before: 1300, after: 1000).assessment
            move.reviewEvidence = ReviewEvidence(early: early, late: late, playedWasBest: false)
            try job.record(.init(assessment: move, engine: "Fixture", checked: .now), at: ply, in: item)
            return try await row(item, job).examples.first?.unconverted
        }
        guard case let .lost(loss)? = try await outcome(standing(150), standing(175)) else {
            Issue.record("Expected a loss at the transition")
            return
        }
        #expect(loss.moment.ply == ply && loss.phase == (side == .white ? .end : .middle))
        #expect(loss.grade == .miss && loss.evaluation == "+1.75 → 0.00")
        guard case let .lost(small)? = try await outcome(standing(50, 49), standing(51, 49)) else {
            Issue.record("Expected a small shift across the half-pawn boundary")
            return
        }
        #expect(small.grade == .sound && small.evaluation == "+0.51 → +0.49")
        guard case .unknown? = try await outcome(standing(51, 50), standing(51, 49)) else {
            Issue.record("The two searches disagree on whether the edge was lost")
            return
        }
    }

    private var sixPieces: String {
        """
        \(exchanges) Bxf3+ 16.gxf3 Rxd3 17.Kxd3 f5 18.Re7 Kd8 19.Rxf7 h6 20.Rxf5 c5 21.Rxc5 Rf8
        22.Rxc7 Rxf3+ 23.Kc4 Rxf2 24.Rxb7 Rxh2 25.Ra7 Rxc2+ 26.Kd4 Rxb2 27.Rxa6 Rxa2
        """
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func openingTraceRechecksBothCapturesIntoFivePieces() async throws {
        // R1xa2 wins. Rxh6 draws. The root has six pieces, outside the local tables.
        let item = try InsightsTests().game("\(sixPieces) 28.Rxh6", id: 1, result: "1/2-1/2")
        let ply = try #require(item.playerPlies.last)
        var job = try heldEdge(item)
        let move = GameReportTests().move(played: "a6h6", best: "a1a2", before: 1150, after: 1100)
        try job.record(move, at: ply, in: item)
        job.add(EndingReview(rules: EndingReview.version, catalog: EndgameTables.catalog,
                             reviewed: move.checked, checked: .now, before: nil, best: .loss, played: .draw), at: ply)
        let report = try await row(item, job)
        guard case let .lost(loss)? = report.examples.first?.unconverted else {
            Issue.record("The winning capture should establish the lost edge")
            return
        }
        #expect(loss.moment.ply == ply && loss.evaluation == "Win → Draw" && loss.grade == .miss)
    }

    @Test(arguments: [BoardPerspective.white, .black], [false, true])
    func exactEdgesUseOnlyTheVerifiedRootOrContinuations(side: BoardPerspective, entering: Bool) async throws {
        let capture = side == .white ? "28.Rxh6" : "28.Ra3 Rxa1"
        let covered = side == .white ? "28.Ra3 Rxa1 29.Rxa1" : "28.Rxh6 Rxa1"
        let item = try InsightsTests().game("\(sixPieces) \(entering ? capture : covered)", id: 1,
                                           side: side, result: "1/2-1/2")
        let ply = try #require(item.playerPlies.last)
        let board = item.game.positions[ply]
        try #require(board.smallEnding != entering && item.game.positions[ply + 1].smallEnding)
        var job = try heldEdge(item)
        if entering {
            let best = side == .white ? "a1a2" : "a2a3"
            let alternate = try #require(board.parse(best))
            try #require(board.playing(alternate).smallEnding)
            // A winning continuation overrides even a sound grade on the earlier search.
            let engine = GameReportTests().move(played: item.game.moves[ply].uci, best: best, before: 1150, after: 1100)
            try job.record(engine, at: ply, in: item)
            #expect(job.grade(at: ply) == .sound)
        }
        let flow = try await row(item, job)
        let opening = try #require(flow.examples.first?.opening)
        let original = try #require(job.results[ply])
        // Simulate the set returned by the local recheck. Child results are for the opponent.
        func outcome(_ before: EndgameOutcome?, _ best: EndgameOutcome?, _ played: EndgameOutcome?,
                     verified: Bool = true) -> GameFlowInsights.Outcome? {
            var saved = job
            saved.add(EndingReview(rules: EndingReview.version, catalog: EndgameTables.catalog,
                                   reviewed: original.checked, checked: .now, before: before, best: best, played: played),
                      at: ply)
            return GameFlowInsights.Row.inspect(opening, job: saved, practice: Practice(),
                                                verified: verified ? [.game(item.id, ply)] : [])?.game.unconverted
        }
        let before: EndgameOutcome? = entering ? nil : .win
        let best: EndgameOutcome? = entering ? .loss : nil
        guard case .held? = outcome(before, nil, .loss) else { Issue.record("The played move still wins"); return }
        for played in [EndgameOutcome.draw, .win] {
            guard case let .lost(loss)? = outcome(before, best, played) else {
                Issue.record("A win was available in the tables")
                return
            }
            #expect(loss.moment.ply == ply && loss.phase == .end && loss.grade == .miss)
            #expect(loss.after == (played == .draw ? .equal : .worse))
            #expect(loss.evaluation == (played == .draw ? "Win → Draw" : "Win → Loss"))
        }
        for result in [outcome(before, best, .loss, verified: false), outcome(before, best, .draw, verified: false),
                       outcome(before, best, nil),
                       outcome(nil, nil, .draw), outcome(nil, .win, .draw)] {
            guard case .unknown? = result else { Issue.record("Cannot fill a table gap with an engine score"); return }
        }
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func forcedTableTurnsCannotExplainAnEdgeLoss(side: BoardPerspective) async throws {
        let line = side == .white ? "28.Ra3 Rxa1 29.Kc3 Rxa3+ 30.Kb2 Rc3 31.Ka1 Rb3 32.Ka2"
                                  : "28.Rxh6 Ra7 29.Rxa7 Kc8 30.Rb6 Kd8"
        let item = try InsightsTests().game("\(sixPieces) \(line)", id: 1, side: side, result: "1/2-1/2")
        let ply = try #require(item.playerPlies.last)
        try #require(item.game.positions[ply].smallEnding && item.game.positions[ply].legalMoves.count == 1)
        var job = try heldEdge(item)
        let flow = try await row(item, job)
        let opening = try #require(flow.examples.first?.opening)
        let move = try #require(job.results[ply])
        job.add(EndingReview(rules: EndingReview.version, catalog: EndgameTables.catalog,
                             reviewed: move.checked, checked: .now, before: .win, best: nil, played: .draw), at: ply)
        let sample = GameFlowInsights.Row.inspect(opening, job: job, practice: Practice(), verified: [.game(item.id, ply)])
        guard case .unknown? = sample?.game.unconverted else { Issue.record("The player had no choice"); return }
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func cachedTableVerdictsCannotBypassTheLocalRecheck(side: BoardPerspective) async throws {
        let item = try InsightsTests().game("\(exchanges) Rhe8+", id: 1, side: side, result: "1/2-1/2")
        var job = try heldEdge(item)
        let end = try #require(item.playerPlies.last)
        try #require(item.game.phases.at(end) == .end && !item.game.positions[end].smallEnding)
        let move = try #require(job.results[end])
        job.add(EndingReview(rules: EndingReview.version, catalog: EndgameTables.catalog,
                             reviewed: move.checked, checked: .now, before: .win, best: nil, played: .draw), at: end)
        #expect(job.grade(at: end) == .miss)
        let flow = try await row(item, job)
        guard case .unknown? = flow.examples.first?.unconverted else {
            Issue.record("An exact verdict superseded the earlier engine review")
            return
        }
    }

    private let queenTrade = """
    1.e4 e5 2.Nf3 Nc6 3.Bb5 Nf6 4.Bxc6 dxc6 5.Nxe5 Bd6 6.Nc4 Be6 7.Nxd6+ Qxd6
    8.Nc3 O-O 9.d3 Rad8 10.Bg5 h6 11.Bxf6 gxf6 12.Nd5 Bxd5 13.exd5 Qxd5 14.Qf3 Qxf3 15.gxf3
    """

    @Test func queensAtEntryIgnoreTheLaterQueenTrade() async throws {
        let item = try InsightsTests().game(queenTrade, id: 1)
        // With QRR on both sides the middlegame continues until 14...Qxf3.
        try #require(item.game.phases.endgameStart == 28)
        #expect(item.game.positions.last?.endgameType == .rook)
        let report = try await row(item, GameAnalysis(item))
        let example = try #require(report.examples.first)
        #expect(example.endgame?.san == "Qxf3" && example.queensAtEntry == 1)
        #expect(example.typeAtEntry == .heavy)
        #expect(report.entries(.type(.heavy)).unconfirmed == 1)
        #expect(report.entries(.type(.rook)).count == 0)
        #expect(report.entries(.queens).count == 1 && report.entries(.queenless).count == 0)
    }

    @Test func entryRatesUseTheFirstEndgameBoardAndTheSelectedMaterialOnly() async throws {
        var games = [LibraryGame]()
        var jobs = [String: GameAnalysis]()
        for i in 0..<14 {
            let line = i == 13 ? "1.e4 e5" : i == 9 ? queenTrade : exchanges
            let result = (7...9).contains(i) ? (i == 7 ? "1/2-1/2" : "0-1") : "1-0"
            let item = try InsightsTests().game(line, id: i + 1, result: result)
            games.append(item)
            // Ten confirmed edges, one equal, one worse, one unreviewed and one without an endgame.
            guard i < 12 else { continue }
            let ply = try #require(item.game.phases.endgameStart)
            let played = item.game.moves[ply].uci
            let score = i < 10 ? 1300 : i == 10 ? 1000 : 700
            var job = GameAnalysis(item)
            try job.record(GameReportTests().move(played: played, best: played, before: score, after: score),
                           at: ply, in: item)
            jobs[item.id] = job
        }
        let flow = await GameFlowInsights(items: games + [games[0]], analyses: jobs, practice: Practice(),
                                          pool: MaterialPool(games[0]))
        let total = try #require(flow.rows.first { $0.opening.isAll })
        #expect(total.opening.games == 14 && total.opening.better == 0 && total.winRate == nil)
        let all = total.entries(.all)
        #expect(all.count == 13 && all.better == 10 && all.equal == 1 && all.worse == 1 && all.unconfirmed == 1)
        #expect(all.winsFromBetter == 7 && all.winRate == 0.7)
        let mixed = total.entries(.type(.mixed))
        #expect(mixed.better == 9 && mixed.winsFromBetter == 7 && mixed.winRate == nil)
        #expect(total.entries(.type(.heavy)).better == 1 && total.entries(.type(.heavy)).winsFromBetter == 0)
        let filters: [GameFlowInsights.EntryFilter] = [.queens, .queenless] + EndgameType.allCases.map { .type($0) }
        for filter in filters {
            let group = total.entries(filter)
            let listed = total.examples.filter(filter.includes)
            #expect(group.count == listed.count)
            #expect(!listed.contains { $0.endgame == nil })
            #expect(group.count == flow.rows.dropFirst().reduce(0) { $0 + $1.entries(filter).count })
        }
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
