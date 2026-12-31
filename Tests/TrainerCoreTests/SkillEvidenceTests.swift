import Foundation
import Testing
@testable import TrainerCore

// Old probe fixtures describe a single position without a game history.
extension TacticalProbe {
    init(_ board: Position, ply: Int, candidate: String? = nil) {
        self.init(board, phase: Self.legacyPhase(board, ply: ply), candidate: candidate)
    }
}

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

    @Test func legacyPuzzlePhaseCountsBothColorsAtMaterialAndPlyBoundaries() throws {
        let twenty = try Position(fen: "4k2r/8/8/8/8/8/8/QN2K1B1 w - - 0 1")
        let twentyOne = try Position(fen: "1n2k1b1/8/8/8/8/8/8/QN2K1B1 w - - 0 1")
        #expect(TacticalProbe.legacyPhase(twenty, ply: 19) == .end)
        #expect(TacticalProbe.legacyPhase(twenty, ply: 20) == .end)
        #expect(TacticalProbe.legacyPhase(twentyOne, ply: 19) == .opening)
        #expect(TacticalProbe.legacyPhase(twentyOne, ply: 20) == .middle)
    }

    @Test func phaseUsesThePositionBeforeTheMoveAndRetainsEarlierCorrections() throws {
        let line = "1.e4 a5 2.Nf3" + InsightsTests.intoMiddlegame
        for ply in [18, 19] {
            let side: BoardPerspective = ply == 18 ? .white : .black
            let item = try InsightsTests().game(line, id: ply, side: side)
            let move = item.game.moves[ply].uci
            var job = GameAnalysis(item)
            try job.record(GameReportTests().move(played: move, best: move, before: 1100, after: 1100), at: ply, in: item)
            let jobs = [item.id: job]
            let phase: Skill = ply == 18 ? .opening : .middle
            let rows = SkillReport.examples(item: item, ply: ply, analyses: jobs, includeMotifs: false)
            let exercise = Exercise.game(item.id, ply)
            #expect(rows.count == 1 && rows[phase]?.id == exercise)

            var practice = Practice()
            practice.toggleFinding(.skill(.opening), at: exercise)
            let report = SkillReport(items: [item], analyses: jobs, practice: practice)
            #expect(report.patterns.first { $0.id == .skill(phase) }?.disputed == 1)
            #expect(report.groups.first { $0.id == phase }?.resolved == 0)
            #expect(!practice.contested(.skill(.check), at: exercise))
            practice.toggleFinding(.skill(phase), at: exercise)
            #expect(!practice.contested(.skill(.opening), at: exercise))
            let restored = SkillReport(items: [item], analyses: jobs, practice: practice)
            #expect(restored.groups.first { $0.id == phase }?.resolved == 1)
        }
    }
}
