import Testing
@testable import TrainerCore

struct PuzzleFeedbackTests {
    private func compare(_ best: String, _ played: String, line: String = "d2d4 d7d5") throws -> Comparison {
        let solution = try #require(SearchLine("info depth 18 score \(best) pv e2e4"))
        let answer = try #require(SearchLine("info depth 18 score \(played) pv \(line)"))
        return Comparison(best: solution, played: answer, practiceTolerance: true)
    }

    @Test func retainedWinDoesNotOverrideTheExerciseGrade() throws {
        let mate = "mate 3 wdl 1000 0 0"
        let first = try compare(mate, "cp 200 wdl 950 50 0")
        let last = try compare(mate, "cp 240 wdl 990 10 0")
        let puzzle = last.assessment(earlier: first)
        let review = last.reviewAnswer(earlier: first, saved: first.best.root)
        #expect(puzzle.puzzleFeedback == .stillWinning && puzzle.grade == nil)
        // A winning WDL estimate cannot override an inconclusive missed mate.
        #expect(review.puzzleFeedback == .stillWinning && review.grade == nil)

        let above = try compare(mate, "cp 299 wdl 1000 0 0")
        #expect(above.reviewAnswer(earlier: above, saved: first.best.root).grade == .sound)
        #expect(above.reviewAnswer(earlier: first, saved: first.best.root).grade == nil)
        let changed = try compare("cp 750 wdl 1000 0 0", "cp 420 wdl 1000 0 0")
        #expect(above.reviewAnswer(earlier: changed, saved: first.best.root).grade == nil)

        let uncertain = try compare(mate, "cp 200 wdl 949 51 0")
        #expect(last.assessment(earlier: uncertain).puzzleFeedback == nil)
    }

    @Test(arguments: ["cp 260 wdl 980 20 0", "mate 4 wdl 1000 0 0"])
    func equallyGoodAnswersNeedNoWarning(_ score: String) throws {
        let pair = try compare(score, score)
        let answer = pair.assessment(earlier: pair)
        #expect(answer.grade == .sound && answer.puzzleFeedback == nil)
    }

    @Test func scoreLossAloneDoesNotEstablishARefutation() throws {
        let pair = try compare("cp 110 wdl 600 400 0", "cp 30 wdl 200 800 0")
        let answer = pair.assessment(earlier: pair)
        #expect(answer.grade == .miss && answer.puzzleFeedback == nil)
    }

    @Test func mateMustBeAvoidableAndAgreed() throws {
        let losing = "mate -3 wdl 0 0 1000"
        let draw = "cp 0 wdl 0 1000 0"
        let pair = try compare(draw, losing)
        let answer = pair.assessment(earlier: pair)
        #expect(answer.grade == .miss && answer.puzzleFeedback == .allowsMate)
        let unclear = pair.assessment(earlier: try compare(draw, draw))
        #expect(unclear.grade == nil && unclear.puzzleFeedback == nil)
        let lost = try compare("mate -5 wdl 0 0 1000", losing)
        #expect(lost.assessment(earlier: lost).puzzleFeedback == nil)
    }

    @Test func multipleWinningRepliesAreStillARefutation() throws {
        let win = "cp 365 wdl 1000 0 0"
        let first = try compare(win, "cp -530 wdl 0 0 1000", line: "d2d4 g8f6")
        let last = try compare(win, "cp -580 wdl 0 0 1000")
        let answer = last.assessment(earlier: first)
        #expect(answer.stable && answer.grade == .miss && answer.puzzleFeedback == .losingReply)
    }

    @Test func losingReplyRequiresTwoContinuationsAndTwoLossEstimates() throws {
        let draw = "cp 0 wdl 0 1000 0"
        let loss = "cp -200 wdl 0 50 950"
        let last = try compare(draw, loss)
        let first = try compare(draw, loss, line: "d2d4 d7d5 c2c4")
        #expect(last.assessment(earlier: first).puzzleFeedback == .losingReply)
        for early in [try compare(draw, loss, line: "d2d4"),
                      try compare(draw, "cp -199 wdl 0 50 950")] {
            let answer = last.assessment(earlier: early)
            #expect(answer.grade == .miss && answer.puzzleFeedback == nil)
        }
    }
}
