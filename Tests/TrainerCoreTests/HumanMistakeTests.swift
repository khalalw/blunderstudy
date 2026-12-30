import Foundation
import Testing
@testable import TrainerCore

struct HumanMistakeTests {
    private func pair(_ best: String, _ played: String, loss: Int = 0) throws -> Comparison {
        func line(_ score: String, _ move: String, _ loss: Int) throws -> SearchLine {
            try #require(SearchLine("info depth 18 score \(score) wdl 0 \(1000 - loss) \(loss) pv \(move)"))
        }
        return try Comparison(best: line(best, "e2e4", 0), played: line(played, "d2d4", loss),
                              practiceTolerance: false)
    }

    private func saved(_ first: Comparison, _ second: Comparison? = nil) -> Assessment {
        let last = second ?? first
        var result = last.assessment(earlier: first)
        result.reviewEvidence = ReviewEvidence(early: ReviewStanding(first), late: ReviewStanding(last),
                                               playedWasBest: false)
        result.scores = MatchedScores(earlyBest: first.best.expected, earlyPlayed: first.played.expected,
                                      best: last.best.expected, played: last.played.expected,
                                      agreed: first.outcome == last.outcome)
        return result
    }

    @Test func savedScoresCanGradeTheGameMoveWithoutConfirmingAnAnswerForToday() async throws {
        let game = try #require(PGN.parse(Data("1.Nf3 Nf6 2.d4 d5 1/2-1/2".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let comparison = try pair("cp 0", "cp -180")
        let original = saved(comparison)
        #expect(original.grade == nil && original.requiresMissConfirmation)
        var job = GameAnalysis(item)
        try job.record(.init(assessment: original, engine: "Fixture", checked: .now), at: 2, in: item)
        let jobs = [item.id: job]
        var practice = Practice()
        let store = ReferencePuzzleStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let resources = DailyResources(linked: [], range: 1000...1600, store: store)
        let planner = DailyPlanner(practice: practice, games: [item], analyses: jobs, resources: resources,
                                   now: .now, session: DailySession(minutes: 5, count: 1, samples: false, seed: 1))
        let options = await planner.choices()
        let choice = try #require(options.first)
        #expect(choice.slot.kind == .sample)
        #expect(!options.contains { $0.exercise == .game(item.id, 2) })
        #expect(job.grade(at: 2) == .miss)
        let exercise = Exercise.game(item.id, 2)
        practice.start(items: [exercise], minutes: 5)
        #expect(practice.answer == nil)
        practice.submit(game.moves[2], library: [item], analyses: jobs)
        #expect(practice.answer?.score == .miss)
        #expect(comparison.reviewAnswer(earlier: comparison, saved: nil).grade == .miss)
        #expect(job.results[2]?.assessment == original)
    }

    @Test func publishedCurveClipsOnlyTheComparison() throws {
        let high = ReviewStanding(try pair("cp 5000", "cp 1000"))
        let low = ReviewStanding(try pair("cp -1000", "cp -5000"))
        #expect(high.humanLoss == 0 && low.humanLoss == 0)
        #expect(high.loss > 0 && low.loss > 0)
        let pct = try #require(high.best.humanWinPercent)
        #expect(abs(pct - 97.5447) < 0.001)
        #expect(try ReviewStanding(pair("cp 0", "cp 0")).best.humanWinPercent == 50)
    }

    @Test func earlySlipAndBlundersFromEitherSideOfEquality() throws {
        let slip = saved(try pair("cp 114", "cp 56", loss: 250))
        #expect(slip.humanMistake == false)
        #expect(slip.grade == .miss)
        let worse = saved(try pair("cp -180", "cp -500"))
        let winning = saved(try pair("cp 700", "cp 250"))
        #expect(worse.humanMistake == true && winning.humanMistake == true)
        // The historical WDL rule abstains on these large centipawn gaps.
        #expect(worse.grade == nil && winning.grade == nil)
    }

    @Test func bothUnroundedDropsMustExceedTen() throws {
        let justBelow = try pair("cp 52", "cp -57")
        let justAbove = try pair("cp 129", "cp 18")
        #expect(saved(justBelow).humanMistake == false)
        #expect(saved(justAbove).humanMistake == true)
        #expect(saved(justBelow, justAbove).humanMistake == nil)
        #expect(saved(justAbove, justBelow).humanMistake == nil)
    }

    @Test func clearWinNeedsBothUnroundedScoresAndStableSearches() throws {
        let above = try pair("cp 700", "cp 299")
        let below = try pair("cp 700", "cp 298")
        #expect(saved(above).trainingGrade == .sound)
        #expect(saved(above, below).trainingGrade == .miss)
        #expect(saved(below, above).trainingGrade == .miss)
        #expect(above.reviewAnswer(earlier: above, saved: nil).grade == .sound)
        #expect(above.reviewAnswer(earlier: below, saved: nil).grade == .miss)
        #expect(above.assessment(earlier: above, training: true).grade == .sound)
        #expect(Soundness.compare(above, above).grade == .sound)
        let unstable = try pair("cp 700", "cp 300", loss: 301)
        #expect(saved(above, unstable).trainingGrade == nil)
        #expect(unstable.reviewAnswer(earlier: above, saved: nil).grade == nil)
    }

    @Test func stockfishWinAloneCannotCancelAHumanMiss() throws {
        let top = try #require(SearchLine("info depth 18 score cp 680 wdl 1000 0 0 pv e2e4"))
        let actual = try #require(SearchLine("info depth 18 score cp 210 wdl 980 20 0 pv d2d4"))
        let check = Comparison(best: top, played: actual, practiceTolerance: true)
        #expect(saved(check).trainingGrade == .miss)
        let answer = check.reviewAnswer(earlier: check, saved: nil)
        #expect(answer.grade == .miss && answer.puzzleFeedback != .stillWinning)
        #expect(check.assessment(earlier: check, training: true).grade == .miss)
        #expect(Soundness.compare(check, check).grade == .miss)
    }

    @Test func agreementIsIndependentOfTheHistoricalVerdict() throws {
        let first = try pair("cp 0", "cp -150")
        let changed = saved(first, try pair("cp 0", "cp -160", loss: 210))
        #expect(changed.grade == nil && changed.humanMistake == true)
        #expect(saved(first, try pair("cp 0", "cp -160", loss: 301)).humanMistake == nil)
        var missing = saved(first)
        missing.reviewEvidence = nil
        #expect(missing.humanMistake == nil)
        var exact = saved(first)
        exact.exactReview = true
        #expect(exact.humanMistake == nil)
    }

    @Test func mateRulingsSurviveWithoutConvertingToCentipawns() throws {
        let allowed = try pair("cp -900", "mate -1", loss: 100)
        #expect(saved(allowed).humanMistake == true)
        #expect(try saved(pair("mate 2", "mate 5")).humanMistake == false)
        #expect(try saved(pair("mate -5", "mate -1")).humanMistake == nil)
        #expect(try saved(pair("mate 3", "cp 40", loss: 250)).humanMistake == true)
        #expect(try saved(pair("mate 3", "cp 900")).humanMistake == nil)
        #expect(try saved(allowed, pair("cp -900", "mate 2")).humanMistake == nil)
        #expect(try saved(allowed, pair("cp -900", "cp -905")).humanMistake == nil)
    }
}
