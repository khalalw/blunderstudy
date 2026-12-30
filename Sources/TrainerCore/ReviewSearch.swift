import Foundation

/// One cache per local engine connection. Store individual validated searches,
/// never a game's interpretation of the result, the next move or a practice grade.
actor ReviewSearchCache {
    struct Key: Hashable, Sendable {
        let position: String  // initial FEN and complete UCI move prefix
        let profile: AnalysisProfile
        let nodes: Int
        let allowed: [String]
    }

    private var lines = [Key: SearchLine]()
    private var order = [Key]()
    private var next = 0
    private let capacity: Int
    private var pending = [Key: [UUID: CheckedContinuation<Void, Never>]]()
    private(set) var hits = 0
    private(set) var searches = 0

    init(capacity: Int = 4096) { self.capacity = max(1, capacity) }

    func line(for key: Key, on board: Position,
              run: @Sendable () async throws -> SearchLine) async throws -> SearchLine {
        // The owner keeps its own worker and cancellation handler. If it exits
        // early, a waiting caller can retry on its own still-valid session.
        while pending[key] != nil {
            try Task.checkCancellation()
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                    guard pending[key] != nil, !Task.isCancelled else { return waiter.resume() }
                    pending[key]?[id] = waiter
                }
            } onCancel: {
                Task { await self.cancel(key, id: id) }
            }
        }
        try Task.checkCancellation()
        if let saved = lines[key] {
            hits += 1
            return saved
        }
        pending[key] = [:]
        defer {
            if let waiters = pending.removeValue(forKey: key) {
                for waiter in waiters.values { waiter.resume() }
            }
        }
        searches += 1
        let result = try await run().checked(in: board)
        try Task.checkCancellation()
        guard key.allowed.isEmpty || key.allowed.contains(result.root) else { throw EngineProbe.Failure.invalidResponse }
        if order.count == capacity {
            lines[order[next]] = nil
            order[next] = key
            next = (next + 1) % capacity
        } else {
            order.append(key)
        }
        lines[key] = result
        return result
    }

    private func cancel(_ key: Key, id: UUID) {
        pending[key]?.removeValue(forKey: id)?.resume()
    }
}

/// Optional reuse is confined to automatic local game analysis and reports.
/// Manual checks, puzzle verification, practice and private workers pass no cache.
struct ReviewSearch: Sendable {
    let session: UCISession
    let position: String
    let board: Position?
    let profile: AnalysisProfile
    let cache: ReviewSearchCache?

    func search(nodes: Int, only move: String? = nil, among moves: [String] = []) async throws -> SearchLine {
        guard let cache, let board, session.batch == nil else {
            return try await session.search(position, nodes: nodes, only: move, among: moves)
        }
        let key = ReviewSearchCache.Key(position: position, profile: profile, nodes: nodes,
                                        allowed: move.map { [$0] } ?? moves)
        return try await cache.line(for: key, on: board) {
            try await session.search(position, nodes: nodes, only: move, among: moves)
        }
    }
}
