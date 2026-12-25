import Foundation
import Testing
@testable import TrainerCore

struct RevealedTacticTests {
    @Test func authoredForkNeedsARealMissAndMatchingLine() throws {
        let exercise = Exercise.sample("sample-03")
        let decision = try #require(Decision(exercise, library: [LibraryGame]()))
        let line = ["d5e7", "g8h8", "e7c8", "f8c8"]
        var answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: "d5b4", san: "Nb4")
        #expect(PracticeLesson.tactic(for: answer, decision: decision, analyses: [:]) == nil)
        answer.assessment = Assessment(best: line[0], bestLine: line, playedLine: ["d5b4"],
                                       verdict: "Miss", detail: "", stable: true, grade: .miss)
        let lesson = try #require(PracticeLesson.tactic(for: answer, decision: decision, analyses: [:]))
        #expect(lesson.title == "You missed a fork")
        #expect(lesson.explanation == decision.note)
        #expect(lesson.moves.map(\.uci) == ["d5e7", "e7c8"])
        answer.assessment?.grade = .sound
        #expect(PracticeLesson.tactic(for: answer, decision: decision, analyses: [:]) == nil)
        answer.assessment?.grade = nil
        #expect(PracticeLesson.tactic(for: answer, decision: decision, analyses: [:]) == nil)
        answer.assessment?.grade = .miss
        answer.assessment?.witness = SearchWitness(discovery: line[0], best: [line[0]], played: ["d5b4"])
        #expect(PracticeLesson.tactic(for: answer, decision: decision, analyses: [:]) == nil)
        answer.assessment?.witness = nil
        answer.hint = line[0]
        #expect(PracticeLesson.tactic(for: answer, decision: decision, analyses: [:]) == nil)
    }

    @Test func usesTheVerifiedSkewerAndActualReply() throws {
        let text = """
        [SetUp "1"]
        [FEN "rk6/5ppp/1p2p3/3q4/8/P3P1P1/4QP1P/5BK1 w - - 0 1"]

        1.Bg2 Qd6 2.Bxa8 Kxa8 1-0
        """
        let game = try #require(PGN.parse(Data(text.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 0)
        let decision = try #require(Decision(exercise, library: [item]))
        let line = ["f1g2", "d5c5", "g2a8", "b8a8"]
        let early = game.moves.map(\.uci)
        var answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: "h2h3", san: "h3")
        answer.assessment = Assessment(best: line[0], bestLine: line, playedLine: ["h2h3"],
                                       verdict: "Miss", detail: "", stable: true, grade: .miss,
                                       witness: SearchWitness(discovery: line[0], best: early, played: ["h2h3"]))
        let lesson = try #require(PracticeLesson.tactic(for: answer, decision: decision, analyses: [:]))
        #expect(lesson.title == "You missed a skewer")
        #expect(lesson.explanation == "Bg2 skewers the queen on d5 with the rook on a8 behind it. After Qc5, Bxa8 takes the rook.")
        #expect(lesson.moves.map(\.uci) == ["f1g2", "g2a8"])
        answer.assessment?.witness = nil
        #expect(PracticeLesson.tactic(for: answer, decision: decision, analyses: [:]) == nil)
        var job = GameAnalysis(item)
        let proof = Assessment(best: line[0], bestLine: line, playedLine: early,
                               verdict: "Best", detail: "", stable: true, grade: .sound,
                               witness: SearchWitness(discovery: line[0], best: early, played: early))
        try job.record(.init(assessment: proof, engine: "Fixture", checked: .now), at: 0, in: item)
        #expect(PracticeLesson.tactic(for: answer, decision: decision, analyses: [item.id: job])?.title == lesson.title)
        answer.assessment = Assessment(best: line[0], bestLine: early, playedLine: ["h2h3"],
                                       verdict: "Miss", detail: "", stable: true, grade: .miss)
        #expect(PracticeLesson.tactic(for: answer, decision: decision, analyses: [item.id: job]) == nil)
    }

    @Test func missingTheFollowUpIsNotMissingThePin() throws {
        let text = """
        [SetUp "1"]
        [FEN "4k3/7p/8/4n3/8/8/8/R6K w - - 0 1"]

        1.Rb1 h6 1-0
        """
        let game = try #require(PGN.parse(Data(text.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 0)
        let decision = try #require(Decision(exercise, library: [item]))
        let line = ["a1e1", "h7h6", "e1e5"]
        var answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: "a1b1", san: "Rb1")
        answer.assessment = Assessment(best: line[0], bestLine: line, playedLine: ["a1b1"],
                                       verdict: "Miss", detail: "", stable: true, grade: .miss,
                                       witness: SearchWitness(discovery: line[0], best: line, played: ["a1b1"]))
        let lesson = try #require(PracticeLesson.tactic(for: answer, decision: decision, analyses: [:]))
        #expect(lesson.title == "You missed a pin")
        #expect(lesson.moves.map(\.uci) == ["a1e1", "e1e5"])
        let plan = try #require(PuzzlePlan(root: decision.position, best: line, earlier: line))
        var run = PuzzleRun(line: line, ply: 2)
        run.pending = "e1e2"
        answer.puzzle = PuzzleResult(run: run, plan: plan, root: decision.position, retry: false)
        #expect(PracticeLesson.tactic(for: answer, decision: decision, analyses: [:]) == nil)
    }
}
