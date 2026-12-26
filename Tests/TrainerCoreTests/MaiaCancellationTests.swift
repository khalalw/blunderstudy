#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct MaiaCancellationTests {
    /// Only the first call blocks. It observes cancellation but still returns
    /// a valid policy, like a synchronous Core ML prediction already running.
    private actor DelayedPrediction {
        private var pending: CheckedContinuation<Void, Never>?
        private var started = false
        private var cancelled = false

        func predict(_ input: MaiaInput) async throws -> MaiaPolicy {
            if !started {
                started = true
                let timeout = Task {
                    try await Task.sleep(for: .seconds(10))
                    Issue.record("Prediction was never released")
                    release()
                }
                defer { timeout.cancel() }
                await withTaskCancellationHandler {
                    await withCheckedContinuation { pending = $0 }
                } onCancel: {
                    Task { await self.observeCancellation() }
                }
            }
            return try MaiaPolicy(input: input, logits: [Float](repeating: 0, count: 4352))
        }

        private func observeCancellation() { cancelled = true }

        func waitForStart() async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while pending == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            try #require(pending != nil)
        }

        func releaseAfterCancellation() async throws {
            defer { release() }
            let deadline = ContinuousClock.now + .seconds(5)
            while !cancelled && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            try #require(cancelled && pending != nil)
        }

        private func release() {
            pending?.resume()
            pending = nil
        }
    }

    enum Interruption: CaseIterable { case caller, stop, replace }

    @Test(arguments: Interruption.allCases)
    func latePredictionNeverReachesTheCaller(_ action: Interruption) async throws {
        let delay = DelayedPrediction()
        let player = MaiaOpponent(predict: { try await delay.predict($0) })
        let line = try LabLine(start: Position())
        let old = Task { try await player.reply(in: line, elo: 600) }
        try await delay.waitForStart()
        let replacement: Task<Move, Error>?
        switch action {
        case .caller:
            old.cancel()
            replacement = nil
        case .stop:
            await player.stop()
            replacement = nil
        case .replace:
            replacement = Task { try await player.reply(in: line, elo: 2400) }
        }
        try await delay.releaseAfterCancellation()
        await #expect(throws: CancellationError.self) { try await old.value }
        let move: Move
        if let replacement { move = try await replacement.value }
        else { move = try await player.reply(in: line, elo: 2400) }
        #expect(line.board.legalMoves.contains(move))
    }

    @Test(arguments: [true, false])
    func rankingStaysSerialAndDoesNotBlockPlay(stop: Bool) async throws {
        let delay = DelayedPrediction()
        let ranker = MaiaRanker(predict: { try await delay.predict($0) })
        let board = Position()
        let first = try #require(board.parse("e4"))
        let second = try #require(board.playing(first).parse("e5"))
        let line = try LabLine(start: board, moves: [first, second])
        let old = Task { try await ranker.moves(at: line, level: 1500) }
        try await delay.waitForStart()
        await #expect(throws: MaiaOpponent.Failure.invalidRequest) {
            try await ranker.moves(at: line, level: 1500)
        }

        let player = MaiaOpponent(predict: { try await delay.predict($0) })
        let move = try await player.reply(in: line, elo: 1500)
        #expect(line.board.legalMoves.contains(move))

        let interrupt = Task {
            if stop { await ranker.stop() } else { old.cancel() }
        }
        try await delay.releaseAfterCancellation()
        await interrupt.value
        await #expect(throws: CancellationError.self) { try await old.value }
        let current = try await ranker.moves(at: line, level: 1500)
        #expect(current == Array(line.board.legalMoves.map(\.uci).sorted().prefix(20)))
    }
}
#endif
