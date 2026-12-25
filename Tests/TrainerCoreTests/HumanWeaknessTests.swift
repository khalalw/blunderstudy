import Foundation
import Testing
@testable import TrainerCore

struct HumanWeaknessTests {
    private func saved(best: String, played: String, cp: Int, original: Assessment.Grade?) throws -> Assessment {
        let top = try #require(SearchLine("info depth 15 score cp 0 wdl 0 1000 0 pv \(best)"))
        let loss = original == .miss ? 300 : 0
        let actual = try #require(SearchLine("info depth 15 score cp \(cp) wdl 0 \(1000 - loss) \(loss) pv \(played)"))
        let pair = ReviewStanding(Comparison(best: top, played: actual, practiceTolerance: false))
        return Assessment(best: best, bestLine: [best], playedLine: [played], verdict: "", detail: "",
                          stable: original != nil, grade: original,
                          scores: .init(earlyBest: 1000, earlyPlayed: actual.expected,
                                        best: 1000, played: actual.expected, agreed: true),
                          reviewEvidence: .init(early: pair, late: pair, playedWasBest: false))
    }

    @Test func endgameCountsAFormerlyUngradedMissWithoutInventingATactic() throws {
        let text = """
        [Date "2026.01.02"]
        [SetUp "1"]
        [FEN "6k1/5ppp/8/8/3r4/8/5PPP/3R2K1 w - - 0 1"]

        1.Kf1 1-0
        """
        let game = try #require(PGN.parse(Data(text.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        var job = GameAnalysis(item)
        let result = try saved(best: "d1d4", played: "g1f1", cp: -180, original: nil)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 0, in: item)
        let focus = ExampleFocus(games: [item], analyses: [item.id: job], practice: Practice())
        #expect(focus.chances == [.endgame: 1] && focus.misses == [.endgame: 1])
        #expect(job.results[0]?.assessment.grade == nil)
    }

    @Test func aMaterialObservationCanSurviveWithoutAWeaknessMiss() throws {
        let fixture = MaterialTests()
        let item = try fixture.item("Nc3")
        var result = try saved(best: "h5e5", played: "b1c3", cp: -50, original: .miss)
        result.material = MaterialReview([39], .exposed, "Fixture",
            example: MaterialExample(neglect: fixture.neglected, defense: fixture.defended))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 4, in: item)
        let analyses = [item.id: job]
        let moment = GameMoment(item: item, ply: 4)
        let themes = ExampleFocus.opportunities(at: moment, analyses: analyses, practice: Practice())
        #expect(themes[.defense] == false)
        let report = SkillReport(items: [item], analyses: analyses)
        #expect(report.patterns.first { $0.id == .material }?.misses == 0)
        #expect(job.results[4]?.assessment.material?.outcome == .exposed)
        #expect(job.results[4]?.assessment.grade == .miss)
    }

    @Test func sampledPatternsUseTheSameDecisionAsThePhase() throws {
        let fixture = MixedDecisionTests()
        let item = try fixture.fixture(fixture.spanish)
        let initial = try fixture.prepared(item, original: .miss)
        let sample = try #require(initial.mixed?[4])
        let proof = try #require(sample.qualified)
        var job = GameAnalysis(item)
        let result = try saved(best: proof.best, played: item.game.moves[4].uci, cp: -50, original: .miss)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 4, in: item)
        try job.recordMixed(sample, at: 4, in: item)
        let report = SkillReport(items: [item], analyses: [item.id: job])
        for context in [DecisionContext.sampled(proof.kind), .skill(.opening)] {
            let pattern = try #require(report.patterns.first { $0.id == context })
            #expect(pattern.resolved == 1 && pattern.misses == 0)
        }
        #expect(job.mixed?[4]?.original == .miss)
    }
}
