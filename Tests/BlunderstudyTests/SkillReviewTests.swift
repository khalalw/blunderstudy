import Foundation
import Testing
@testable import TrainerCore
@testable import Blunderstudy

struct SkillReviewTests {
    @Test func recommendationUsesItsOwnDenominatorAndKeepsFullGroupAccessible() throws {
        var games = [LibraryGame]()
        var jobs = [String: GameAnalysis]()
        for (index, move) in ["a5", "a6", "b6", "c6", "d6", "e6", "f6", "g6", "h6", "h5", "a5", "d5"].enumerated() {
            let text = """
            [Link "https://www.chess.com/game/live/\(index)"]
            [White "Student"]
            [Black "Opponent"]
            [TimeControl "600"]

            1.e4 \(move) 2.Nf3 1-0
            """
            let game = try #require(PGN.parse(Data(text.utf8)).games.first)
            let item = LibraryGame(game: game, side: .white, imported: .distantPast)
            let grade: Assessment.Grade? = index == 11 ? nil : (index < 3 || index == 10 ? .miss : .sound)
            let result = Assessment(best: "b1c3", bestLine: ["b1c3"], playedLine: ["g1f3"], verdict: "Fixture",
                                    detail: "", stable: grade != nil, grade: grade)
            var job = GameAnalysis(item)
            try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 2, in: item)
            jobs[item.id] = job
            games.append(item)
        }
        let data = SkillReport(items: games.reversed(), analyses: jobs)
        let priority = try #require(data.recommendation)
        let suggested = try #require(SkillReview().selection(in: data))
        #expect(suggested.suggested && suggested.summary.id == priority.id)
        #expect(suggested.rows.count == priority.resolved && suggested.rows.count == 10)
        #expect(Set(suggested.rows.map { $0.moment.position.practiceKey }).count == 10)
        let misses = try #require(SkillReview(missesOnly: true).selection(in: data))
        #expect(misses.rows.count == priority.misses && priority.misses == 3)
        let full = try #require(SkillReview(group: priority.id).selection(in: data))
        #expect(!full.suggested && full.rows.count == 12 && full.summary.misses == 4)
    }
}
