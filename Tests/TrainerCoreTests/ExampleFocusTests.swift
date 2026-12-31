import Foundation
import Testing
@testable import TrainerCore

extension ExampleFocus {
    /// Give the planner real qualifying evidence alongside a low baseline.
    static func fixture(_ misses: [ExampleSkill: Int], chances: Int = 10) -> ExampleFocus {
        var pool = FocusPool(decisions: 500, mistakes: 10)
        for (skill, count) in misses {
            for i in 0..<chances {
                pool.record(game: i, mistake: i < count, loss: 15, opportunities: [skill: i < count])
            }
        }
        return ExampleFocus(games: chances, pools: [pool])
    }
}

struct ExampleFocusTests {
    private func sample(_ skill: ExampleSkill = .fork, missed: Int = 6, of chances: Int = 15,
                        baseline: (Int, Int) = (100, 1000), games: [Int] = [0, 1, 2],
                        loss: Double = 20) -> FocusPool {
        var pool = FocusPool(decisions: baseline.1, mistakes: baseline.0)
        for i in 0..<chances {
            pool.record(game: games[i % games.count], mistake: i < missed, loss: loss,
                        opportunities: [skill: i < missed])
        }
        return pool
    }

    @Test func qualifiesAndRanksByTotalLostInsteadOfMissRate() {
        let focus = ExampleFocus(games: 60, pools: [
            sample(), sample(.pin, missed: 8, of: 10, loss: 12),
            sample(.skewer, missed: 9, of: 9), sample(.endgame, missed: 40, of: 1000)
        ])
        #expect(focus.ranked == [.fork, .pin])
        #expect(focus.losses == [.fork: 120, .pin: 96])
        #expect(focus.reason(for: .fork) == "You missed 6 of 15 forks in recent games, more often than your usual mistakes.")
        #expect(focus.reason(for: .endgame) == nil)
        #expect(focus.reason(for: .skewer) == nil)
        #expect(focus.select(from: [.pin, .fork], ticket: 0) == .fork)
        #expect(focus.select(from: [.pin, .fork], ticket: 9000) == .pin)
        #expect(focus.select(from: []) == nil)
    }

    @Test func needsIndependentRecentMissesAndEnoughEvidence() {
        let rejected = [
            sample(missed: 3, baseline: (0, 1000)),
            sample(games: [0]), sample(games: [0, 1]), sample(games: [20, 30, 40]),
            sample(baseline: (0, 0)), sample(baseline: (0, 1)),
            sample(missed: 13, of: 100, baseline: (12, 100)),
            sample(missed: 40, of: 1000, baseline: (120, 1000))
        ]
        for pool in rejected {
            let focus = ExampleFocus(games: 60, pools: [pool])
            #expect(focus.ranked.isEmpty)
            #expect(focus.reason(for: .fork) == nil)
        }
        // A recent pool containing only forks cannot turn older misses into a current weakness.
        let unpaired = sample(baseline: (0, 0))
        let old = sample(games: [20, 21, 22])
        #expect(ExampleFocus(games: 60, pools: [old, unpaired]).ranked.isEmpty)
        let edge = sample(missed: 4, of: 10, baseline: (0, 100), games: [19, 20, 21], loss: 0)
        let focus = ExampleFocus(games: 60, pools: [edge, unpaired])
        #expect(focus.misses[.fork] == 4 && focus.chances[.fork] == 10)
        #expect(focus.targets == [.fork])
        #expect(focus.select(from: [.pin, .fork]) == .fork)
    }

    @Test func comparesWithinPoolsAndAddsTheEvidence() throws {
        // Pooled blindly, 41/110 looks much higher than 54/1010.
        let hard = sample(missed: 40, of: 100, baseline: (4, 10))
        let easy = sample(missed: 1, of: 10, baseline: (50, 1000))
        #expect(ExampleFocus(games: 60, pools: [hard, easy]).ranked.isEmpty)
        let first = sample(missed: 3, of: 7, games: [0, 1])
        let second = sample(missed: 3, of: 8, games: [22, 23])
        #expect(ExampleFocus(games: 60, pools: [first, second]).ranked == [.fork])

        var defense = sample(.defense, missed: 3, of: 8, baseline: (1, 10))
        defense.record(game: 0, mistake: true, loss: 30, opportunities: [.defense: false])
        let row = try #require(WeaknessComparison(.defense, in: defense))
        #expect(row.other == 10 && row.otherMisses == 1)
        #expect(row.expected == 0.9)
    }

    @Test func exactTailIncludesObservedAndCorrectsForTryingMultipleThemes() throws {
        // Two misses randomly assigned among four decisions, two on theme.
        // The three possible counts have weights 1, 4 and 1 out of 6.
        let pool = sample(missed: 1, of: 2, baseline: (1, 2))
        let row = try #require(WeaknessComparison(.fork, in: pool))
        #expect(abs(WeaknessComparison.probability([row], atLeast: 1) - 5.0 / 6) < 1e-10)
        #expect(abs(WeaknessComparison.probability([row, row], atLeast: 3) - 0.25) < 1e-10)
        let borderline = sample(missed: 4, of: 10, baseline: (12, 100))
        let check = try #require(WeaknessComparison(.fork, in: borderline))
        let p = WeaknessComparison.probability([check], atLeast: 4)
        #expect(p < 0.05 && p > 0.025)
        #expect(ExampleFocus(games: 60, pools: [borderline]).ranked == [.fork])
        #expect(ExampleFocus(games: 60, pools: [borderline, sample(.pin, missed: 0)]).ranked.isEmpty)
    }

    @Test func emptyMessageDistinguishesLimitedAnalysisFromOrdinaryRates() {
        let few = ExampleFocus(games: 30, pools: [sample(missed: 0, of: 9)])
        #expect(few.emptyMessage == "Not enough analyzed games yet.")
        let enough = ExampleFocus(games: 30, pools: [sample(missed: 0, of: 10)])
        #expect(enough.emptyMessage == "Nothing stands out from your usual mistakes.")
    }

    @Test func withoutAWeaknessAllAvailableSkillsRemainInTheMix() {
        let focus = ExampleFocus(games: 60, pools: [sample(.endgame, missed: 12, of: 300)])
        let available: [ExampleSkill] = [.fork, .endgame, .mate]
        #expect((0..<6).compactMap { focus.select(from: available, ticket: $0) } == available + available)
        let store = ReferencePuzzleStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let resources = DailyResources(linked: [], range: 1000...1600, store: store)
        let planner = DailyPlanner(practice: Practice(), games: [], analyses: [:], resources: resources, now: .now,
                                   session: .init(minutes: 20, count: 10, samples: false, seed: 7))
        let choices = planner.examples([.fork: 40, .endgame: 40, .mate: 40], focus: focus)
        var random = DailyRandom(state: 7)
        let mix = planner.select(choices, using: &random)
        #expect(Set(mix.compactMap(\.slot.skill)) == Set(available))
        #expect(mix.allSatisfy { !$0.targeted && $0.slot.reason == ExampleFocus.generalReason })
    }

    @Test func recentGamesDeduplicateBoardsWithinPoolAndExcludeIneligibleDecisions() throws {
        var games = [LibraryGame](), analyses = [String: GameAnalysis]()
        var practice = Practice()
        func focus() -> ExampleFocus { ExampleFocus(games: games, analyses: analyses, practice: practice) }
        @discardableResult
        func add(_ day: String, clock: Int, sparring: Bool = false, lost: Bool = false,
                 sound: Bool = false) throws -> LibraryGame {
            let tag = sparring ? "[\(PGN.sparringTag) \"\(UUID())\"]\n" : ""
            let raw = """
            [Event "Example \(games.count)"]
            [Date "\(day)"]
            [TimeControl "\(clock)"]
            \(tag)[SetUp "1"]
            [FEN "6k1/5ppp/8/8/3r4/8/5PPP/3R2K1 w - - 0 1"]

            1.\(sound ? "Rxd4" : "Kf1") 1-0
            """
            let game = try #require(PGN.parse(Data(raw.utf8)).games.first)
            let item = LibraryGame(game: game, side: .white, imported: .distantFuture)
            #expect(item.isSparring == sparring)
            games.append(item)
            var job = GameAnalysis(item)
            let review = GameReportTests().move(played: game.moves[0].uci, best: "d1d4",
                                                before: lost ? 50 : 1100, after: lost ? 0 : sound ? 1100 : 500)
            try job.record(review, at: 0, in: item)
            analyses[item.id] = job
            return item
        }

        try add("2026.??.??", clock: 10)
        try add("2026.02.01", clock: 20, sparring: true)
        try add("2026.02.01", clock: 30, lost: true)
        #expect(focus().chances.isEmpty)
        try add("2026.01.01", clock: 60)
        try add("2026.01.02", clock: 60, sound: true)
        let item = try add("2026.01.03", clock: 120)
        games.append(item)
        #expect(focus().chances == [.hanging: 2, .endgame: 2])
        #expect(focus().misses == [.hanging: 1, .endgame: 1])
        practice.toggleFinding(.skill(.end), at: .game(item.id, 0))
        #expect(focus().misses == [.hanging: 1])
        for i in 0..<60 { try add("2026.01.10", clock: 200 + i) }
        #expect(focus().games == 60)
        #expect(focus().chances[.hanging] == 59)
        #expect(focus().ranked.isEmpty)
    }

    @Test(arguments: [true, false])
    func personalEndgamesExcludeOnlyTheSixPiecePositionWithAQueenAndTwoRooksEach(twoRooks: Bool) throws {
        let raw = """
        [Date "2026.01.01"]
        [SetUp "1"]
        [FEN "\(twoRooks ? "r2qk2r" : "r2qkb2")/pppppppp/8/8/8/8/PPPPPPPP/R2QK2R w - - 0 1"]

        1.e4 e5 1-0
        """
        let game = try #require(PGN.parse(Data(raw.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        var job = GameAnalysis(item)
        try job.record(GameReportTests().move(played: "e2e4", best: "d2d4", before: 1100, after: 500), at: 0, in: item)
        let jobs = [item.id: job]
        let focus = ExampleFocus(games: [item], analyses: jobs, practice: Practice())
        #expect(focus.misses[.endgame] == (twoRooks ? nil : 1) && focus.ranked.isEmpty)
        #expect(TacticalProbe(game.positions[0], ply: 0).options[.end] == nil)
        var practice = Practice()
        practice.toggleFinding(.skill(.opening), at: .game(item.id, 0))
        #expect(ExampleFocus(games: [item], analyses: jobs, practice: practice).chances[.endgame] == nil)
    }

    @Test func disputedAttackStopsCounting() throws {
        let raw = "[Date \"2026.01.01\"]\n\n1.e4 e5 2.Qh5 Nf6 3.Nc3 1-0"
        let game = try #require(PGN.parse(Data(raw.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let fixture = MaterialTests()
        var result = GameReportTests().move(played: "b1c3", best: "h5e5", before: 1100, after: 500).assessment
        result.material = MaterialReview([39], .exposed, "Fixture",
            example: MaterialExample(neglect: fixture.neglected, defense: fixture.defended))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 4, in: item)
        func focus() -> ExampleFocus { ExampleFocus(games: [item], analyses: [item.id: job], practice: Practice()) }
        #expect(focus().misses[.defense] == 1)
        job.toggleDispute(4)
        #expect(job.disputed(4))
        #expect(focus().chances.isEmpty)
    }

    @Test func hangingExcludesRecapturesTradesAndARefundElsewhere() throws {
        let board = try Position(fen: "6k1/5ppp/8/8/3r4/8/5PPP/3R2K1 w - - 0 1")
        let capture = try #require(board.parse("Rxd4"))
        #expect(board.takesHangingPiece(capture, previous: nil))
        let before = try Position(fen: "6k1/5ppp/8/3r4/3B4/8/5PPP/3R2K1 b - - 0 1")
        #expect(!board.takesHangingPiece(capture, previous: before))
        let guarded = try Position(fen: "3r2k1/5ppp/8/8/3r4/8/5PPP/3R2K1 w - - 0 1")
        #expect(!guarded.takesHangingPiece(capture, previous: nil))
        let trade = try Position(fen: "6k1/5ppp/8/7r/3r4/8/5PP1/3R2KR w - - 0 1")
        let result = Assessment(best: "d1d4", bestLine: ["d1d4", "h5h1"], playedLine: ["d1d4"],
                                verdict: "", detail: "", stable: true, grade: .sound,
                                witness: .init(discovery: "d1d4", best: ["d1d4"], played: ["d1d4"]))
        #expect(trade.takesHangingPiece(capture, previous: nil))
        #expect(!result.winsHangingPiece(on: trade, previous: nil))
    }
}

extension ExampleFocusTests {
    @Test func simulatedFalseAlarmsAndDetection() {
        // Two pools, 60 games, 20 decisions each. Assign opportunities before
        // grading. Themes overlap, so one miss can affect several comparisons.
        let schedule: [[ExampleSkill]] = (0..<1200).map { index in
            zip(ExampleSkill.allCases, [7, 31, 43, 61, 23, 37, 5]).compactMap { skill, interval in
                index.isMultiple(of: interval) ? skill : nil
            }
        }
        var rng = DailyRandom(state: 918273)
        let trials = 2000
        var falseAlarms = 0, detected = 0
        for _ in 0..<trials {
            var uniform = [FocusPool(), FocusPool()]
            var stronger = [FocusPool(), FocusPool()]
            for (index, skills) in schedule.enumerated() {
                let game = index / 20, pool = game % 2
                let draw = Int.random(in: 0..<100, using: &rng)
                let miss = draw < 12
                let elevated = miss || (draw < 40 && skills.contains(.fork))
                var ordinary = [ExampleSkill: Bool]()
                for skill in skills { ordinary[skill] = miss }
                uniform[pool].record(game: game, mistake: miss, loss: 20, opportunities: ordinary)
                let injected = miss == elevated ? ordinary : ordinary.mapValues { _ in true }
                stronger[pool].record(game: game, mistake: elevated, loss: 20, opportunities: injected)
            }
            if !ExampleFocus(games: 60, pools: uniform).ranked.isEmpty { falseAlarms += 1 }
            if ExampleFocus(games: 60, pools: stronger).ranked.contains(.fork) { detected += 1 }
        }
        print("Simulated players per condition \(trials), any false alarm \(falseAlarms), elevated forks detected \(detected)")
        #expect(falseAlarms < trials / 20)
        #expect(detected > trials * 3 / 4)
    }
}
