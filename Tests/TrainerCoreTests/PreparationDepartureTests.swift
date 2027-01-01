import Foundation
import Testing
@testable import TrainerCore

struct PreparationDepartureTests {
    private func first(_ item: LibraryGame, practice: Practice, job: GameAnalysis? = nil,
                       hidden: Set<String> = []) throws -> PreparationDeparture? {
        try PreparationDeparture.first(in: item, sources: [item.id: item], practice: practice,
                                       analyses: job.map { [item.id: $0] } ?? [:], hidden: hidden)
    }

    @Test func savedReplyIsComparedSeparatelyFromChessQuality() throws {
        let item = try InsightsTests().game("1.e4 e5 2.Nf3 Nc6 3.Bb5", id: 7)
        var practice = Practice()
        let entries = OpeningCoverage(games: [item], analyses: [:], practice: practice, pool: MaterialPool(item),
                                      side: .white, days: nil, now: item.imported).entries
        let entry = try #require(entries.first)
        #expect(try first(item, practice: practice) == nil)
        practice.prepare(try #require(entry.position.parse("Bc4")), for: entry)
        let difference = try #require(try first(item, practice: practice))
        #expect(difference.moment.ply == 2 && !difference.outsideReply && difference.grade == nil)
        var job = GameAnalysis(item)
        try job.record(GameReportTests().move(played: "g1f3", best: "g1f3", before: 1100, after: 1100), at: 2, in: item)
        #expect(try first(item, practice: practice, job: job)?.grade == .sound)
        practice.prepare(item.game.moves[2], for: entry)
        let gap = try #require(try first(item, practice: practice, job: job))
        #expect(gap.moment.ply == 4 && gap.outsideReply)
        #expect(try first(item, practice: practice, hidden: [entry.position.practiceKey]) == nil)
        practice.mixedDisputes = [.game(item.id, 2): .now]
        #expect(try first(item, practice: practice, job: job) == nil)
        let otherPool = try InsightsTests().game("1.e4 e5 2.Nf3 Nc6 3.Bb5", id: 8, clock: "180")
        #expect(try first(otherPool, practice: practice) == nil)
    }

    @Test func problemsAfterTheOpeningAreLinkedToActualDecisions() throws {
        let games = try [1, 2].map { try InsightsTests().game("1.e4 e5 2.Nf3" + InsightsTests.intoMiddlegame, id: $0) }
        var analyses = [String: GameAnalysis]()
        for item in games {
            var job = GameAnalysis(item)
            try job.record(InsightsTests.middlegameMove(missed: true), at: 20, in: item)
            analyses[item.id] = job
        }
        let coverage = OpeningCoverage(games: games, analyses: analyses, practice: Practice(),
                                       pool: MaterialPool(games[0]), side: .white, days: nil, now: games[0].imported)
        let entry = try #require(coverage.entries.first)
        #expect(entry.afterOpening.map(\.ply) == [20, 20])
        #expect(entry.misses == 0)
        #expect(entry.visibleProblems(hidden: []).count == 2)
        #expect(entry.visibleProblems(hidden: [games[0].game.positions[20].practiceKey]).isEmpty)
    }

    @Test func chapterBranchesAndBlackPerspective() throws {
        let item = try InsightsTests().game("1.e4 c5 2.Nf3 Nc6 3.d4 cxd4", id: 8, side: .black)
        var study = try Study.importing("1.e4 e5 (1...c5 2.Nf3 d6) *", metadata: LabMetadata(title: "Replies"))
        study.repertoireSide = .black
        var practice = Practice()
        practice.notebook = [study]
        let difference = try #require(try first(item, practice: practice))
        #expect(difference.moment.ply == 3 && difference.expected.map(\.uci) == ["d7d6"])
        #expect(difference.moment.position.turn == .black)
    }

    @Test func gapOrderCountsIndependentGamesAndVerifiedMisses() throws {
        let fixture = InsightsTests()
        let a = try fixture.game("1.e4 e5 2.Nf3 Nc6 3.Bb5", id: 1)
        let b = try fixture.game("1.e4 e5 2.Nf3 d6 3.d4", id: 2)
        var job = GameAnalysis(a)
        try job.record(GameReportTests().move(played: "f1b5", best: "f1c4", before: 1100, after: 500), at: 4, in: a)
        var practice = Practice()
        func gaps() -> [OpeningEntry] {
            OpeningCoverage(games: [a, b, a], analyses: [a.id: job], practice: practice, pool: MaterialPool(a),
                            side: .white, days: nil, now: a.imported).rankedGaps(hidden: [])
        }
        #expect(gaps().first?.misses == 1 && gaps().first?.games.count == 1)
        practice.mixedDisputes = [.game(a.id, 4): .now]
        #expect(gaps().first?.games.count == 2 && gaps().first?.misses == 0)
    }
}
