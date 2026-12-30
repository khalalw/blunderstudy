import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct StudyContinuationTests {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)

    private func enroll(_ pgn: String, in library: Library, side: BoardPerspective = .white,
                        start: [String] = [], at date: Date? = nil) throws {
        let study = try Study.importing(pgn, metadata: .init(title: "Replies"))
        let leaves = try StudyLineGraph(study: study, item: nil).layout().filter { $0.node.children.isEmpty }.map(\.id)
        let drill = try StudyDrill(study: study, item: nil, side: side, start: start, lines: leaves)
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill, now: date ?? now))
    }

    private func begin(_ library: Library, minutes: Int = 10) throws {
        // Exercise the desired starting board without relying on random UUID ordering.
        try #require(library.edit { $0.studyCards?[0].due = now.addingTimeInterval(-60) })
        try #require(library.beginStudyReviews(minutes: minutes, now: now))
    }

    private func answer(_ san: String?, in library: Library, seconds: Double = 6) throws {
        let prompt = try #require(library.studyPrompt)
        let session = try #require(library.practice.daily)
        let move = try san.map { text in try #require(prompt.position.parse(text)) }
        try #require(library.answerStudy(prompt, move: move, session: session, seconds: seconds, now: now))
    }

    @Test func savedBranchesRequireTheCorrespondingReply() throws {
        let library = Library()
        library.useTemporaryLibrary()
        try enroll("1.d4 d5 (1...Nf6 2.Nf3 g6 3.g3) 2.c4 e6 3.Nc3 *", in: library)
        try begin(library)
        let first = try #require(library.studyPrompt)
        let session = try #require(library.practice.daily)
        try answer("d4", in: library)
        let second = try #require(library.studyPrompt)
        #expect(!library.answerStudy(first, move: first.answers[0], session: session, now: now))
        #expect(library.practice.daily?.nextID != session.nextID)
        #expect(library.practice.daily?.currentSeconds == 0)
        #expect(library.practice.daily?.studyAnswered == false)
        #expect(second.previous == first.position.playing(first.answers[0]))
        let reply = try #require(second.lastMove)
        #expect(second.previous?.playing(reply) == second.position)
        let d5 = reply.uci == "d7d5"
        #expect(second.history.map(\.replySAN) == [d5 ? "d5" : "Nf6"])
        #expect(second.answers.map(\.uci) == [d5 ? "c2c4" : "g1f3"])
        try answer(d5 ? "c4" : "Nf3", in: library)
        let third = try #require(library.studyPrompt)
        #expect(third.history.map(\.san) == ["d4", d5 ? "c4" : "Nf3"])
        #expect(third.answers.map(\.uci) == [d5 ? "b1c3" : "g2g3"])
        try answer(d5 ? "Nc3" : "g3", in: library)
        let end = try #require(library.practice.daily)
        #expect(end.studyAnswered && end.completed == 2 && end.elapsed == 18)
        try #require(library.advanceToday(end, seconds: 1, finish: true, now: now))
        #expect(library.practice.daily?.results.map(\.seconds) == [6, 6, 7])
        #expect(library.practice.studyCards?.compactMap { $0.card?.reps } == [1, 1, 1])
        #expect(library.practice.studyDue(games: [:], at: now).count == 2)
        #expect(library.practice.attempts.isEmpty && library.practice.schedule.isEmpty)
    }

    @Test(arguments: [true, false])
    func relaunchKeepsTheReplyAndOnlyTheMissReturnsTomorrow(reveal: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Practice.sqlite")
        var library = Library()
        await library.open(file: file)
        try enroll("1.e4 c5 {Challenge the center.} 2.Nf3 (2.Nc3 Nc6 3.f4 d6) d6 3.d4 cxd4 *",
                   in: library, side: .black, start: ["e2e4"])
        try begin(library)
        try answer("c5", in: library)
        let pending = try #require(library.practice.daily)
        let next = try #require(library.studyPrompt)
        let before = try #require(library.practice.studyCards)
        library = Library()
        await library.open(file: file)
        #expect(library.practice.daily == pending)
        #expect(library.studyPrompt?.path == next.path)
        #expect(library.studyPrompt?.position.turn == .black)
        #expect(library.studyPrompt?.history.first?.note == "Challenge the center.")
        #expect(library.hiddenLabBoards.contains(next.position.practiceKey))
        #expect(!library.stopStudyReviews(next.studyID))
        #expect(!library.edit { $0.removeStudy(next.studyID) })
        try answer(reveal ? nil : "a6", in: library)
        let graded = try #require(library.practice.studyCards)
        #expect(graded.filter { $0.id != next.id } == before.filter { $0.id != next.id })
        let miss = try #require(graded.first { $0.id == next.id })
        #expect(miss.due == now.addingTimeInterval(86400) && miss.lastMiss == true)
        #expect(!library.answerStudy(next, move: next.answers.first, session: pending, now: now))
        try #require(library.advanceToday(pending, seconds: 0, finish: true, now: now))
        let recap = await library.practice.dailySummary(games: [:], analyses: [:])
        #expect(recap.studies == 2 && recap.graded == 0)
        #expect(recap.highlights.map(\.outcome) == [.recalled, reveal ? .revealed : .different])
    }

    @Test func transpositionKeepsActualOrderAndStopsAtAnOffPathAnswer() throws {
        let library = Library()
        library.useTemporaryLibrary()
        try enroll("1.Nf3 (1.g3 d5 2.Nf3 Nf6 3.Bg2 e6 4.O-O) d5 2.g3 Nf6 3.d4 e6 4.Bg2 *", in: library)
        try begin(library)
        try answer("g3", in: library)
        try answer("Nf3", in: library)
        let prompt = try #require(library.studyPrompt)
        #expect(prompt.path == ["g2g3", "d7d5", "g1f3", "g8f6"])
        #expect(Set(prompt.answers.map(\.uci)) == ["f1g2", "d2d4"])
        #expect(!library.edit {
            $0.daily?.slot?.study?.continuation = StudyContinuation(path: prompt.path, count: 1)
        })
        // The other move order authorizes d4 for recall but has a different continuation.
        try answer("d4", in: library)
        #expect(library.practice.daily?.studyAnswer == "d2d4")
        #expect(library.practice.studyCards?.compactMap(\.lastMiss) == [false, false, false])
    }

    @Test func linkedAnswersUseTheChosenChapterAndLeaveFutureCardsAlone() throws {
        let library = Library()
        library.useTemporaryLibrary()
        try enroll("1.e4 e5 2.Nf3 *", in: library)
        try enroll("1.c4 e5 2.Nc3 *", in: library)
        try enroll("1.c4 e5 2.g3 *", in: library, at: now.addingTimeInterval(3600))
        let future = Array(try #require(library.practice.studyCards).suffix(2))
        try begin(library)
        try answer("c4", in: library)
        let prompt = try #require(library.studyPrompt)
        #expect(prompt.studyID == library.practice.studies.first { $0.mainLine.last == "b1c3" }?.id)
        #expect(Set(prompt.answers.map(\.uci)) == ["b1c3", "g2g3"])
        try answer("g3", in: library)
        let cards = try #require(library.practice.studyCards)
        #expect(Array(cards.suffix(2)) == future)
        #expect(cards.compactMap(\.lastMiss) == [false, false, false])
        #expect(library.practice.daily?.studyAnswer == "g2g3")
    }

    @Test func capAndTimeBudgetNeverPullAnotherDecisionForward() throws {
        for timed in [false, true] {
            let library = Library()
            library.useTemporaryLibrary()
            try enroll("1.d4 Nf6 2.c4 e6 3.Nc3 Bb4 4.e3 O-O 5.Bd3 d5 6.Nf3 *", in: library)
            try begin(library, minutes: timed ? 1 : 0)
            let moves = ["d4", "c4", "Nc3", "e3", "Bd3"].prefix(timed ? 1 : 5)
            for move in moves { try answer(move, in: library, seconds: timed ? 55 : 5) }
            #expect(library.practice.daily?.studyAnswered == true)
            #expect(library.studyPrompt?.history.count == moves.count - 1)
            #expect(library.practice.studyDue(games: [:], at: now).count == 6 - moves.count)
        }
    }

    @Test func missedBranchWinsAndSkipDoesNotGradeIt() throws {
        let library = Library()
        library.useTemporaryLibrary()
        try enroll("1.c4 e5 (1...c5 2.g3) 2.Nc3 *", in: library)
        try #require(library.edit { state in
            guard let i = state.studyCards?.firstIndex(where: { $0.decision.prefix.last == "c7c5" }) else { return }
            state.studyCards?[i].lastMiss = true
        })
        try begin(library)
        try answer("c4", in: library)
        let next = try #require(library.studyPrompt)
        #expect(next.lastMove?.uci == "c7c5")
        let session = try #require(library.practice.daily)
        try #require(library.advanceToday(session, seconds: 2, completed: false, now: now))
        #expect(library.practice.studyDue(games: [:], at: now).contains { $0.id == next.id })
        #expect(library.practice.daily?.results.map(\.completed) == [true, false])
        #expect(library.practice.studyCards?.compactMap { $0.card?.reps } == [1])
    }

    @Test func cancelledAnswerAndUnavailableFollowUpLeaveNoPartialResult() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        try enroll("1.d4 d5 2.c4 *", in: library)
        try begin(library)
        let initial = library.practice
        let session = try #require(initial.daily)
        let first = try #require(library.studyPrompt)
        let task = Task { @MainActor in
            library.answerStudy(first, move: first.answers[0], session: session, now: now)
        }
        task.cancel()
        #expect(await task.value == false)
        #expect(library.practice == initial)
        try #require(library.edit { $0.studyCards?[1].due = now.addingTimeInterval(60) })
        try answer("d4", in: library)
        #expect(library.practice.daily?.studyAnswered == true)
        #expect(library.practice.studyCards?[1].card == nil)
    }
}
