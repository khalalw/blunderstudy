#if os(macOS)
import CryptoKit
import Foundation
import Testing
@testable import TrainerCore

struct MaiaParityTests {
    // Pinned PyTorch reference.py rows 0, 7, 8, 10, 12, 14, 16, 18 (zero-based).
    // The paired special positions exercise both orientations with different Elos.
    private typealias Fixture = (fen: String, moves: String, mover: Int, opponent: Int, first: String, probability: Double)
    private let fixtures: [Fixture] = [
        (Position().fen, "", 600, 600, "e2e4", 0.6285467147827148),
        (Position().fen, "e2e4 e7e5 g1f3 b8c6 f1b5 a7a6 b5a4", 1500, 1500, "b7b5", 0.44702866673469543),
        ("r3k2r/ppp2ppp/8/8/8/8/PPP2PPP/R3K2R b KQkq - 0 1", "a7a6", 1900, 1900, "e1c1", 0.6436784267425537),
        ("r3k2r/ppp2ppp/8/8/8/8/PPP2PPP/R3K2R w KQkq - 0 1", "a2a3", 600, 2400, "e8g8", 0.3063526749610901),
        (Position().fen, "e2e4 a7a6 e4e5 d7d5", 1500, 1500, "d2d4", 0.4727891981601715),
        ("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR b KQkq - 0 1", "e7e5 a2a3 e5e4 d2d4",
         2400, 2400, "e4d3", 0.5053677558898926),
        ("r6k/1P4p1/8/8/8/8/8/7K b - - 0 1", "h8g8", 1000, 2000, "b7a8q", 0.8817546367645264),
        ("7k/8/8/8/8/8/1p4P1/R6K w - - 0 1", "h1g1", 1900, 1900, "b2a1q", 0.9598795175552368)
    ]

    private func input(_ fixture: Fixture) throws -> MaiaInput {
        var line = try LabLine(start: Position(fen: fixture.fen))
        for token in fixture.moves.split(separator: " ") {
            let move = try #require(line.board.legalMoves.first { $0.uci == token })
            line.append(move)
        }
        let input = try MaiaInput(line: line, mover: fixture.mover, opponent: fixture.opponent)
        #expect(Set(input.indices.keys) == Set(line.board.legalMoves))
        return input
    }

    @Test func tokensAndEveryLegalIndexMatchPyTorch() throws {
        // Concatenate raw little-endian FP32 frames and, separately, each
        // board's UCI-sorted vocabulary entries (including all underpromotions).
        var tokens = Data(), indices = Data()
        for fixture in fixtures {
            let encoded = try input(fixture)
            #expect(encoded.tokens.count == 64 * 97)
            encoded.tokens.withUnsafeBytes { tokens.append(contentsOf: $0) }
            for (move, index) in encoded.indices.sorted(by: { $0.key.uci < $1.key.uci }) {
                indices.append(contentsOf: "\(move.uci):\(index)\n".utf8)
            }
        }
        func digest(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        #expect(digest(tokens) == "f25f56407846ea85e27e01d27900dfdf3e75b5df2ece7fe87b11697b17fa6224")
        #expect(digest(indices) == "6d5d00c4d56d5662dd21ad141996bf535dff86f90362efc96cc2d27bd4202e5f")
    }

    @Test func invalidOutputAndUnavailableModelFailClosed() async throws {
        let encoded = try input(fixtures[0])
        for logits: [Float] in [[], [Float](repeating: .nan, count: 4352)] {
            #expect(throws: MaiaOpponent.Failure.invalidResponse) {
                try MaiaPolicy(input: encoded, logits: logits)
            }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = MaiaModel(url: root)
        let player = MaiaOpponent(predict: { try await model.predict($0) })
        await #expect(throws: MaiaOpponent.Failure.unavailable) {
            try await player.reply(in: LabLine(start: Position()), elo: 1500)
        }
    }

    @Test func murphyPreservesBothRatingsAndUsesLegalDoublePrecisionSoftmax() throws {
        let line = try LabLine(start: Position())
        let encoded = try MaiaInput(line: line, mover: 570, opponent: 2560)
        #expect(encoded.mover == 570 && encoded.opponent == 2560)
        #expect(throws: MaiaOpponent.Failure.invalidRequest) {
            try MaiaInput(line: line, mover: 1000, opponent: 0)
        }
        var logits = [Float](repeating: 0, count: 4352)
        logits[0] = 99 // Illegal a1a1.
        let top = try #require(encoded.indices.first { $0.key.uci == "e2e4" })
        logits[top.value] = 1
        let policy = try MaiaPolicy.murphy(input: encoded, board: line.board, logits: logits)
        #expect(policy.count == 20)
        #expect(policy.prefix(5).map { $0.move.uci } == ["e2e4", "g1h3", "g1f3", "b1c3", "b1a3"])
        #expect(abs(policy[0].probability - 1 / (1 + 19 * exp(-1.0))) < 1e-14)
        #expect(abs(policy.reduce(0) { $0 + $1.probability } - 1) < 1e-14)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MAIA"] == "1"))
    func murphyPolicyUsesTheRealPrefixAndOpponentRating() async throws {
        let model = MaiaModel(url: MaiaModel.location)
        var line = try LabLine(start: Position())
        for uci in "d2d4 d7d5 c2c4 e7e6 b1c3 g8f6 c1g5 b8d7 c4d5 e6d5".split(separator: " ") {
            line.append(try #require(line.board.legalMoves.first { $0.uci == uci }))
        }
        // P(6.Nxd5) from Murphy v1.0 policy.infer on CPU, before Stockfish.
        let bare = try LabLine(start: line.board)
        for (history, opponent, expected) in [(line, 1500, 0.6803731001446987),
                                               (line, 2650, 0.38045502188023905),
                                               (bare, 1500, 0.31193262440740205)] {
            let input = try MaiaInput(line: history, mover: 1500, opponent: opponent)
            let policy = try await model.murphyPolicy(input: input, board: history.board)
            let choice = try #require(policy.first { $0.move.uci == "c3d5" })
            #expect(abs(choice.probability - expected) <= 0.00002)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MAIA"] == "1"))
    func verifiedModelLoadFailureIsDistinctAndRetryable() async throws {
        let model = MaiaModel(url: MaiaModel.location)
        await #expect(throws: MaiaOpponent.Failure.loadFailed) {
            try await model.load { _, _ in throw CocoaError(.fileReadUnknown) }
        }
        #expect(MaiaOpponent.Failure.loadFailed.localizedDescription != MaiaOpponent.Failure.unavailable.localizedDescription)
        try await model.load()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MAIA"] == "1"))
    func nativePlayerAndRankerUseLegalMovesForBothSides() async throws {
        try #require(MaiaOpponent.installed)
        try await MaiaOpponent.checkInstallation()
        let player = MaiaOpponent()
        await player.prepare()
        let ranker = MaiaRanker()
        var line = try LabLine(start: Position())
        for level in [600, 2400] {
            let legal = line.board.legalMoves
            let move = try await player.reply(in: line, elo: level)
            try #require(legal.contains(move))
            let ranked = try await ranker.moves(at: line, level: level)
            #expect(ranked.count == min(20, legal.count))
            #expect(Set(ranked).count == ranked.count)
            #expect(Set(ranked).isSubset(of: Set(legal.map(\.uci))))
            #expect(try await ranker.moves(at: line, level: level) == ranked)
            line.append(move)
        }
        await player.stop()
        await ranker.stop()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MAIA"] == "1"))
    func damagedModelCannotLoad() async throws {
        let files = FileManager.default
        let copy = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".mlmodelc")
        defer { try? files.removeItem(at: copy) }
        try files.copyItem(at: MaiaModel.location, to: copy)
        try #require(MaiaModel.verified(copy))
        #expect(!MaiaNetwork.verified(copy, sha256: MurphyFast.sha256))
        let graph = copy.appendingPathComponent("model.mil")
        let date = try #require(files.attributesOfItem(atPath: graph.path)[.modificationDate] as? Date)
        var bytes = try Data(contentsOf: graph)
        bytes[0] ^= 1
        try bytes.write(to: graph, options: .atomic)
        // A same-size atomic replacement can preserve the original date.
        try files.setAttributes([.modificationDate: date], ofItemAtPath: graph.path)
        #expect(!MaiaModel.verified(copy))
        let model = MaiaModel(url: copy)
        await #expect(throws: MaiaOpponent.Failure.unavailable) { try await model.load() }
        bytes[0] ^= 1
        try bytes.write(to: graph, options: .atomic)
        #expect(MaiaModel.verified(copy))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MAIA"] == "1"))
    func compiledPolicyMatchesPyTorchBeforeSampling() async throws {
        let model = MaiaModel(url: MaiaModel.location)
        for fixture in fixtures {
            let encoded = try input(fixture)
            let policy = try await model.predict(encoded)
            #expect(Set(policy.probabilities.keys) == Set(encoded.indices.keys))
            #expect(policy.probabilities.values.allSatisfy { $0.isFinite && $0 >= 0 })
            #expect(abs(policy.probabilities.values.reduce(0, +) - 1) <= 1e-6)
            #expect(policy.ranked.first == fixture.first)
            let first = try #require(encoded.indices.keys.first { $0.uci == fixture.first })
            let probability = try #require(policy.probabilities[first])
            let difference = abs(probability - fixture.probability)
            #expect(difference <= 1e-4, "Core ML \(probability), PyTorch \(fixture.probability), absolute difference \(difference)")
            #expect(encoded.indices[policy.sample()] != nil)
        }
    }
}
#endif
