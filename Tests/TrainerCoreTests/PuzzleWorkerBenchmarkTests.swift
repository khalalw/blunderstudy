#if os(macOS) && DEBUG
import CryptoKit
import Foundation
import Testing
@testable import TrainerCore

/// An explicit, bounded check of the configured worker. Only these fixtures
/// enter the real background verifier. No library, importer or app preferences.
struct PuzzleWorkerBenchmarkTests {
    private enum Failure: Error {
        case settings, receipt, timeout, interrupted, localProof, fallback, mismatch
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BLUNDERSTUDY_PUZZLE_BENCHMARK"] == "1"))
    func compareBackgroundPuzzleChecks() async throws {
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await Self.compare() }
                group.addTask {
                    try await Task.sleep(for: .seconds(120))
                    throw Failure.timeout
                }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as Failure {
            throw failure
        } catch {
            // Keep paths, endpoint details and engine diagnostics out of test output.
            throw Failure.interrupted
        }
    }

    @MainActor private static func compare() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["STOCKFISH_PATH"], path.hasPrefix("/"),
              let config = env["BLUNDERSTUDY_WORKER_CONFIG"],
              let defaults = UserDefaults(suiteName: UUID().uuidString) else { throw Failure.settings }
        let endpoint = try BatchEndpoint.diagnostic(file: config, environment: env)
        let worker = BatchWorker(endpoint)
        let engine = LocalEngine(preferences: defaults)
        defer { engine.disconnect() }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let data = try BatchEndpoint.readPrivate(config + ".parity.json")
        let receipt = try JSONDecoder().decode(BatchParityReceipt.self, from: data)
        try await engine.connectResolved(file) {
            let digest = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
                .map { String(format: "%02x", $0) }.joined()
            guard receipt.matches(configSHA256: endpoint.configSHA256, localEngineSHA256: digest, endpoint: endpoint)
            else { throw Failure.receipt }
        }
        guard engine.name == endpoint.engineName, engine.automatic == receipt.profile else { throw Failure.settings }

        // Two synthetic mates and CC0 Lichess defense 01MiZ from UnfamiliarTests.
        func row(_ id: String, _ fen: String, _ moves: String, _ theme: String) -> ExampleInput {
            .csv(PuzzleRow(id: id, fen: fen, moves: moves.components(separatedBy: " "), rating: 1100,
                           themes: theme, url: "https://lichess.org/game/abcdefgh#2",
                           digest: String(repeating: "a", count: 64), row: 1))
        }
        let inputs = [
            row("Queen", "5r1k/6pp/4Q2N/8/q7/8/5PPP/6K1 b - - 0 1", "a4a3 e6g8 f8g8 h6f7", "mate"),
            row("Black", "rnbqkbnr/pppp1ppp/8/4p3/8/5P2/PPPPP1PP/RNBQKBNR w KQkq - 0 2", "g2g4 d8h4", "mateIn1"),
            row("01MiZ", "r1b2rk1/p1ppq3/5n1p/2p3p1/2Q1p3/2N2P2/PPP2KPP/4RB1R b - - 1 15",
                "d7d5 c3d5 f6g4 f2g1", "defensiveMove")
        ]
        var local = [UnfamiliarExample?]()
        let start = ContinuousClock.now
        for input in inputs {
            let result = try await engine.verifyExample(input, background: true)
            if let result, !result.valid || result.puzzle.proof.exact { throw Failure.localProof }
            local.append(result)
        }
        guard local[0] != nil, local[2] != nil else { throw Failure.localProof }
        let localTime = start.duration(to: .now)
        try endpoint.validateForLaunch()
        engine.useBatchWorker(worker, plan: try BatchPlan.read(for: endpoint), publicPuzzles: true)
        let online = ContinuousClock.now
        for (i, input) in inputs.enumerated() {
            let actual = try await engine.verifyExample(input, background: true)
            guard engine.remoteScreening, engine.workerPuzzlesReturned == i + 1 else { throw Failure.fallback }
            if actual == nil && local[i] == nil { continue }
            guard let actual, let expected = local[i], actual.valid, actual.puzzle.engine == worker.provenance,
                  actual.puzzle.proof == expected.puzzle.proof, actual.solution == expected.solution,
                  actual.skills == expected.skills, actual.attack == expected.attack else { throw Failure.mismatch }
        }
        let workerTime = online.duration(to: .now)
        print("Puzzle benchmark · \(inputs.count) matching results · \(local.compactMap { $0 }.count) accepted · local \(localTime) · worker \(workerTime)")

        // Submit a completed synthetic game while a fourth search owns the
        // worker. Measure how long it takes for the puzzle to release the slot.
        let sample = Data("""
        [Event "Synthetic"]
        [Result "0-1"]

        1.f3 e5 2.g4 Qh4# 0-1
        """.utf8)
        guard let game = PGN.parse(sample).games.first else { throw Failure.settings }
        let item = LibraryGame(game: game, side: .white, imported: .now)
        guard let decision = Decision(.game(item.id, 0), library: [item]) else { throw Failure.settings }
        let puzzle = Task { try await engine.verifyExample(inputs[2], background: true) }
        defer { puzzle.cancel() }
        for _ in 0..<1000 where !engine.workerPuzzleRunning { try await Task.sleep(for: .milliseconds(10)) }
        guard engine.workerPuzzleRunning else { throw Failure.interrupted }
        let arrival = ContinuousClock.now
        async let screen = engine.evaluateInBackground(decision, completedGame: item)
        do {
            _ = try await puzzle.value
            throw Failure.interrupted
        } catch is CancellationError { try Task.checkCancellation() }
        let yieldTime = arrival.duration(to: .now)
        _ = try await screen
        guard engine.remoteScreening, engine.workerReturned == 1, engine.workerPuzzlesReturned == inputs.count,
              !engine.workerPuzzleRunning else { throw Failure.fallback }
        print("Game priority · puzzle released in \(yieldTime) · game decision returned in \(arrival.duration(to: .now))")
    }
}
#endif
