#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct MaiaRankingTests {
    @Test func firstMeansHighestLegalLogit() async throws {
        let line = try LabLine(start: Position(fen: "k7/8/2K5/8/8/8/8/7R b - - 0 1"))
        for level in [600, 2400] {
            let ranker = MaiaRanker { input in
                #expect(input.mover == level && input.opponent == level)
                let best = try #require(input.indices.first { $0.key.uci == "a8b8" })
                var logits = [Float](repeating: 0, count: 4352)
                logits[best.value] = 1
                return try MaiaPolicy(input: input, logits: logits)
            }
            #expect(try await ranker.moves(at: line, level: level) == ["a8b8", "a8a7"])
        }
    }

    @Test func rejectsInvalidLevelsBeforePrediction() async throws {
        let ranker = MaiaRanker { _ in throw MaiaOpponent.Failure.invalidResponse }
        let line = try LabLine(start: Position())
        for level in [599, 2401] {
            await #expect(throws: MaiaOpponent.Failure.invalidRequest) {
                try await ranker.moves(at: line, level: level)
            }
        }
    }
}
#endif
