import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct WorkerReviewTests {
    private let miss = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["f2f3"],
                                  verdict: "", detail: "", stable: true, grade: .miss)

    @Test func playerMoveWithoutMaterialEvidenceIsRejectedBeforeConfirmation() async throws {
        let game = try #require(PGN.parse(Data("1. f3 e5 2. g4 Qh4# 0-1".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let decision = try #require(Decision(.game(item.id, 0), library: [item]))
        try #require(decision.validate(miss, for: decision.example))
        let review = WorkerReview(assessment: miss, source: "Worker")
        await #expect(throws: EngineProbe.Failure.invalidResponse) {
            try await review.verifiedSource(for: decision, current: { true },
                                            onConfirmation: { Issue.record("Requested an invalid confirmation") }) {
                Issue.record("Searched without material evidence")
                return miss
            }
        }
    }

    @Test func releasedReservationPreventsLocalSearch() async throws {
        let review = WorkerReview(assessment: miss, source: "Worker")
        var reserved = true
        await #expect(throws: CancellationError.self) {
            try await review.verifiedSource(for: nil, current: { reserved }, onConfirmation: { reserved = false }) {
                Issue.record("Searched after losing the reservation")
                return miss
            }
        }
        #expect(!reserved)
    }

    @Test func matchingGradeAloneCannotConfirmTheWorkersLine() async throws {
        let review = WorkerReview(assessment: miss, source: "Worker")
        await #expect(throws: EngineProbe.Failure.invalidResponse) {
            try await review.verifiedSource(for: nil, current: { true }, onConfirmation: {}) {
                Assessment(best: "d2d4", bestLine: ["d2d4"], playedLine: ["f2f3"],
                           verdict: "", detail: "", stable: true, grade: .miss)
            }
        }
    }
}
