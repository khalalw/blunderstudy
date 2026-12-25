import Testing
@testable import TrainerCore

struct AttackMateWitnessTests {
    @Test func verifiedMateStaysSeparateFromMaterial() async throws {
        // A rook wins the bishop before delivering a back-rank mate.
        let fen = "r5k1/8/8/8/3B4/8/1PP2PPP/6K1 b - - 0 1"
        let start = try Position(fen: fen)
        let board = start.playing(try #require(start.parse("a8a4")))
        let probe = MaterialProbe(position: board, previous: start)
        let move = try #require(probe.neglect)
        #expect(move.uci == "b2b3")
        let loss = ["b2b3", "a4d4", "c2c3", "d4d5", "c3c4", "d5d1"]
        let save = ["d4e3", "g8f7", "b2b3", "f7e6", "c2c3", "e6d5"]
        func trial(_ early: [String], _ late: [String], gap: Int = 800) -> MaterialSearch {
            let scores = MatchedScores(earlyBest: gap, earlyPlayed: 0, best: gap, played: 0, agreed: true)
            let assessment = Assessment(best: save[0], bestLine: save, playedLine: late,
                verdict: "", detail: "", stable: true, grade: .miss, scores: scores)
            return MaterialSearch(assessment: assessment, earlierBest: save, earlierPlayed: early,
                                  decisiveLoss: false, sound: false, adverseMate: true)
        }
        func preview(_ candidate: MaterialSearch) async throws -> MaterialReview {
            try await probe.preview(initialFEN: fen, prefix: ["a8a4"], baseline: probe.confirm(nil),
                trials: [move.uci: candidate]) { _, _ in throw LabError.invalid }
        }
        let mating = trial(loss, loss)
        #expect(mating.hasVerifiedMatingLoss(on: board, after: move))
        #expect(probe.confirm(mating).example == nil)
        let withheld = try await preview(mating)
        #expect(withheld.previewStop == .verifiedMate && withheld.example == nil && !withheld.resolved)

        let short = Array(loss.dropLast())
        let bypass = ["b2b3", "a4a5", "c2c3", "a5e5", "c3c4", "e5e1"]
        #expect(trial(bypass, bypass).hasVerifiedMatingLoss(on: board, after: move))
        for invalid in [trial(short, loss), trial(loss, short), trial(loss, loss, gap: 200),
                        trial(bypass, bypass)] {
            let rejected = try await preview(invalid)
            #expect(rejected.example == nil)
        }
    }
}
