import Foundation

/// Owns the utility processes. A reservation covers a whole comparison, including
/// any matched recheck. Requested work takes the next free process without
/// discarding a screening search already in progress. Only opportunistic
/// checks may be interrupted when a higher-priority job arrives.
@MainActor
final class AnalysisWorkers {
    enum Priority { case routine, requested, manual, opportunistic }

    private struct Request {
        let id: UUID
        let priority: Priority
        let start: (EngineWorker) -> Task<Void, Never>
        let reject: () -> Void
    }

    private struct Active {
        let request: Request
        let task: Task<Void, Never>
        var retry = false
        var retire = false
    }

    private let idleTimeout: Duration
    private var idle = [(worker: EngineWorker, expiry: Task<Void, Never>)]()
    private var pending = [Request]()
    private var active = [UUID: Active]()
    private var limit: Int
    private var reduced = false
    private var paused = false

    var waitingCount: Int { pending.count }
    var capacity: Int { reduced ? max(1, limit / 2) : limit }
    var available: Int { paused ? 0 : max(0, capacity - active.count - pending.count) }

    let batch: BatchWorker?

    init(limit: Int, batch: BatchWorker? = nil, idleTimeout: Duration = .seconds(60)) {
        self.limit = limit
        self.batch = batch
        self.idleTimeout = idleTimeout
    }

    func update(hold: AnalysisHold?, reduced: Bool) {
        self.reduced = reduced
        paused = hold != nil
        if paused {
            // Reports can wait. An explicit move check has a foreground
            // process on the Mac, so release its caller even before admission.
            rejectPending(.manual)
            for (id, work) in active where !work.task.isCancelled {
                active[id]?.retry = work.request.priority == .requested
                work.task.cancel()
            }
        }
        admit()
    }

    /// Never reuse a process across connections. While cancellation drains,
    /// old processes still count against the new limit.
    func reset(limit: Int) {
        self.limit = limit
        for slot in idle { slot.expiry.cancel() }
        idle.removeAll()
        for request in pending { request.reject() }
        pending.removeAll()
        for (id, work) in active {
            active[id]?.retry = false
            active[id]?.retire = true
            work.task.cancel()
        }
    }

    /// Revoke puzzle use of the worker without interrupting game analysis.
    func cancelOpportunistic() {
        rejectPending(.opportunistic)
        preemptOpportunistic()
    }

    private func rejectPending(_ priority: Priority) {
        for request in pending where request.priority == priority { request.reject() }
        pending.removeAll { $0.priority == priority }
    }

    private func preemptOpportunistic() {
        // finish() releases the slot only after cleanup drains.
        for work in active.values where work.request.priority == .opportunistic {
            work.task.cancel()
        }
    }

    func run<T: Sendable>(_ priority: Priority,
                          _ search: @escaping @MainActor (EngineWorker) async throws -> T) async throws -> T {
        let id = UUID()
        let result: T = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                guard !paused || priority != .manual else { return continuation.resume(throwing: CancellationError()) }
                let request = Request(id: id, priority: priority, start: { worker in
                    Task(priority: .utility) {
                        let answer: Result<T, Error>
                        do {
                            try Task.checkCancellation()
                            let value = try await search(worker)
                            try Task.checkCancellation()
                            answer = .success(value)
                        } catch where Task.isCancelled && (priority == .opportunistic || priority == .manual) {
                            // A disconnect racing preemption or a power hold
                            // must not disable the worker.
                            answer = .failure(CancellationError())
                        } catch { answer = .failure(error) }
                        if self.finish(id, worker: worker) { continuation.resume(with: answer) }
                    }
                }, reject: { continuation.resume(throwing: CancellationError()) })
                pending.append(request)
                if priority != .opportunistic { preemptOpportunistic() }
                admit()
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
        try Task.checkCancellation()
        return result
    }

    private func admit() {
        guard !paused else { return }
        while active.count < capacity, !pending.isEmpty {
            let index = pending.firstIndex { $0.priority == .requested || $0.priority == .manual }
                ?? pending.firstIndex { $0.priority == .routine } ?? 0
            // At most one opportunistic job, only on an otherwise idle pool.
            guard pending[index].priority != .opportunistic || active.isEmpty else { return }
            let request = pending.remove(at: index)
            let slot = idle.popLast()
            slot?.expiry.cancel()
            let worker = slot?.worker ?? EngineWorker(quality: .utility, batch: batch)
            active[request.id] = Active(request: request, task: request.start(worker))
        }
    }

    private func cancel(_ id: UUID) {
        if let index = pending.firstIndex(where: { $0.id == id }) {
            pending.remove(at: index).reject()
        } else {
            active[id]?.retry = false
            active[id]?.task.cancel()
        }
    }

    /// A power hold can interrupt a comparison. Keep the original caller
    /// suspended and restart that unit from scratch once admission reopens.
    private func finish(_ id: UUID, worker: EngineWorker) -> Bool {
        guard let work = active.removeValue(forKey: id) else { return false }
        if !work.retire {
            // Admission and expiry run on the same actor. A canceled timer
            // must never remove a later reservation of this same worker.
            let expiry = Task { [weak self, weak worker, idleTimeout] in
                do { try await Task.sleep(for: idleTimeout) } catch { return }
                guard !Task.isCancelled, let worker else { return }
                self?.idle.removeAll { $0.worker === worker }
            }
            idle.append((worker, expiry))
        }
        if work.retry { pending.append(work.request) }
        admit()
        return !work.retry
    }
}
