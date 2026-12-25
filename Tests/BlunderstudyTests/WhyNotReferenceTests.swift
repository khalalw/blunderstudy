import Foundation
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct WhyNotReferenceTests {
    @Test func lichessCombinationUsesRevealedSolverStepAndPreservesTheFirstMiss() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Re-import a published combination with a decision at the second solver move.
        let bundled = ReferencePuzzleStore(file: folder.appendingPathComponent("bundle.sqlite"), includeStarters: true)
        let examples = try await bundled.starterPuzzles()
        let row = try #require(examples.keys.sorted().lazy.compactMap { examples[$0] }.first { example in
            guard !example.puzzle.board.needsTables, let line = example.solution, line.count >= 3,
                  let frames = example.puzzle.board.replay(line) else { return false }
            return example.puzzle.board.legalMoves.count > 1 && frames[1].position.legalMoves.count > 1
        })
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("reference.sqlite"))
        try await store.cache(row)
        let id = UUID()
        let history = try ReferenceExposure(games: [], practice: Practice())
        let invitation = try #require(try await store.invite(nil, focus: nil, excluding: history,
            source: .lichess, range: 1...5000, turnID: id))
        try await store.displayDailyReference(id)
        let first = try #require(row.puzzle.solution)
        try #require(try await store.playExample(invitation, at: 0, move: first) == .reply)
        try #require(try await store.playExample(invitation, at: 2, move: nil) == .missed)
        let turn = try #require(try await store.dailyReference(id))
        let solution = try #require(turn.invitation?.example.solution)
        let frames = try #require(turn.puzzle.board.replay(solution))
        let ply = turn.cursor.ply
        #expect(ReferenceTurn.question(turn.puzzle, published: solution, ply: ply, revealed: false) == nil)
        let question = try #require(ReferenceTurn.question(turn.puzzle, published: solution, ply: ply, revealed: true))
        #expect(question.line.board == frames[1].position)
        #expect(question.best == frames[2].move)
        #expect(question.side == row.puzzle.board.turn)
        let start = question.choosing(question.turns[0].id)
        #expect(start.line.board == row.puzzle.board && start.best == first)
        let completed = try #require(ReferenceTurn.question(turn.puzzle, published: solution, ply: solution.count - 1,
            revealed: true, replayStep: solution.count, solved: true))
        #expect(completed.selected.ply == 0 && completed.turns[1].ply == 2)
        let proof = try #require(ReferenceTurn.question(row.puzzle, published: nil, ply: 0, revealed: true))
        #expect(proof.best == first && proof.line.board == row.puzzle.board)
        let restored = try #require(try await store.dailyReference(id))
        #expect(restored.cursor.ply == 2 && restored.cursor.retry && !restored.cursor.solved)
        #expect(try await store.difficulty().graded == 1)
    }
}
