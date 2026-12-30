import Foundation
import Testing
@testable import TrainerCore

struct ExampleVisitTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1000)
    private let combination = PuzzleRow(id: "Queen", fen: "5r1k/6pp/4Q2N/8/q7/8/5PPP/6K1 b - - 0 1",
                                        moves: ["a4a3", "e6g8", "f8g8", "h6f7"], rating: 1100, themes: "mate",
                                        url: "", digest: String(repeating: "a", count: 64), row: 1)

    @Test func acceptsAnImmediateMateOutsideThePublishedLine() throws {
        let row = PuzzleRow(id: "Rook", fen: "6k1/8/5KQ1/8/8/8/1R4PP/8 b - - 0 1",
                            moves: ["g8h8", "g6g7"], rating: 1100, themes: "mate",
                            url: "", digest: combination.digest, row: 2)
        let example = try #require(try row.publishedExample())
        var visit = ExampleVisit(ExampleInvitation(id: UUID(), example: example, skill: .mate))
        let mate = try #require(example.puzzle.board.parse("b2b8"))
        let step = try visit.playPublished(example, at: 0, move: mate, now: now, context: nil)
        #expect(step.progress == .solved && step.exposed.isEmpty)
        #expect(visit.attempt?.grade == .sound && visit.attempt?.move == "b2b8")
        #expect(visit.recordFeedback(for: example, at: now)?.qualifies == false)
        #expect(throws: LabError.changed) {
            try visit.playPublished(example, at: 0, move: mate, now: now, context: nil)
        }
    }

    @Test(arguments: [true, false])
    func retryAdvancesTheLineWithoutReplacingTheBlindMiss(hint: Bool) throws {
        let example = try #require(try combination.publishedExample())
        var visit = ExampleVisit(ExampleInvitation(id: UUID(), example: example, skill: .mate))
        let frames = try #require(example.puzzle.board.replay(Array(combination.moves.dropFirst())))
        let screen = TrainingContext(presentation: .digital, input: .screen, checkAlerts: false)
        let physical = TrainingContext(presentation: .physical, input: .chessnut, checkAlerts: false)
        let wrong = try #require(example.puzzle.board.parse("h6f5"))
        let move = hint ? nil : wrong
        let miss = try visit.playPublished(example, at: 0, move: move, now: now, context: screen)
        #expect(miss.progress == .missed && miss.exposed.isEmpty && visit.ply == 0)
        let later = now.addingTimeInterval(5)
        let step = try visit.playPublished(example, at: 0, move: frames[0].move, now: later, context: physical)
        #expect(step.progress == .reply && step.exposed == [frames[0].position, frames[1].position])
        #expect(visit.ply == 2 && visit.latestRetry == physical)
        #expect(throws: LabError.changed) {
            try visit.playPublished(example, at: 0, move: frames[0].move, now: later, context: screen)
        }
        #expect(throws: LabError.invalid) {
            try visit.playPublished(example, at: 2, move: frames[0].move, now: later, context: screen)
        }
        #expect(visit.latestRetry == physical && visit.recordFeedback(for: example, at: later) == nil)
        let finish = try visit.playPublished(example, at: 2, move: frames[2].move, now: later, context: physical)
        #expect(finish.progress == .solved && finish.exposed.isEmpty)
        let first = try #require(visit.attempt)
        #expect(first.blind && first.hint == hint && first.grade == .miss && first.move == move?.uci)
        #expect(first.date == now && first.interactions == [0: screen] && visit.firstAttemptPly == 0)
    }

    @Test func failedVisitWriteRollsBackBothExposuresAndTheDailyCursor() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("examples.sqlite"))
        let example = try #require(try combination.publishedExample())
        try await store.cache(example)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let turn = try #require(try await store.invite(.mate, focus: nil, excluding: history, source: .lichess,
                                                        range: 1000...1600, turnID: UUID()))
        try await store.access { db in
            try db.run("""
                CREATE TRIGGER interrupt BEFORE UPDATE ON invitations
                BEGIN SELECT RAISE(ABORT,'interrupted'); END
                """)
        }
        let move = try #require(example.puzzle.solution)
        await #expect(throws: StorageError.self) { try await store.playExample(turn, at: 0, move: move) }
        #expect(try await store.dailyReference(turn.id)?.cursor.ply == 0)
        #expect(try await store.load().seen == [example.id])
        try await store.access { db in try db.run("DROP TRIGGER interrupt") }
        #expect(try await store.playExample(turn, at: 0, move: move) == .reply)
        #expect(try await store.dailyReference(turn.id)?.cursor.ply == 2)
        #expect(try await store.load().seen.count == 3)
    }
}
