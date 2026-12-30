import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct PuzzleTurnTests {
    private func example() throws -> LibraryGame {
        let pgn = Data("1. e4 e5 2. Nf3 Nc6 3. Bb5 a6 1-0".utf8)
        return LibraryGame(game: try #require(PGN.parse(pgn).games.first), side: .white, imported: .distantPast)
    }

    private func pendingTurn() throws -> PuzzleTurn {
        let item = try example()
        let decision = try #require(Decision(.game(item.id, 2), library: [item]))
        var run = PuzzleRun(line: ["g1f3", "b8c6", "f1b5"], ply: 2)
        _ = run.accept(try #require(item.game.positions[4].parse("Bc4")))
        return try #require(PuzzleTurn(run, decision: decision))
    }

    @Test func fallbackChecksTheSameAlternativeAtTheLaterTurn() async throws {
        let turn = try pendingTurn()
        var discarded = false
        var attempts = [PuzzleTurn.Checker]()
        let result = try await turn.check(personal: true, primaryName: "Stockfish", hasSmallNet: true,
                                          discardSmallNet: { discarded = true }) { move, checker in
            attempts.append(checker)
            #expect(move.uci == "f1c4")
            #expect(turn.solution == "f1b5")
            #expect(turn.prefix == ["e2e4", "e7e5", "g1f3", "b8c6"])
            if checker == .smallNet { throw EngineProbe.Failure.invalidResponse }
            #expect(discarded)
            return Assessment(best: turn.solution, bestLine: [turn.solution], playedLine: [move.uci],
                              verdict: "", detail: "", stable: true, grade: .sound)
        }
        #expect(attempts == [.smallNet, .primary])
        #expect(result.puzzleEngine == "Stockfish")
    }

    @Test func invalidRequestDoesNotDisableSmallNetOrRetry() async throws {
        let turn = try pendingTurn()
        var attempts = [PuzzleTurn.Checker]()
        await #expect(throws: EngineProbe.Failure.invalidRequest) {
            try await turn.check(personal: true, primaryName: "Stockfish", hasSmallNet: true,
                                 discardSmallNet: { Issue.record("Discarded a healthy checker") }) { _, checker in
                attempts.append(checker)
                throw EngineProbe.Failure.invalidRequest
            }
        }
        #expect(attempts == [.smallNet])
    }

    @Test func expiredConnectionStopsFallbackBeforeAnotherSearch() async throws {
        let turn = try pendingTurn()
        var attempts = [PuzzleTurn.Checker]()
        await #expect(throws: CancellationError.self) {
            try await turn.check(personal: true, primaryName: "Stockfish", hasSmallNet: true,
                                 discardSmallNet: { throw CancellationError() }) { _, checker in
                attempts.append(checker)
                throw EngineProbe.Failure.invalidResponse
            }
        }
        #expect(attempts == [.smallNet])
    }

    @Test func opponentExerciseNeverUsesPersonalChecker() async throws {
        let item = try example()
        let decision = try #require(Decision(.punish(item.id, 2), library: [item]))
        var run = PuzzleRun(line: ["b8c6"])
        #expect(try PuzzleTurn.preparing(run, decision: decision) == nil)
        _ = run.accept(try #require(decision.position.parse("Nf6")))
        let turn = try #require(PuzzleTurn(run, decision: decision))
        let result = try await turn.check(personal: true, primaryName: "Stockfish", hasSmallNet: true,
                                          discardSmallNet: { Issue.record("Discarded an unused checker") }) { move, checker in
            #expect(checker == .primary)
            #expect(turn.prefix == ["e2e4", "e7e5", "g1f3"])
            return Assessment(best: turn.solution, bestLine: [turn.solution], playedLine: [move.uci],
                              verdict: "", detail: "", stable: true, grade: .sound)
        }
        #expect(result.puzzleEngine == nil)
    }
}
