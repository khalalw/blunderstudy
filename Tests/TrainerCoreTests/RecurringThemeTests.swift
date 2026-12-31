import Foundation
import Testing
@testable import TrainerCore

struct RecurringThemeTests {
    private func significantPhases(_ misses: [Int], positionsPerPhase: Int) -> Set<DecisionContext> {
        let total = misses.reduce(0, +)
        var comparisons = [DecisionContext: WeaknessComparison]()
        for (phase, count) in zip([Skill.opening, .middle, .end], misses) {
            let theme = FocusPool.Theme(chances: positionsPerPhase, misses: count)
            comparisons[.skill(phase)] = WeaknessComparison(theme: theme, other: 2 * positionsPerPhase,
                                                            otherMisses: total - count)
        }
        return DecisionPattern.significantThemes(comparisons)
    }

    @Test func smallGapAndDoubleTheUsualRate() {
        // Each phase has 500 distinct decisions. Compare 11% and 20% against 10%.
        #expect(significantPhases([55, 50, 50], positionsPerPhase: 500).isEmpty)
        #expect(significantPhases([100, 50, 50], positionsPerPhase: 500) == [.skill(.opening)])
    }

    @Test func sameMissRateAcrossPhasesRarelyRaisesAnyFlag() {
        var rng = DailyRandom(state: 482601)
        let trials = 2_000
        var flagged = 0
        for _ in 0..<trials {
            let counts = (0..<3).map { _ in
                (0..<120).count { _ in Int.random(in: 0..<100, using: &rng) < 12 }
            }
            if !significantPhases(counts, positionsPerPhase: 120).isEmpty { flagged += 1 }
        }
        #expect(flagged > 0 && flagged < trials / 20)
    }

    @Test func holmUsesTheRemainingCountAndStopsAtTheFirstFailure() {
        let tests = [Skill.opening: 0.01, .middle: 0.024, .end: 0.049]
        #expect(WeaknessComparison.passingHolm(tests) == [.opening, .middle, .end])
        var borderline = tests
        borderline[.middle] = 0.025
        #expect(WeaknessComparison.passingHolm(borderline) == [.opening])
    }

    @Test func periodCountsAnAttackedPiecePatternEvenWhenNoPhaseQualifies() throws {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let fixture = MaterialTests()
        var games = [LibraryGame](), jobs = [String: GameAnalysis]()
        for i in 0..<10 {
            let white = ["a3", "a4", "b3"][i / 4]
            let black = ["a6", "a5", "b6", "b5"][i % 4]
            let moves = "1.\(white) \(black) 2.e4 e5 3.Qh5 Nf6 4.Nc3"
            let item = try InsightsTests().game(moves, id: i, end: now.addingTimeInterval(Double(i - 20)))
            var job = GameAnalysis(item)
            let sound = GameReportTests().move(played: "e2e4", best: "e2e4", before: 1100, after: 1100)
            try job.record(sound, at: 2, in: item)
            var miss = GameReportTests().move(played: "b1c3", best: "h5e5", before: 1100, after: 500).assessment
            miss.material = MaterialReview([39], .exposed, "Fixture",
                example: MaterialExample(neglect: fixture.neglected, defense: fixture.defended))
            try job.record(.init(assessment: miss, engine: "Fixture", checked: now), at: 6, in: item)
            games.append(item)
            jobs[item.id] = job
        }
        let period = PeriodReport(games: games, analyses: jobs, practice: Practice(), pool: MaterialPool(games[0]),
                                  window: DateInterval(start: now.addingTimeInterval(-60), end: now), now: now)
        #expect(period.skills.recurring.isEmpty)
        #expect(period.recurringThemes.map(\.id) == [.material])
    }

    @MainActor @Test(arguments: [9, 10])
    func soundMatesCountInBothProgressAndToday(verifiedMates: Int) async throws {
        // 5/14 against 0/14 has a one-sided probability of about 0.0204.
        // It passes with two phases but fails once mate is a third testable theme.
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        var games = [LibraryGame](), jobs = [String: GameAnalysis]()
        var practice = Practice()
        for i in 0..<14 {
            let white = ["a3", "a4", "b3"][i / 5]
            let black = ["a6", "a5", "b6", "b5", "c5"][i % 5]
            let moves = "1.e4 f6 2.\(white) \(black) 3.h3 Nc6 4.Rh2 Nb8 5.h4 Nc6 6.Nh3 Nb8" +
                " 7.Nc3 Nc6 8.d4 Nb8 9.Bd2 Nc6 10.Bc4 g5 11.Qh5#"
            let item = try InsightsTests().game(moves, id: i, end: now.addingTimeInterval(Double(i - 20)))
            try #require(item.game.phases.at(4) == .opening && item.game.phases.at(20) == .middle)
            var job = GameAnalysis(item)
            let miss = i < 4 || i == 12
            var opening = GameReportTests().move(played: "h2h3", best: miss ? "b1c3" : "h2h3",
                                                 before: 1100, after: miss ? 500 : 1100).assessment
            opening.material = .init([], .clear, "Fixture")
            try job.record(.init(assessment: opening, engine: "Fixture", checked: now), at: 4, in: item)
            let mate = GameReportTests().move(played: "d1h5", best: "d1h5", before: 2000, after: 2000)
            try job.record(mate, at: 20, in: item)
            if i >= verifiedMates { practice.toggleFinding(.skill(.mate), at: .game(item.id, 20)) }
            games.append(item)
            jobs[item.id] = job
        }

        let qualifies = verifiedMates == 9
        let progress = SkillReport(items: games, analyses: jobs, practice: practice)
        var today = [DecisionPattern]()
        var rng = DailyRandom(state: 17)
        let picks = practice.queue(personal: true, library: games, minutes: 20, now: now,
                                   analyses: jobs, using: &rng) { today = $0 }
        let library = Library()
        library.useTemporaryLibrary()
        library.games = games
        library.checkpoint(Array(jobs.values))
        try #require(library.edit { $0 = practice })
        // A cold build and a cache hit must agree with direct selection, down
        // to the random state used for the next draw.
        for _ in 0..<2 {
            var seeded = DailyRandom(state: 17)
            var focus = [DecisionContext]()
            let cached = practice.queue(personal: true, library: games, minutes: 20, now: now,
                                        analyses: jobs, reports: DailyReports(library), using: &seeded) {
                focus = $0.filter(\.eligibleForFocus).map(\.id)
            }
            #expect(cached == picks)
            #expect(seeded.state == rng.state)
            #expect(focus == today.filter(\.eligibleForFocus).map(\.id))
        }
        let period = PeriodReport(games: games, analyses: jobs, practice: practice, pool: MaterialPool(games[0]),
                                  window: DateInterval(start: now.addingTimeInterval(-60), end: now), now: now)
        for patterns in [progress.patterns, today, period.skills.patterns] {
            let mate = try #require(patterns.first { $0.id == .skill(.mate) })
            #expect(mate.resolved == verifiedMates && mate.misses == 0)
            let opening = try #require(patterns.first { $0.id == .skill(.opening) })
            #expect(opening.recurring == qualifies && opening.eligibleForFocus == qualifies)
        }
        #expect((progress.recommendation?.id == .opening) == qualifies)
        let habit = await practice.suggestedHabit(games: games, analyses: jobs, now: now)
        #expect((habit?.context == .skill(.opening)) == qualifies)
        let focus = try await ReferenceFocus(games: games, analyses: jobs, practice: practice)
        #expect(focus.targets.contains { $0.context == .opening } == qualifies)
    }
}
