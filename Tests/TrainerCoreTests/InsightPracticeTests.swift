import Foundation
import Testing
@testable import TrainerCore

struct InsightPracticeTests {
    @Test func mixedSetKeepsOneTurnPerGameAndOneCopyOfEachBoard() throws {
        let games = try ["e5", "e5", "c5", "b6", "d6", "e6", "a6", "h6"].enumerated().map {
            try InsightsTests().game("1.e4 \($0.element) 2.Nf3", id: $0.offset + 1)
        }
        var jobs = try confirmedPracticeAnalyses(games)
        for i in [1, 3, 5] {
            let miss = GameReportTests().move(played: "g1f3", best: "b1c3", before: 1100, after: 500)
            try jobs[games[i].id]?.record(miss, at: 2, in: games[i])
        }
        let first = games[1]
        let sound = GameReportTests().move(played: "e2e4", best: "e2e4", before: 1100, after: 1100)
        try jobs[first.id]?.record(sound, at: 0, in: first)
        let rows = [GameMoment(item: first, ply: 0)] + games.map { GameMoment(item: $0, ply: 2) }
        let queue = Practice().insightItems(rows, games: games, analyses: jobs)
        // The earlier sound choices in the same game and on the same board must both yield.
        let expected = [1, 2, 3, 4, 5].map { Exercise.game(games[$0].id, 2) }
        #expect(queue == expected)
        let other = try InsightsTests().game("1.d4 d5 2.c4", id: 20, clock: "180")
        jobs[other.id] = try confirmedPracticeAnalysis(other)
        let mixed = rows + [GameMoment(item: other, ply: 2)]
        #expect(Practice().insightItems(mixed, games: games + [other], analyses: jobs).isEmpty)
    }

    @Test func transpositionsRespectReservationsLabAndFutureReviewsOutsideTheFilter() throws {
        let a = try InsightsTests().game("1.d4 d5 2.Nf3 Nf6 3.c4", id: 1)
        let b = try InsightsTests().game("1.Nf3 Nf6 2.d4 d5 3.Bf4", id: 2)
        let games = [a, b]
        let jobs = [b.id: try confirmedPracticeAnalysis(b, at: 4)]
        let key = Exercise.game(a.id, 4)
        let row = GameMoment(item: b, ply: 4)
        let now = b.imported
        var practice = Practice()
        func queue(_ time: Date) -> [Exercise] {
            practice.insightItems([row], games: games, analyses: jobs, now: time)
        }
        #expect(queue(now) == [row.id])
        practice.reservations = [key: now.addingTimeInterval(1)]
        #expect(queue(now).isEmpty)
        practice.reservations = nil
        practice.scheduleReview(key, days: 1, now: now)
        let due = try #require(practice.dueDate(key))
        #expect(queue(now).isEmpty && queue(due) == [row.id])
        #expect(practice.dueDate(key) == due && practice.attempts.isEmpty)
        let line = try LabLine(start: a.game.positions[4])
        let seed = LabExercise(source: .study("Fixture"), line: line, goal: .draw, evidence: "Fixture")
        practice.editLab { $0.start(seed, selection: .chosen, relatedTo: nil, settings: .init(), now: due) }
        #expect(queue(due).isEmpty)
    }

    @Test func useOnlyVerifiedPlayerChoicesAndHonorLaterCorrections() throws {
        let item = try InsightsTests().game("1.e4 e5 2.Nf3", id: 1)
        var job = try confirmedPracticeAnalysis(item)
        let move = GameReportTests().move(played: "e7e5", best: "e7e5", before: 1100, after: 1100)
        try job.recordReply(move, at: 1, in: item)
        let unproved = Assessment(best: "d2d4", bestLine: ["d2d4"], playedLine: ["e2e4"], verdict: "",
                                  detail: "", stable: true, grade: .miss)
        try job.record(.init(assessment: unproved, engine: "Fixture", checked: .now), at: 0, in: item)
        let rows = item.game.moves.indices.map { GameMoment(item: item, ply: $0) }
        let key = rows[2].id
        var practice = Practice()
        func queue() -> [Exercise] {
            practice.insightItems(rows, games: [item], analyses: [item.id: job])
        }
        #expect(queue() == [key])
        practice.toggleFinding(.skill(.opening), at: key)
        #expect(queue().isEmpty)
        practice.toggleFinding(.skill(.opening), at: key)
        practice.pairDisputes = [key: .now]
        #expect(queue().isEmpty)
        practice.pairDisputes = nil
        practice.mixedDisputes = [key: .now]
        #expect(queue().isEmpty)
        practice.mixedDisputes = nil
        #expect(queue() == [key])
        let lost = GameReportTests().move(played: "g1f3", best: "g1f3", before: 50, after: 50)
        try job.record(lost, at: 2, in: item)
        #expect(queue().isEmpty)
    }

    @Test func staleLinkCannotTrainAReplacementGameUnderTheSameProviderID() throws {
        let original = try InsightsTests().game("1.e4 c5 2.Nf3", id: 1)
        let updated = try InsightsTests().game("1.d4 d5 2.c4", id: 1)
        try #require(original.id == updated.id)
        let jobs = [updated.id: try confirmedPracticeAnalysis(updated)]
        let old = GameMoment(item: original, ply: 2)
        #expect(Practice().insightItems([old], games: [updated], analyses: jobs).isEmpty)
    }

    @Test func forcedReplyStaysOutWithAVerifiedLine() throws {
        let data = Data("""
        [SetUp "1"]
        [FEN "5r1k/6pp/4Q2N/8/8/q7/5PPP/6K1 w - - 0 1"]

        1.Qg8+ Rxg8 2.Nf7# 1-0
        """.utf8)
        let game = try #require(PGN.parse(data).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        let row = GameMoment(item: item, ply: 1)
        let job = try confirmedPracticeAnalysis(item, at: 1)
        #expect(Practice().insightItems([row], games: [item], analyses: [item.id: job]).isEmpty)
    }

    @MainActor @Test func launchingKeepsTheOriginalExerciseAndDoesNotCountAnAttempt() throws {
        let item = try InsightsTests().game("1.e4 c5 2.Nf3 d6", id: 1, side: .black)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item], analyze: false)
        library.checkpoint([try confirmedPracticeAnalysis(item, at: 3)])
        let row = GameMoment(item: item, ply: 3)
        func queue() -> [Exercise] {
            library.practice.insightItems([row], games: library.games, analyses: library.analyses)
        }
        try #require(library.beginDecisions(queue(), minutes: 0, fromInsights: true))
        #expect(library.practice.active?.items == [row.id])
        #expect(library.practice.attempts.isEmpty && library.practice.dueDate(row.id) == nil)
        #expect(queue().isEmpty)
        let other = try InsightsTests().game("1.e4 d5 2.exd5 Qxd5", id: 2, side: .black)
        let saved = try JSONEncoder().encode(library.practice)
        var restored = try JSONDecoder().decode(Practice.self, from: saved)
        #expect(restored.active?.skipOnly == true)
        var jobs = library.analyses
        jobs[other.id] = try confirmedPracticeAnalysis(other, at: 3)
        let skipped = restored.replaceRemembered(library: [item, other], analyses: jobs)
        #expect(skipped)
        #expect(restored.active?.current == nil && restored.attempts.isEmpty)
    }
}
