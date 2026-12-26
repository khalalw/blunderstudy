import Foundation
import Testing
@testable import TrainerCore
@testable import Blunderstudy

struct SkillReviewTests {
    @Test(arguments: [false, true])
    func recommendationUsesItsOwnDenominatorAndKeepsFullGroupAccessible(aboveBaseline: Bool) throws {
        var games = [LibraryGame]()
        var jobs = [String: GameAnalysis]()
        for (index, move) in ["a4", "b3", "e4", "e3", "f4", "f3", "g4", "g3", "h3", "h4", "a4", "a3"].enumerated() {
            let text = """
            [Link "https://www.chess.com/game/live/\(index)"]
            [White "Student"]
            [Black "Opponent"]
            [TimeControl "600"]

            1.\(move) e6 2.d4 Bb4+ 3.c3 1-0
            """
            let game = try #require(PGN.parse(Data(text.utf8)).games.first)
            let item = LibraryGame(game: game, side: .white, imported: .distantPast)
            let grade: Assessment.Grade? = index == 11 ? nil : (index < 6 || index == 10 ? .miss : .sound)
            let result = Assessment(best: "b1c3", bestLine: ["b1c3"], playedLine: ["c2c3"], verdict: "Fixture",
                                    detail: "", stable: grade != nil, grade: grade)
            let other: Assessment.Grade? = aboveBaseline ? .sound : grade
            let baseline = Assessment(best: "b1c3", bestLine: ["b1c3"], playedLine: ["d2d4"], verdict: "Fixture",
                                      detail: "", stable: other != nil, grade: other)
            var job = GameAnalysis(item)
            try job.record(.init(assessment: baseline, engine: "Fixture", checked: .now), at: 2, in: item)
            try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 4, in: item)
            jobs[item.id] = job
            games.append(item)
        }
        let data = SkillReport(items: games.reversed(), analyses: jobs)
        let full = try #require(SkillReview(group: .check).selection(in: data))
        #expect(!full.suggested && full.rows.count == 12 && full.summary.misses == 7)
        if !aboveBaseline {
            #expect(data.recommendation == nil)
            #expect(SkillReview().selection(in: data)?.suggested == false)
            return
        }
        let priority = try #require(data.recommendation)
        #expect(priority.id == .check)
        let suggested = try #require(SkillReview().selection(in: data))
        #expect(suggested.suggested && suggested.summary.id == priority.id)
        #expect(suggested.rows.count == priority.resolved && suggested.rows.count == 10)
        #expect(Set(suggested.rows.map { $0.moment.position.practiceKey }).count == 10)
        let misses = try #require(SkillReview(missesOnly: true).selection(in: data))
        #expect(misses.rows.count == priority.misses && priority.misses == 6)
    }
}
