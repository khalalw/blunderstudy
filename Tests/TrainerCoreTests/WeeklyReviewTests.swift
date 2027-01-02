import Foundation
import Testing
@testable import TrainerCore

struct WeeklyReviewTests {
    let feedback = Date(timeIntervalSince1970: 1_800_000_000)
    let day = 86_400.0
    let original = "1.d4 e6 2.c4 Bb4+ 3.Qd2"
    let another = "1.d4 e6 2.c4 d5 3.e3 Bb4+ 4.Qd2"

    private func game(_ moves: String, _ id: Int, _ age: Double, clock: String = "600+5") throws -> LibraryGame {
        try InsightsTests().game(moves, id: id, clock: clock, end: feedback.addingTimeInterval(age * day))
    }

    private func check(_ game: LibraryGame, engine: String = "Fixture", preset: AnalysisProfile.Preset = .quick,
                       budgets: [Int] = [40_000, 120_000]) throws -> GameAnalysis {
        var job = GameAnalysis(game)
        for ply in game.playerPlies {
            let played = game.game.moves[ply].uci
            let best = game.game.positions[ply].inCheck ? "c1d2" : played
            let result = Assessment(best: best, bestLine: [best], playedLine: [played], verdict: "", detail: "",
                stable: true, grade: played == best ? .sound : .miss, material: MaterialReview([], .clear, ""),
                witness: SearchWitness(discovery: best, best: [best], played: [played]),
                searchProfile: AnalysisProfile(preset), comparisonBudgets: budgets)
            try job.record(.init(assessment: result, engine: engine, checked: game.imported), at: ply, in: game)
        }
        return job
    }

    private func practice(_ game: LibraryGame, _ jobs: [String: GameAnalysis]) throws -> Practice {
        var practice = Practice()
        let board = game.game.positions[4]
        for (offset, uci) in [(0.0, "d1d2"), (0.5, "c1d2"), (2.0, "c1d2")] {
            let date = feedback.addingTimeInterval(day * offset)
            let previous = practice
            practice.finish()
            practice.start(items: [.game(game.id, 4)], minutes: 0)
            practice.trackChanges(from: previous, games: [game], analyses: jobs, now: date)
            let index = try #require(practice.currentObservation)
            practice.display(index, position: board, games: [game], now: date, rate: 0, draw: 99)
            let before = practice
            let move = try #require(board.parse(uci))
            try #require(practice.submit(move, library: [game], analyses: jobs, now: date) == true)
            if uci == "d1d2" {
                let initial = try #require(jobs[game.id]?.results[4]?.assessment)
                let answer = try #require(practice.answer)
                practice.record(initial, for: answer.id, library: [game])
            }
            practice.trackChanges(from: before, games: [game], analyses: jobs, now: date)
            let answer = try #require(practice.answer)
            practice.sawSkillFeedback(answer.id, games: [game], analyses: jobs, now: date)
        }
        practice.finish()
        return practice
    }

    @Test func firstTryEarlyReturnAndDelayedRecallStaySeparateFromGameResults() throws {
        let item = try game(original, 1, -1)
        let early = try game("1.d4 e6 2.c4 Nf6 3.Nf3 Bb4+ 4.Qd2", 2, 1)
        let missed = try game(another, 3, 3)
        let held = try game("1.d4 e6 2.c4 b6 3.g3 Bb4+ 4.Bd2", 4, 4)
        let repeatGame = try game(original, 5, 5)
        let atEnd = try game("1.d4 e6 2.c4 h6 3.a3 Bb4+ 4.Bd2", 6, 7)
        let games = [item, early, missed, held, repeatGame, atEnd]
        let jobs = try Dictionary(uniqueKeysWithValues: games.map { ($0.id, try check($0)) })
        let practice = try practice(item, jobs)
        let report = PeriodReport(games: games + games, analyses: jobs, practice: practice, pool: MaterialPool(item),
                                  window: DateInterval(start: feedback, duration: 7 * day), now: atEnd.imported)
        #expect(report.practiced == [.skill(.check), .skill(.opening)])
        #expect(report.firstTries.map(\.id) == [practice.attempts[0].id])
        #expect(report.firstTries.first?.score == .miss)
        #expect(report.retention.map(\.id) == [practice.attempts[2].id])
        #expect(report.transfer.feedback == nil)
        let checks = try #require(report.later.first)
        #expect(checks.id == .skill(.check) && checks.original?.id == practice.attempts[0].id)
        #expect(checks.recall?.id == practice.attempts[2].id)
        #expect(checks.complete == 4 && checks.games == 4 && checks.repeats == 1)
        #expect(checks.sound == 1 && checks.graded == 3)
        let example = try #require(report.comparison)
        #expect(example.original.id == practice.attempts[0].id)
        #expect(example.review?.id == practice.attempts[2].id)
        #expect(example.later.moment.item.id == held.id && example.later.grade == .sound)
        let beforeReview = PeriodReport(games: games, analyses: jobs, practice: practice, pool: MaterialPool(item),
            window: DateInterval(start: feedback, duration: 1.5 * day), now: atEnd.imported)
        #expect(beforeReview.comparison?.later.moment.item.id == early.id)
        #expect(beforeReview.comparison?.review == nil)

        var session = DailySession(minutes: 5, count: 1, samples: false, seed: 1)
        session.finished = true
        session.results = [DailyResult(kind: .decision, due: true, reason: "", seconds: 9, completed: true,
            review: .attempt(practice.attempts[2].id, nil))]
        // Periods exclude the endpoint. At the instant the last game
        // ends the previous eligible decision is still the newest one.
        let prior = practice.laterComparison(for: session, games: games, analyses: jobs, now: held.imported)
        #expect(prior?.later.moment.item.id == missed.id)
        let matched = practice.laterComparison(for: session, games: games, analyses: jobs,
                                               now: held.imported.addingTimeInterval(1))
        #expect(matched?.later.moment.item.id == held.id)
        session.results[0].review = .attempt(UUID(), nil)
        #expect(practice.laterComparison(for: session, games: games, analyses: jobs, now: held.imported) == nil)

        #expect(checks.missesAfterRecall.map(\.item.id) == [missed.id])
        #expect(report.nextPractice?.moments.map(\.item.id) == [missed.id])
        #expect(report.recurringThemes.isEmpty)
    }

    @Test func matchesTheOriginalCheckAndCountsPriorExposureAcrossClocks() throws {
        let item = try game(original, 1, -1)
        let other = try game(another, 2, 1, clock: "600")
        let same = try game(another, 3, 3)
        let fresh = try game("1.d4 e6 2.c4 h6 3.Nf3 Bb4+ 4.Qd2", 4, 4)
        let games = [fresh, item, same, other]
        var jobs = try Dictionary(uniqueKeysWithValues: games.map { ($0.id, try check($0)) })
        var practice = try practice(item, jobs)
        func report() -> LaterDecisions? {
            PeriodReport(games: games, analyses: jobs, practice: practice, pool: MaterialPool(item),
                         window: DateInterval(start: feedback, duration: 7 * day), now: fresh.imported).later.first
        }
        #expect(report()?.games == 2 && report()?.repeats == 1 && report()?.graded == 1)
        for mismatch in [try check(fresh, engine: "Different"), try check(fresh, preset: .deep),
                         try check(fresh, budgets: [120_000, 240_000]), GameAnalysis(fresh)] {
            jobs[fresh.id] = mismatch
            #expect(report()?.graded == 0 && report()?.choices.count == 1)
            #expect(report()?.complete == 1 && report()?.missesAfterRecall.isEmpty == true)
            let skill = try #require(report())
            #expect(LaterComparison(skill, practice: practice, analyses: jobs) == nil)
        }
        jobs[fresh.id] = try check(fresh)
        practice.toggleFinding(.skill(.check), at: .game(fresh.id, 6))
        #expect(report()?.choices.isEmpty == true && report()?.excluded == 1)
        practice.toggleFinding(.skill(.check), at: .game(item.id, 4))
        #expect(report() == nil)
        practice.toggleFinding(.skill(.check), at: .game(item.id, 4))
        jobs[item.id] = try check(item, preset: .max)
        #expect(report() == nil)
    }

    @Test func forcedRepliesAndGamesAlreadyInProgressStayOutOfTheNinetyDayWindow() throws {
        let item = try game(original, 1, -1)
        let startsAtFeedback = try game("1.d4 e6 2.c4 Nf6 3.Nf3 Bb4+ 4.Qd2", 2, 600 / day)
        let forced = try game("1.h4 Nc6 2.a4 Nb4 3.h5 Nxc2+ 4.Qxc2", 3, 1)
        try #require(forced.game.positions[6].inCheck && forced.game.positions[6].legalMoves.count == 1)
        let atCutoff = try game(another, 4, 90)
        let tooLate = try game("1.d4 e6 2.c4 b6 3.g3 Bb4+ 4.Bd2", 5, 91)
        let games = [item, startsAtFeedback, forced, atCutoff, tooLate]
        let jobs = [item.id: try check(item), atCutoff.id: try check(atCutoff)]
        let history = try practice(item, jobs)
        let report = PeriodReport(games: games, analyses: jobs, practice: history, pool: MaterialPool(item),
                                  window: DateInterval(start: feedback, duration: 92 * day), now: tooLate.imported)
        let checks = try #require(report.later.first)
        #expect(checks.choices.map(\.moment.item.id) == [atCutoff.id])
        #expect(checks.games == 2 && checks.complete == 1 && checks.graded == 1)
        var revealed = history
        revealed.measurements?.reveal(.game(atCutoff.id, 6), board: atCutoff.game.positions[6], at: feedback)
        let historical = PeriodReport(games: games, analyses: jobs, practice: revealed, pool: MaterialPool(item),
            window: DateInterval(start: feedback.addingTimeInterval(89 * day), duration: 3 * day), now: tooLate.imported)
        #expect(historical.later.first?.repeats == 1 && historical.later.first?.choices.isEmpty == true)
    }
}
