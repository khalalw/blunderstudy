#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct MurphyParityTests {
    @Test func frozenReaderAndDigest() throws {
        let model = try Murphy1.bundled()
        let inputs = [1000, 52.57517538936253, 0.8071197487685546, 0.7376456617297636,
                      0.6741849759786757, 1.0600552829099337, 4]
        #expect(abs(try model.predict(inputs) - 0.6916827522967276) < 1e-12)
        #expect(throws: Murphy1.PredictionError.unsupportedFormat) { try Murphy1(verified: Data()) }
    }

    @Test func independentRatingsOnLichessScale() throws {
        let fixture = MaiaMistakeTests()
        let item = try fixture.game(white: "1000", black: "2000", side: .black,
                                    link: "https://chess.com/game/live/3456", control: "300")
        #expect(MurphyRatings(item) == MurphyRatings(mover: 2080, opponent: 1425))
        #expect(try MurphyRatings(fixture.game(white: "?")) == nil)
        #expect(try MurphyRatings(fixture.game(black: "0")) == nil)
    }

    private struct Reference: Decodable {
        struct Search: Decodable {
            let move: String
            let cp, mate: Int?
        }
        let moves: [String]
        let white, black: Int
        let policy: [String: Double]
        let searches: [Search]
        let inputs: [Double]
        let forecast: Double
    }

    // Scripts/validation/murphy_reference.py generates the CC0 inputs locally.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MURPHY"] != nil))
    func fullHistoryParity() async throws {
        let env = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: try #require(env["VERIFY_MURPHY"]))
        let engine = try await MurphyEngine(executable: URL(fileURLWithPath: try #require(env["VERIFY_STOCKFISH"])))
        let scorer = try MurphyPredictor(engine: engine, model: root.appendingPathComponent("Maia.mlmodelc"))
        let rows = try Data(contentsOf: root.appendingPathComponent("reference.jsonl")).split(separator: 10)
        try #require(rows.count == 203)
        var exact = 0, searches = 0, within = 0, bounded = 0
        var maxPolicy = 0.0, maxForecast = 0.0
        var maxInputs = Array(repeating: 0.0, count: 7)
        let trap = [6917, 6065, 3461]
        for (index, data) in rows.enumerated() {
            let ref = try JSONDecoder().decode(Reference.self, from: data)
            let line = try LabLine(initialFEN: Position().fen, prefix: ref.moves)
            let white = line.board.turn == .white
            let ratings = MurphyRatings(mover: white ? ref.white : ref.black, opponent: white ? ref.black : ref.white)
            let best = try await engine.search(line)
            let result = try await scorer.predict(line, ratings: ratings, best: best)
            try #require(result.searches.count == ref.searches.count)
            for (actual, expected) in zip(result.searches, ref.searches) {
                searches += 1
                if actual.bounded { bounded += 1 }
                if actual.root == expected.move && actual.centipawns == expected.cp && actual.mate == expected.mate {
                    exact += 1
                }
            }
            try #require(result.policy.count == ref.policy.count)
            for (move, probability) in result.policy {
                let expected = try #require(ref.policy[move.uci])
                maxPolicy = max(maxPolicy, abs(probability - expected))
            }
            try #require(ref.inputs.count == 7)
            for i in ref.inputs.indices {
                maxInputs[i] = max(maxInputs[i], abs(result.inputs[i] - ref.inputs[i]))
            }
            let delta = abs(result.forecast - ref.forecast)
            if index < 3 {
                print("Elephant Trap \(ratings.mover) \(result.forecast * 100)%")
                #expect(Int((result.forecast * 10000).rounded()) == trap[index])
                #expect(delta < 0.00005)
            } else {
                if delta <= 0.01 { within += 1 }
                maxForecast = max(maxForecast, delta)
            }
        }
        print("Exact searches \(exact)/\(searches), including \(bounded) bounds. Max Maia error \(maxPolicy)")
        print("Max input errors \(maxInputs). Forecasts within 1 pp \(within)/200, max error \(maxForecast * 100) pp")
        #expect(exact == searches)
        #expect(maxPolicy <= 0.00002)
        #expect(maxInputs[0] == 0 && maxInputs[1] < 1e-12 && maxInputs[6] == 0)
        #expect(maxInputs[2...5].allSatisfy { $0 < 0.0001 })
        #expect(within >= 198)
    }
}
#endif
