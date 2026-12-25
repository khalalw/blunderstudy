import Foundation
import Testing
@testable import TrainerCore

struct SkillEvidenceTests {
    @Test func visibleMateRequiresAStableWitnessToCountAsAnEngineChoice() throws {
        let item = try InsightsTests().game("1.f3 e5 2.g4 Qh4#", id: 1, side: .black, result: "0-1")
        let line = ["d8h4"]
        let witness = SearchWitness(discovery: "d8h4", best: line, played: line)
        for (graded, verified) in [(false, false), (true, false), (true, true)] {
            let assessment = Assessment(best: "d8h4", bestLine: line, playedLine: line, verdict: "", detail: "",
                                        stable: graded, grade: graded ? .sound : nil,
                                        mateOpportunity: line, witness: verified ? witness : nil)
            var job = GameAnalysis(item)
            try job.record(.init(assessment: assessment, engine: "Fixture", checked: .now), at: 3, in: item)
            let jobs = [item.id: job]
            let rows = SkillReport.examples(item: item, ply: 3, analyses: jobs)
            let mate = try #require(rows[.mate])
            #expect(mate.engineChoice == verified)
            #expect(mate.grade == assessment.grade && mate.matingLine == line)
            #expect(rows[.opening]?.id == mate.id)
            let phases = SkillReport.examples(item: item, ply: 3, analyses: jobs, includeMotifs: false)
            #expect(phases.count == 1 && phases[.opening]?.id == mate.id)
            let report = SkillReport(items: [item], analyses: jobs)
            #expect(report.groups.first { $0.id == .mate }?.examples.first?.engineChoice == verified)
            #expect(report.patterns.contains { $0.id == .skill(.mate) } == verified)
        }
    }
}
