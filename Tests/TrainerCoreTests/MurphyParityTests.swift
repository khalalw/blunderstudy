#if os(macOS)
import CryptoKit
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
        let logit: Double?
        let tokensSHA256: String?
        let forecast: Double
    }

    @Test func frozenMurphy2AndFastCalibration() throws {
        // Public v2.0, Elephant Trap at 1000, including the full ten-ply history.
        let assets = MurphyPredictor.resources
        let fast = try MurphyFast(url: assets, resources: assets)
        let p = try fast.probability(logit: -1.488260269165039)
        #expect(abs(p - 0.192108142056271) < 1e-12)
        #expect(throws: Murphy1.PredictionError.invalidScore) { try fast.probability(logit: .nan) }
        let inputs = [1000, 52.57517538936253, 0.8071197487685546, 0.7376456617297636,
                      0.6741849759786757, 1.0600552829099337, 4, p]
        let trees = try MurphyFast.trees(in: assets)
        #expect(abs(try trees.predict(inputs) - 0.6524386915517414) < 1e-12)
        #expect(throws: Murphy1.PredictionError.invalidInputs) { try trees.predict(Array(inputs.dropLast())) }
        #expect(throws: Murphy1.PredictionError.invalidInputs) { try trees.predict(Array(inputs.dropLast()) + [.nan]) }
        let missing = try MaiaInput(line: LabLine(start: Position()), mover: 1000, opponent: 1000)
        #expect(throws: MaiaOpponent.Failure.unavailable) { try fast.logit(missing) }
    }

    @Test func damagedMurphy2ResourcesFailClosed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["murphy-2.json", "murphy-fast.json"] {
            var data = try Data(contentsOf: MurphyPredictor.resources.appendingPathComponent(name))
            data.append(32) // Still valid JSON.
            try data.write(to: root.appendingPathComponent(name))
        }
        #expect(throws: Murphy1.PredictionError.unsupportedFormat) { try MurphyFast.trees(in: root) }
        #expect(throws: Murphy1.PredictionError.unsupportedFormat) { try MurphyFast(url: root, resources: root) }
    }

    // Scripts/validation/murphy_reference.py generates the CC0 inputs locally.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MURPHY"] != nil))
    func fullHistoryParity() async throws {
        try await verify(v2: false)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MURPHY2"] != nil))
    func murphy2FullHistoryParity() async throws {
        try await verify(v2: true)
    }

    private func verify(v2: Bool) async throws {
        let env = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: try #require(env[v2 ? "VERIFY_MURPHY2" : "VERIFY_MURPHY"]))
        let stockfish = URL(fileURLWithPath: try #require(env["VERIFY_STOCKFISH"]))
        let scorer: MurphyPredictor
        if v2 {
            scorer = try await MurphyPredictor(murphy2At: root, stockfish: stockfish)
        } else {
            let engine = try await MurphyEngine(executable: stockfish)
            scorer = try MurphyPredictor(engine: engine, model: root.appendingPathComponent("Maia.mlmodelc"))
        }
        let rows = try Data(contentsOf: root.appendingPathComponent("reference.jsonl")).split(separator: 10)
        let sample = v2 ? 1000 : 200
        try #require(rows.count == sample + 3)
        var exact = 0, searches = 0, within = 0, bounded = 0
        var maxPolicy = 0.0, maxForecast = 0.0, maxTV = 0.0, maxLogit = 0.0
        var top = 0, fastTop = 0, forecastTop = 0
        var maxInputs = Array(repeating: 0.0, count: v2 ? 8 : 7)
        let trap = v2 ? [6524, 5581, 2383] : [6917, 6065, 3461]
        var positions = Set<Data>()
        var times = [Double]()
        for (index, data) in rows.enumerated() {
            let ref = try JSONDecoder().decode(Reference.self, from: data)
            let line = try LabLine(initialFEN: Position().fen, prefix: ref.moves)
            let white = line.board.turn == .white
            let mover = white ? ref.white : ref.black, opponent = white ? ref.black : ref.white
            let start = DispatchTime.now().uptimeNanoseconds
            let result = try await scorer.predict(line, mover: mover, opponent: opponent)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            try #require(result.searches.count == ref.searches.count)
            for (actual, expected) in zip(result.searches, ref.searches) {
                searches += 1
                if actual.bounded { bounded += 1 }
                if actual.root == expected.move && actual.centipawns == expected.cp && actual.mate == expected.mate {
                    exact += 1
                }
            }
            let actual = Dictionary(uniqueKeysWithValues: result.policy.map { ($0.move.uci, $0.probability) })
            try #require(actual.keys == ref.policy.keys)
            try #require(Set(actual.keys) == Set(line.board.legalMoves.map(\.uci)))
            for dist in [actual, ref.policy] {
                try #require(dist.values.allSatisfy { (0...1).contains($0) })
                try #require(abs(dist.values.reduce(0, +) - 1) <= 1e-6)
            }
            let errors = actual.map { abs($0.value - ref.policy[$0.key]!) }
            maxPolicy = max(maxPolicy, errors.max() ?? 0)
            maxTV = max(maxTV, errors.reduce(0, +) / 2)
            let moves = actual.keys.sorted()
            if moves.max(by: { actual[$0]! < actual[$1]! }) == moves.max(by: { ref.policy[$0]! < ref.policy[$1]! }) {
                top += 1
            }
            try #require(ref.inputs.count == maxInputs.count && result.inputs.count == maxInputs.count)
            for i in ref.inputs.indices {
                maxInputs[i] = max(maxInputs[i], abs(result.inputs[i] - ref.inputs[i]))
            }
            if v2 {
                let input = try MaiaInput(line: line, mover: mover, opponent: opponent)
                let digest = input.tokens.withUnsafeBytes { SHA256.hash(data: $0) }
                try #require(digest.map { String(format: "%02x", $0) }.joined() == ref.tokensSHA256)
                let logit = try #require(result.fastLogit)
                let expected = try #require(ref.logit)
                maxLogit = max(maxLogit, abs(logit - expected))
                try #require((0...1).contains(result.inputs[7]) && (0...1).contains(ref.inputs[7]))
                if (result.inputs[7] > 0.5) == (ref.inputs[7] > 0.5) { fastTop += 1 }
            }
            try #require((0...1).contains(result.forecast) && (0...1).contains(ref.forecast))
            if (result.forecast > 0.5) == (ref.forecast > 0.5) { forecastTop += 1 }
            let delta = abs(result.forecast - ref.forecast)
            if index < 3 {
                try #require(mover == 1000 + index * 500 && mover == opponent)
                try #require(ref.moves.joined(separator: " ") == "d2d4 d7d5 c2c4 e7e6 b1c3 g8f6 c1g5 b8d7 c4d5 e6d5")
                print("Elephant Trap \(mover) Swift \(result.forecast) Python \(ref.forecast)")
                #expect(Int((result.forecast * 10000).rounded()) == trap[index])
                #expect(delta < 0.00005)
            } else {
                positions.insert(line.board.referenceKey)
                if delta <= 0.01 { within += 1 }
                maxForecast = max(maxForecast, delta)
                times.append(ms)
            }
        }
        times.sort()
        let median = (times[sample / 2 - 1] + times[sample / 2]) / 2
        let p95 = times[sample * 95 / 100 - 1]
        print("Warm forecast ms median \(median), p95 \(p95), mean \(times.reduce(0, +) / Double(sample))")
        print("Exact searches \(exact)/\(searches), including \(bounded) bounds. Maia max \(maxPolicy), TV \(maxTV), top \(top)/\(rows.count)")
        print("Max input errors \(maxInputs). Forecasts within 1 pp \(within)/\(sample), max error \(maxForecast * 100) pp")
        #expect(exact == searches)
        #expect(maxPolicy <= 0.00002)
        #expect(maxTV <= 0.0002)
        #expect(Double(top) / Double(rows.count) >= 0.999)
        #expect(maxInputs[0] == 0 && maxInputs[1] < 1e-12 && maxInputs[6] == 0)
        #expect(maxInputs[2...5].allSatisfy { $0 < 0.0001 })
        if v2 {
            print("Max Fast logit error \(maxLogit), Fast top \(fastTop)/\(rows.count), forecast top \(forecastTop)/\(rows.count)")
            #expect(positions.count == sample)
            // For [mistake, no mistake], TV is exactly the error in P(mistake).
            #expect(maxInputs[7] <= 0.0001 && maxForecast <= 0.0001)
            #expect(Double(fastTop) / Double(rows.count) >= 0.999)
            #expect(Double(forecastTop) / Double(rows.count) >= 0.999)
        } else {
            #expect(within >= 198)
        }
    }
}
#endif
