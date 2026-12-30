import Foundation

/// Shared by the live puzzle board and the answer shown after a turn.
/// The engine connection belongs to the task that requested the check.
@MainActor
package struct PracticeAnswerCheck {
    private let library: Library
    private let engine: LocalEngine
    private let decision: Decision
    private let connection: UUID?

    package init(library: Library, engine: LocalEngine, decision: Decision, connection: UUID?) {
        self.library = library
        self.engine = engine
        self.decision = decision
        self.connection = connection
    }

    package var isCurrent: Bool { !Task.isCancelled && connection == engine.interactiveSession }

    /// The caller applies this result to the outstanding request ID. A deferred
    /// check uses the saved attempt instead of the current board's mixed proof.
    package func puzzle(_ run: PuzzleRun, personal: Bool, mixed: MixedProof? = nil) async throws -> Assessment {
        guard isCurrent else { throw CancellationError() }
        if let saved = decision.originalAnswer(for: run, in: library.analyses) { return saved }
        let result: Assessment
        if let mixed, let pending = run.pending, let move = decision.position.parse(pending) {
            result = try await engine.checkMixed(mixed, decision: decision, move: move)
        } else {
            result = try await engine.checkPuzzle(run, decision: decision, personal: personal)
        }
        guard isCurrent else { throw CancellationError() }
        return result
    }

    package func record(_ answer: Attempt, retry: Bool, unscored: Bool) async throws {
        guard isCurrent, answer.assessment == nil, answer.exercise == decision.exercise,
              let uci = answer.uci, let move = decision.position.parse(uci) else { return }
        if let run = answer.puzzle?.run {
            guard retry, engine.url != nil || run.position(from: decision.position)?.smallEnding == true else { return }
            let personal = if case .game = answer.exercise { answer.pair == nil && answer.mixed == nil } else { false }
            let check = try await puzzle(run, personal: personal)
            guard isCurrent else { return }
            let saved = library.edit {
                $0.recordDeferredPuzzle(check, for: answer.id, library: library.gamesByID, analyses: library.analyses)
            }
            let updated = unscored ? library.practice.answer : library.practice.attempts.last(where: { $0.id == answer.id })
            if !saved || updated?.assessment == nil {
                throw StorageError("The saved puzzle has changed or is unavailable.")
            }
            return
        }

        let reviewing = answer.exercise.gameID != nil && answer.mixed == nil && answer.puzzleSet == nil
        let solution: Assessment?
        if reviewing {
            solution = decision.savedReview(in: library.analyses)
        } else if answer.puzzleSet != nil {
            solution = PersonalPuzzles.solution(for: answer.exercise, games: library.gamesByID, analyses: library.analyses,
                                                issuedIn: library.practice.active)
        } else {
            solution = nil
        }

        // A resumed answer from an earlier build may predate instant grading.
        let result: Assessment
        let disputed: Bool
        if let match = decision.originalAnswer(move, in: library.analyses) ?? solution?.matchingSolution(move) {
            result = match
            disputed = false
        } else {
            guard engine.url != nil || (reviewing && decision.position.smallEnding) else { return }
            if let proof = answer.mixed?.proof {
                result = try await engine.checkMixed(proof, decision: decision, move: move)
            } else if reviewing {
                result = try await engine.checkReview(solution, decision: decision, move: move)
            } else {
                result = try await engine.evaluate(position: decision.position, initial: decision.initialFEN,
                                                   prefix: decision.prefix, move: move, puzzleSolution: solution?.best)
            }
            guard isCurrent else { return }
            disputed = library.isDisputed(answer.exercise)
        }
        let saved = library.edit {
            $0.record(result, for: answer.id, library: library.gamesByID, analyses: library.analyses, disputed: disputed)
        }
        if !saved { throw StorageError("The result could not be saved.") }
    }
}
