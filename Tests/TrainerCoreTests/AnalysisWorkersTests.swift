import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct AnalysisWorkersTests {
    private func wait(until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(ready())
    }

    @Test func requestedWorkGetsNextFreeWorkerWithoutPreempting() async throws {
        let pool = AnalysisWorkers(limit: 2)
        pool.update(hold: .lowPower, reduced: true)
        var order = [Int]()
        var identities = Set<ObjectIdentifier>()
        var release = false
        func job(_ number: Int, _ priority: AnalysisWorkers.Priority) -> Task<Void, Error> {
            Task {
                try await pool.run(priority) { worker in
                    identities.insert(ObjectIdentifier(worker))
                    order.append(number)
                    if number == 1 { try await wait { release } }
                }
            }
        }
        let one = job(1, .routine)
        try await wait { pool.waitingCount == 1 }
        pool.update(hold: nil, reduced: true)
        try await wait { order == [1] }
        let two = job(2, .routine)
        try await wait { pool.waitingCount == 1 }
        let three = job(3, .requested)
        try await wait { pool.waitingCount == 2 }
        #expect(order == [1])
        release = true
        try await one.value
        try await two.value
        try await three.value
        #expect(order == [1, 3, 2])
        #expect(identities.count == 1)
    }

    @Test func powerHoldRestartsOnlyRequestedWorkAndCancellationWins() async throws {
        let pool = AnalysisWorkers(limit: 2)
        var starts = 0
        let request = Task {
            try await pool.run(.requested) { _ in
                starts += 1
                if starts == 1 { try await Task.sleep(for: .seconds(5)) }
                return starts
            }
        }
        var screening = false
        let routine = Task {
            try await pool.run(.routine) { _ in
                screening = true
                try await Task.sleep(for: .seconds(5))
            }
        }
        try await wait { starts == 1 && screening }
        pool.update(hold: .hot, reduced: true)
        await #expect(throws: CancellationError.self) { try await routine.value }
        try await wait { pool.waitingCount == 1 }
        let abandoned = Task {
            try await pool.run(.requested) { _ in Issue.record("Admitted while on hold") }
        }
        try await wait { pool.waitingCount == 2 }
        abandoned.cancel()
        await #expect(throws: CancellationError.self) { try await abandoned.value }
        #expect(pool.waitingCount == 1 && starts == 1)
        pool.update(hold: nil, reduced: true)
        let count = try await request.value
        #expect(count == 2 && pool.waitingCount == 0)
    }

    @Test func cancellationDrainsBeforeIdleExpiryAndHeldWorkSurvives() async throws {
        let pool = AnalysisWorkers(limit: 1, idleTimeout: .milliseconds(30))
        weak var original: EngineWorker?
        let current = Task {
            try await pool.run(.routine) { worker in
                original = worker
                try await Task.sleep(for: .seconds(5))
            }
        }
        try await wait { original != nil }
        pool.update(hold: .hot, reduced: true)
        await #expect(throws: CancellationError.self) { try await current.value }
        let next = Task { try await pool.run(.requested) { _ in 42 } }
        try await wait { pool.waitingCount == 1 && original == nil }
        pool.update(hold: nil, reduced: false)
        #expect(try await next.value == 42)
    }

    @Test func resetDropsActiveAndPendingWork() async throws {
        let pool = AnalysisWorkers(limit: 1)
        var started = false
        let current = Task {
            try await pool.run(.requested) { _ in
                started = true
                try await Task.sleep(for: .seconds(5))
            }
        }
        try await wait { started }
        let queued = Task {
            try await pool.run(.routine) { _ in Issue.record("Stale job started") }
        }
        try await wait { pool.waitingCount == 1 }
        pool.reset(limit: 2)
        await #expect(throws: CancellationError.self) { try await current.value }
        await #expect(throws: CancellationError.self) { try await queued.value }
        let next = try await pool.run(.requested) { _ in 42 }
        #expect(next == 42)
    }
}
