#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct ExampleFeedbackTests {
    private let fixture = UnfamiliarTests()
    private let submitted = Date(timeIntervalSinceReferenceDate: 1000)
    private var file: URL { fixture.folder.appendingPathComponent("feedback.sqlite") }

    private func invite(_ store: ReferencePuzzleStore, collection: Bool = false, daily: UUID? = nil) async throws -> ExampleInvitation {
        let (candidate, puzzle) = try await fixture.prepareQueenSacrifice(store)
        if collection {
            try await store.finish(candidate, puzzle: puzzle)
            let example = UnfamiliarExample(puzzle: puzzle, skills: [.mate], attack: nil, rating: nil, game: nil)
            try await store.cache(example, collection: puzzle.id)
        }
        let history = try ReferenceExposure(games: [], practice: Practice())
        return try #require(try await store.invite(.mate, focus: nil, excluding: history, source: .all,
                                                   range: 1000...1600, turnID: daily))
    }

    @Test func publishedAnswerResumesAndCountsWithoutCreditingASkillDetector() async throws {
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = ReferencePuzzleStore(file: file)
        let row = PuzzleRow(id: "Queen", fen: "5r1k/6pp/4Q2N/8/q7/8/5PPP/6K1 b - - 0 1",
                            moves: ["a4a3", "e6g8", "f8g8", "h6f7"], rating: 1100, themes: "mate",
                            url: "", digest: fixture.digest, row: 1)
        let example = try #require(try row.publishedExample())
        try await store.cache(example)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let turn = try #require(try await store.invite(.mate, focus: nil, excluding: history, source: .lichess,
                                                        range: 1000...1600, turnID: UUID()))
        #expect(try await store.playExample(turn, at: 0, move: example.puzzle.solution) == .reply)
        let opened = ReferencePuzzleStore(file: file)
        let resumed = try #require(try await opened.dailyReference(turn.id))
        let saved = try #require(resumed.invitation)
        #expect(resumed.cursor.ply == 2 && saved.example.puzzle.proof == nil)
        let board = try #require(example.puzzle.board.replay(["e6g8", "f8g8"])?.last?.position)
        let wrong = try #require(board.parse("h6g4"))
        #expect(try await opened.playExample(saved, at: 2, move: wrong) == .missed)
        let feedback = try #require(try await opened.recordExampleFeedback(saved))
        #expect(!feedback.qualifies && feedback.grade == .miss && feedback.budgets == nil)
        #expect(try await opened.pendingExampleFeedback().isEmpty)
        #expect(try await opened.playExample(saved, at: 2, move: board.parse("h6f7")) == .solved)
        #expect(try await opened.exampleResults().results[.mate]?.solved == 0)
    }

    @Test func onlyDisplayedFeedbackCountsAcrossDailyResumeAndCSVRemoval() async throws {
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = ReferencePuzzleStore(file: file)
        let window = DateInterval(start: submitted, duration: 60)
        #expect(try store.exampleResults(in: window).results.isEmpty)
        #expect(try await store.pendingExampleFeedback().isEmpty)
        try await store.acknowledgeExampleFeedback(UUID())
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let turn = try await invite(store, daily: UUID())
        let puzzle = turn.example.puzzle
        #expect(try await store.recordExampleFeedback(turn) == nil)
        #expect(try await store.playExample(turn, at: 0, move: puzzle.solution, now: submitted) == .reply)
        #expect(try await store.recordExampleFeedback(turn) == nil)
        #expect(try store.exampleResults(in: window).results.isEmpty)
        let board = try #require(puzzle.board.replay(["e6g8", "f8g8"])?.last?.position)
        let mate = try #require(board.parse("h6f7"))
        #expect(try await store.playExample(turn, at: 2, move: mate, now: submitted) == .solved)
        #expect(try await store.pendingExampleFeedback().isEmpty)
        let opened = ReferencePuzzleStore(file: file)
        let restored = try #require(try await opened.dailyReference(turn.id)?.invitation)
        let stale = ExampleInvitation(id: UUID(), example: turn.example, skill: turn.skill)
        await #expect(throws: LabError.self) { try await opened.recordExampleFeedback(stale) }
        #expect(try await opened.recordExampleFeedback(restored, at: submitted.addingTimeInterval(-1)) == nil)
        let displayed = submitted.addingTimeInterval(3)
        let event = try #require(try await opened.recordExampleFeedback(restored, at: displayed))
        #expect(event.id == turn.id && event.exampleID == turn.example.id && event.skill == .mate)
        #expect(event.board == puzzle.board.practiceKey && event.fromCSV && event.grade == .sound)
        #expect(event.submitted == submitted && event.feedback == displayed && event.qualifies)
        #expect(event.method == SkillBaseline.method && event.rules == ReviewedMove.rulesVersion)
        #expect(event.detector == MaterialReview.version)
        #expect(event.engine == puzzle.engine && event.budgets == MixedSearch.budgets)
        #expect(try await store.recordExampleFeedback(turn) == nil)
        try await opened.removeImportedExamples()
        #expect(try await store.pendingExampleFeedback() == [event])
        #expect(try await store.exampleResults().results[.mate]?.solved == 1)
        #expect(try opened.exampleResults(in: window).results[.mate]?.solved == 1)
        #expect(try opened.exampleResults(in: window, now: submitted.addingTimeInterval(-1)).results.isEmpty)
        let earlier = DateInterval(start: submitted.addingTimeInterval(-60), end: submitted)
        #expect(try opened.exampleResults(in: earlier).results.isEmpty)
    }

    @Test(arguments: [true, false])
    func hintAndUngradedDisplaysAreRecordedWithoutStartingComparison(hint: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = ReferencePuzzleStore(file: file)
        let turn = try await invite(store, collection: true)
        let alternative = try #require(turn.example.puzzle.board.parse("h6g4"))
        _ = try await store.answerExample(turn, move: hint ? nil : alternative, result: nil, now: submitted)
        let event = try #require(try await store.recordExampleFeedback(turn))
        #expect(!event.fromCSV && !event.qualifies && event.hint == hint)
        #expect(event.grade == (hint ? .miss : nil))
        #expect(try store.exampleResults(in: DateInterval(start: submitted, duration: 60)).results.isEmpty)
        let opened = ReferencePuzzleStore(file: file)
        #expect(try await opened.recordExampleFeedback(turn) == nil)
        #expect(try await opened.pendingExampleFeedback().isEmpty)
    }

    @Test(arguments: [true, false])
    func retryNeverCreatesOrReplacesFirstFeedback(displayed: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = ReferencePuzzleStore(file: file)
        let turn = try await invite(store, collection: true)
        let puzzle = turn.example.puzzle
        let wrong = try #require(puzzle.board.parse("h6f5"))
        _ = try await store.answerExample(turn, move: wrong, result: nil, now: submitted)
        var expected = [ExampleFeedback]()
        if displayed {
            let event = try #require(try await store.recordExampleFeedback(turn))
            #expect(event.qualifies && event.grade == .miss)
            expected.append(event)
        }
        _ = try await store.answerExample(turn, move: puzzle.solution, result: nil, retry: true)
        #expect(try await store.recordExampleFeedback(turn) == nil)
        #expect(try await store.pendingExampleFeedback() == expected)
        #expect(try await store.exampleResults().results[.mate]?.solved == 0)
    }

    @Test func legacyFirstGradeDoesNotImplyFeedbackWasSeen() async throws {
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = ReferencePuzzleStore(file: file)
        let turn = try await invite(store)
        let wrong = try #require(turn.example.puzzle.board.parse("h6f5"))
        #expect(try await store.playExample(turn, at: 0, move: wrong) == .missed)
        try await store.access { db in
            try db.run("UPDATE invitations SET record=json_remove(CAST(record AS TEXT), '$.awaitingFeedback')")
        }
        #expect(try await store.recordExampleFeedback(turn) == nil)
        #expect(try await store.pendingExampleFeedback().isEmpty)
        #expect(try await store.exampleResults().results[.mate]?.attempted == 1)
    }

    @Test func interruptedEnqueueLeavesFirstFeedbackRetryable() async throws {
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = ReferencePuzzleStore(file: file)
        let turn = try await invite(store)
        let wrong = try #require(turn.example.puzzle.board.parse("h6f5"))
        #expect(try await store.playExample(turn, at: 0, move: wrong, now: submitted) == .missed)
        #expect(try await store.pendingExampleFeedback().isEmpty)
        try await store.access { db in
            try db.run("""
                CREATE TRIGGER interrupt BEFORE INSERT ON pendingExampleFeedback
                BEGIN SELECT RAISE(ABORT,'interrupted'); END
                """)
        }
        let shown = submitted.addingTimeInterval(5)
        await #expect(throws: StorageError.self) { try await store.recordExampleFeedback(turn, at: shown) }
        try await store.access { db in try db.run("DROP TRIGGER interrupt") }
        let reopened = ReferencePuzzleStore(file: file)
        let event = try #require(try await reopened.recordExampleFeedback(turn, at: shown))
        #expect(event.grade == .miss && event.feedback == shown)
        #expect(try await reopened.pendingExampleFeedback() == [event])
        #expect(try await reopened.exampleResults().results[.mate]?.attempted == 1)
    }

    @Test func recoveryKeepsEveryDisplayForASkillUntilIndividuallyAcknowledged() async throws {
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = ReferencePuzzleStore(file: file)
        let first = try await invite(store)
        // A different position with the same verified finish. Simulate two
        // windows delivering first-display callbacks out of order.
        let start = try Position(fen: "5r1k/6pp/4Q2N/8/q7/5P2/6PP/6K1 b - - 0 1")
        let line = try LabLine(start: start, moves: [try #require(start.parse("a4a3"))])
        let origin = ReferenceOrigin(digest: fixture.digest, row: 2, ply: 1, label: "Synthetic")
        let candidate = ReferenceCandidate(line: line, origin: origin, priority: 0)
        let originalProof = try #require(first.example.puzzle.proof)
        let puzzle = try #require(ReferencePuzzle(candidate: candidate, proof: originalProof, engine: "Fixture"))
        try await store.cache(UnfamiliarExample(puzzle: puzzle, skills: [.mate], attack: nil, rating: 1100,
                                                game: nil, solution: first.example.solution))
        let history = try ReferenceExposure(games: [], practice: Practice())
        let second = try #require(try await store.invite(.mate, focus: nil, excluding: history, source: .all, range: 1000...1600))
        for turn in [first, second] {
            let wrong = try #require(turn.example.puzzle.board.parse("h6f5"))
            #expect(try await store.playExample(turn, at: 0, move: wrong, now: submitted) == .missed)
        }
        let later = try #require(try await store.recordExampleFeedback(first, at: submitted.addingTimeInterval(3)))
        #expect(try await store.pendingExampleFeedback() == [later])
        let earlier = try #require(try await store.recordExampleFeedback(second, at: submitted.addingTimeInterval(2)))
        let reopened = ReferencePuzzleStore(file: file)
        try await reopened.acknowledgeExampleFeedback(UUID())
        #expect(try await reopened.pendingExampleFeedback() == [earlier, later])
        try await reopened.acknowledgeExampleFeedback(earlier.id)
        try await reopened.acknowledgeExampleFeedback(earlier.id)
        #expect(try await store.pendingExampleFeedback() == [later])
        try await store.acknowledgeExampleFeedback(later.id)
        #expect(try await store.recordExampleFeedback(first) == nil)
        #expect(try await reopened.pendingExampleFeedback().isEmpty)
        #expect(try await store.exampleResults().results[.mate]?.attempted == 2)
    }
}
#endif
