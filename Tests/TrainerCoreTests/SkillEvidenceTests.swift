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

    @Test func candidateProbeKeepsAllMatesAndOnlyMatchingMotifs() throws {
        let positions = try [
            Position(),
            Position(fen: "4k3/8/8/3N4/8/8/8/4K2r w - - 0 1"),
            Position(fen: "2r4k/8/8/3N4/8/8/8/4K3 w - - 0 1"),
            Position(fen: "7k/5K2/6Q1/8/8/8/8/8 w - - 0 1"),
            Position(fen: "5k2/8/5n2/8/8/8/8/4K2R w K - 0 1"),
            Position(fen: "4k3/4q3/8/3pP3/8/8/8/4R1K1 w - d6 0 2"),
            Position(fen: "2r1k3/P7/8/8/8/8/8/4K3 w - - 0 1")
        ]
        let invalid = ["invalid", "e1h1", "e1g1 ", "e5d6+", "e5d9", "a7a8Q", "a7a8", "a7i7q"]
        for board in positions {
            let all = TacticalProbe(board, ply: 8).options
            for candidate in board.legalMoves.map(\.uci) + invalid {
                var expected = all
                for (skill, moves) in all where skill != .mate && !moves.isEmpty {
                    let matches = moves.filter { $0.uci == candidate }
                    expected[skill] = matches.isEmpty ? nil : matches
                }
                #expect(TacticalProbe(board, ply: 8, candidate: candidate).options == expected)
            }
        }
        #expect((TacticalProbe(positions[3], ply: 8).options[.mate]?.count ?? 0) > 1)
    }

    @Test func phaseCountsBothColorsAtMaterialAndPlyBoundaries() throws {
        let twenty = try Position(fen: "4k2r/8/8/8/8/8/8/QN2K1B1 w - - 0 1")
        let twentyOne = try Position(fen: "1n2k1b1/8/8/8/8/8/8/QN2K1B1 w - - 0 1")
        #expect(TacticalProbe.phase(twenty, ply: 19) == .end)
        #expect(TacticalProbe.phase(twenty, ply: 20) == .end)
        #expect(TacticalProbe.phase(twentyOne, ply: 19) == .opening)
        #expect(TacticalProbe.phase(twentyOne, ply: 20) == .middle)
    }
}
