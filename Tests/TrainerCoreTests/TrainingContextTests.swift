import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct TrainingContextTests {
    let physical = TrainingContext(presentation: .physical, input: .chessnut, checkAlerts: false,
                                   setupSeconds: 24, decisionSeconds: 7, handlingSeconds: 1.5,
                                   copySeconds: 3, interruptionSeconds: 12)
    let switched = TrainingContext(presentation: .mixed, input: .screen, checkAlerts: false, decisionSeconds: 5)
    let now = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func commitmentSurvivesConfidenceReloadWithoutReclassifyingTheBoard() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("practice.sqlite")
        let key = Exercise.sample("sample-01")
        let move = try #require(Decision(key, library: [])?.example)
        let library = Library()
        await library.open(file: file)
        library.edit { $0.start(items: [key], minutes: 5) }
        library.displayExercise(key, rate: 100, draw: 0)
        library.edit(context: physical) { $0.submit(move, library: [], now: now, decisionSeconds: 7) }
        let prompt = try #require(library.practice.confidencePrompt)
        #expect(library.practice.attempts.isEmpty)
        library.edit(context: switched) { $0.submit(move, library: []) }
        let resumed = Library()
        await resumed.open(file: file)
        #expect(resumed.respondToConfidence(prompt.id, probability: 75))
        let first = try #require(resumed.practice.measurements?.records.first)
        #expect(first.interactions == [0: physical])
        #expect(first.activeSeconds == 7 && first.latestRetry == nil)
        #expect(resumed.practice.attempts.count == 1)
        resumed.edit { $0.finish() }
        resumed.edit { $0.start(items: [key], minutes: 5) }
        resumed.displayExercise(key, rate: 0)
        resumed.edit(context: switched) { $0.submit(move, library: []) }
        let second = try #require(resumed.practice.measurements?.records.last)
        #expect(second.priorBoard == true && second.board == first.board)
        #expect(second.interactions == [0: switched])
    }

    @Test func hintAndRetryKeepOneResultAndOneDueDate() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let key = Exercise.sample("sample-01")
        let move = try #require(Decision(key, library: [])?.example)
        library.edit { $0.start(items: [key], minutes: 5) }
        library.displayExercise(key, rate: 0)
        library.edit(context: switched) {
            $0.requestHint(for: key, expectedPly: 0, library: [], analyses: [:], now: now)
        }
        let attempt = try #require(library.practice.answer)
        let due = library.practice.dueDate(key)
        library.edit(context: physical) {
            $0.playRetry(move, attempt: attempt.id, expectedPly: 0, library: [])
        }
        let record = try #require(library.practice.measurements?.records.first)
        #expect(record.interactions == [0: switched])
        #expect(record.latestRetry == physical)
        #expect(library.practice.attempts.count == 1 && library.practice.answer?.score == .miss)
        #expect(library.practice.dueDate(key) == due)
    }

    @Test func labHintKeepsTheFirstInteraction() throws {
        let library = Library()
        library.useTemporaryLibrary()
        try #require(library.startLab(try LabTests().sample()))
        let run = try #require(library.lab.current)
        library.displayLab(run, rate: 0)
        let move = try #require(run.line.board.parse("c8=R"))
        try #require(library.revealLabHint(move, token: run.token, context: switched))
        let hinted = try #require(library.lab.current)
        try #require(library.playLab(move, token: hinted.token, context: physical))
        #expect(library.practice.measurements?.records.last?.interactions == [0: switched])
        #expect(library.lab.current?.assisted == true)
    }

    @Test func labKeepsOriginalMediumAcrossStaleSubmission() throws {
        let library = Library()
        library.useTemporaryLibrary()
        #expect(library.startLab(try LabTests().sample()))
        let run = try #require(library.lab.current)
        library.displayLab(run, rate: 0)
        let move = try #require(run.line.board.parse("c8=R"))
        #expect(library.playLab(move, token: run.token, now: now, context: physical))
        #expect(!library.playLab(move, token: run.token, context: switched))
        let record = try #require(library.practice.measurements?.records.last)
        #expect(record.interactions == [0: physical])
        #expect(record.move == move.uci && record.latestRetry == nil)
    }

    #if os(macOS)
    @Test func importedLineKeepsEachSolverPlyAndOnlyFirstOutcome() async throws {
        let fixture = UnfamiliarTests()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let file = fixture.folder.appendingPathComponent("example.sqlite")
        let store = ReferencePuzzleStore(file: file)
        let (_, puzzle) = try await fixture.prepareQueenSacrifice(store)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let turn = try #require(try await store.invite(.mate, focus: nil, excluding: history, source: .all,
                                                      range: 1000...1600, turnID: UUID()))
        #expect(try await store.playExample(turn, at: 0, move: puzzle.solution, context: physical) == .reply)
        let resumed = ReferencePuzzleStore(file: file)
        #expect(try await resumed.playExample(turn, at: 2, move: nil, context: switched) == .missed)
        let event = try #require(try await resumed.recordExampleFeedback(turn))
        #expect(event.hint && event.interactions == [0: physical, 2: switched])
        let board = try #require(puzzle.board.replay(["e6g8", "f8g8"])?.last?.position)
        let mate = try #require(board.parse("h6f7"))
        #expect(try await resumed.playExample(turn, at: 2, move: mate, context: physical) == .solved)
        #expect(try await resumed.recordExampleFeedback(turn) == nil)
    }

    @Test func pendingReferenceUsesCommittedInputAfterRestartAndPreservesLegacyUnknown() async throws {
        let fixture = UnfamiliarTests()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let file = fixture.folder.appendingPathComponent("due.sqlite")
        let store = ReferencePuzzleStore(file: file)
        let (candidate, puzzle) = try await fixture.prepareQueenSacrifice(store)
        try await store.finish(candidate, puzzle: puzzle)
        let fresh = try #require(try await store.load().puzzles.first)
        let scheduled = try await store.answer(fresh, move: nil, result: nil, blind: true, now: now)
        let date = try #require(scheduled.due)
        let id = UUID()
        _ = try await store.beginDue(scheduled, turnID: id, now: date)
        let move = try #require(puzzle.solution)
        try await store.submitDailyReference(id, move: move, context: physical)
        let resumed = ReferencePuzzleStore(file: file)
        try await resumed.submitDailyReference(id, move: move, context: switched)
        let done = try await resumed.answer(scheduled, move: move, result: nil, blind: false,
                                            now: date, turnID: id, context: switched)
        #expect(done.first?.interactions == nil && done.first?.grade == .miss)
        #expect(done.latest?.interactions == [0: physical] && done.latest?.grade == .sound)
        #expect(try await resumed.dailyReference(id)?.cursor.pendingContext == nil)
    }
    #endif
}
