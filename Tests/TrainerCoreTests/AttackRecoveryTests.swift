import Testing
@testable import TrainerCore

struct AttackRecoveryTests {
    @Test func partialRecoveryRequiresTwoPointsInBothLossesAndSafeDefenses() async throws {
        // The bishop is lost outright on d4. The rook can recover a pawn elsewhere.
        let fen = "6k1/1pp5/p3p3/8/3B4/8/1PP3PP/RN2K1N1 b - - 0 1"
        let start = try Position(fen: fen)
        let board = start.playing(try #require(start.parse("e6e5")))
        let probe = MaterialProbe(position: board, previous: start).forPreview
        #expect(probe.minimumGain == 3 && probe.neglect?.uci == "b1c3")

        let partial = ["b1c3", "e5d4", "a1a6", "g8f7", "g1f3", "c7c6"]
        let twoPawns = ["b1c3", "e5d4", "a1a6", "b7b6", "a6b6", "c7c6"]
        let saves = ["d4c5", "g8f7", "g1f3", "c7c6", "b1c3", "f7e6"]
        let losesTwo = ["d4c5", "b7b6", "c5b6", "c7b6", "g1f3", "g8f7"]
        for line in [partial, twoPawns, saves, losesTwo] {
            try #require(board.replay(line) != nil)
        }
        func preview(_ early: [String], _ late: [String], _ firstSave: [String], _ lastSave: [String]) async throws -> MaterialReview {
            let value = Assessment(best: lastSave[0], bestLine: lastSave, playedLine: late,
                                   verdict: "", detail: "", stable: true)
            let trial = MaterialSearch(assessment: value, earlierBest: firstSave, earlierPlayed: early,
                                       decisiveLoss: true, sound: false)
            let baseline = probe.confirm(trial)
            #expect(baseline.example == nil && baseline.detector == 2)
            return try await probe.preview(initialFEN: fen, prefix: ["e6e5"], baseline: baseline,
                                           trials: ["b1c3": trial]) { other, deeper in
                // A failed recovery can trigger one extra v15 witness.
                #expect(other.uci != "b1c3" && !deeper)
                return MaterialSearch(assessment: value, earlierBest: [other.uci],
                                      earlierPlayed: [other.uci], decisiveLoss: false, sound: false)
            }
        }
        let valid = try await preview(partial, partial, saves, saves)
        #expect(valid.example?.neglect == partial && valid.current && !valid.resolved)
        #expect(try await preview(twoPawns, partial, saves, saves).example == nil)
        #expect(try await preview(partial, twoPawns, saves, saves).example == nil)
        #expect(try await preview(partial, partial, losesTwo, saves).example == nil)
        #expect(try await preview(partial, partial, saves, losesTwo).example == nil)
    }
}
