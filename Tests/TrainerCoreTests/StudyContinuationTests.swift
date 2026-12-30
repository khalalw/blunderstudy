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
}
