import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct IdleWorkerTests {
    private func wait(until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(ready())
    }

    @Test func queuedGamesGoFirstAndOnlyOnePuzzleRunsWhenIdle() async throws {
        let pool = AnalysisWorkers(limit: 2)
        pool.update(hold: .lowPower, reduced: false)
        var order = [Int]()
        var released = 0
        func job(_ number: Int, _ priority: AnalysisWorkers.Priority) -> Task<Void, Error> {
            Task {
                try await pool.run(priority) { _ in
                    order.append(number)
                    try await wait { released >= number }
                }
            }
        }
        let first = job(2, .opportunistic)
        try await wait { pool.waitingCount == 1 }
        let second = job(3, .opportunistic)
        try await wait { pool.waitingCount == 2 }
        let game = job(1, .routine)
        try await wait { pool.waitingCount == 3 }
        pool.update(hold: nil, reduced: false)
        try await wait { order == [1] }
        #expect(pool.waitingCount == 2)
        released = 1
        try await game.value
        try await wait { order == [1, 2] }
        #expect(pool.waitingCount == 1)
        released = 3
        try await first.value
        try await second.value
        #expect(order == [1, 2, 3])
    }

    @Test(arguments: [AnalysisWorkers.Priority.routine, .requested])
    func arrivingGamePreemptsPuzzleWithoutRetiringWorker(_ priority: AnalysisWorkers.Priority) async throws {
        let pool = AnalysisWorkers(limit: 1)
        var slot: ObjectIdentifier?
        var drained = false
        let puzzle = Task {
            try await pool.run(.opportunistic) { worker in
                slot = ObjectIdentifier(worker)
                do { try await Task.sleep(for: .seconds(5)) }
                catch {
                    drained = true
                    throw EngineProbe.Failure.disconnected
                }
            }
        }
        try await wait { slot != nil }
        try await pool.run(priority) { worker in
            #expect(drained)
            #expect(slot == ObjectIdentifier(worker))
        }
        await #expect(throws: CancellationError.self) { try await puzzle.value }
        #expect(pool.waitingCount == 0)
    }

    @Test func revokingPuzzleAccessLeavesGameAlone() async throws {
        let pool = AnalysisWorkers(limit: 1)
        var started = false, release = false
        let game = Task {
            try await pool.run(.routine) { _ in
                started = true
                try await wait { release }
            }
        }
        try await wait { started }
        let puzzle = Task {
            try await pool.run(.opportunistic) { _ in Issue.record("Abandoned puzzle started") }
        }
        try await wait { pool.waitingCount == 1 }
        pool.cancelOpportunistic()
        await #expect(throws: CancellationError.self) { try await puzzle.value }
        release = true
        try await game.value
        #expect(pool.waitingCount == 0)
    }

    @Test func revokingPuzzleAccessStopsActiveAndQueuedChecks() async throws {
        let pool = AnalysisWorkers(limit: 1)
        var started = false
        let active = Task {
            try await pool.run(.opportunistic) { _ in
                started = true
                try await Task.sleep(for: .seconds(5))
            }
        }
        try await wait { started }
        let queued = Task {
            try await pool.run(.opportunistic) { _ in Issue.record("Revoked puzzle started") }
        }
        try await wait { pool.waitingCount == 1 }
        pool.cancelOpportunistic()
        await #expect(throws: CancellationError.self) { try await active.value }
        await #expect(throws: CancellationError.self) { try await queued.value }
        #expect(pool.waitingCount == 0)
    }

    #if os(macOS) && DEBUG
    @Test(arguments: [false, true])
    func preemptionWaitsForAdapterExit(duringSearch: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let started = dir.appendingPathComponent("started"), released = dir.appendingPathComponent("released")
        let digest = String(repeating: "0", count: 64)
        // Mimic an adapter waiting for quit, either before its greeting or
        // during a search. A slow exit represents cleanup of the slot lock.
        let script = """
        if [ "$1" = search ]; then
            echo 'blunderstudy-worker-v1 \(digest) \(BatchWorker.network) Stockfish 19'
            IFS= read -r search || exit 1
        fi
        : > "$2"
        IFS= read -r request || exit 1
        [ "$request" = '{"type":"quit"}' ] || exit 1
        /bin/sleep 0.1
        : > "$3"
        """
        let shell = URL(fileURLWithPath: "/bin/sh")
        let worker = BatchWorker(testExecutable: shell,
            arguments: ["-c", script, "adapter", duringSearch ? "search" : "hello", started.path, released.path],
            name: "Stockfish 19", digest: digest)
        let pool = AnalysisWorkers(limit: 1, batch: worker)
        let key = try EngineAnalysis.request(shell, Position().fen, [], "e2e4")
        let puzzle = Task {
            try await pool.run(.opportunistic) { worker in
                try await BatchWorker.$validateTicket.withValue({}) {
                    try await worker.run(key, timeout: .seconds(5), profile: .init(.standard)) { session in
                        _ = try await session.search(key.position, nodes: 1)
                    }
                }
            }
        }
        defer { puzzle.cancel() }
        try await wait { FileManager.default.fileExists(atPath: started.path) }
        try await pool.run(.routine) { _ in
            #expect(FileManager.default.fileExists(atPath: released.path))
        }
        await #expect(throws: CancellationError.self) { try await puzzle.value }
    }
    #endif
}
