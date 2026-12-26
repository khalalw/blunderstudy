#if os(macOS)
import CryptoKit
import Foundation

/// A disposable policy cache. Nothing here belongs to the library, a
/// practice slot or its grade. Rebuild invalid entries from the pinned model.
struct MaiaScoreCache: Sendable {
    let file: URL
    private var rows = [String: MaiaScore]()
    private var dirty = false

    init(file: URL = AppPaths.caches.appendingPathComponent("MaiaRanks.json")) {
        self.file = file
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode([String: MaiaScore].self, from: data) {
            rows = decoded
        }
    }

    private func key(_ query: MaiaMistake) -> String {
        let moment = query.moment
        let start = max(0, moment.ply - 7)
        let game = moment.item.game
        let history = game.moves[start..<moment.ply].map(\.uci).joined(separator: " ")
        let inputs = ["v2", MaiaModel.sha256, MaiaInput.encoderVersion, game.positions[start].fen, history,
                      String(query.level), query.best]
        return Data(SHA256.hash(data: Data(inputs.joined(separator: "\n").utf8))).base64EncodedString()
    }

    func lookup(_ query: MaiaMistake) -> MaiaScore? {
        guard let score = rows[key(query)], score.best == query.best else { return nil }
        let board = query.moment.position
        let count = board.legalMoves.count
        guard count > 0, board.parse(score.first) != nil, (score.rank == 1) == (score.first == score.best),
              score.rank.map({ (1...min(20, count)).contains($0) }) ?? (count > 20) else { return nil }
        return score
    }

    mutating func insert(_ score: MaiaScore, for query: MaiaMistake) {
        rows[key(query)] = score
        dirty = true
    }

    mutating func flush() {
        guard dirty, let data = try? JSONEncoder().encode(rows) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: file, options: .atomic)) != nil { dirty = false }
    }

    static func collect(cache: Self?, games: [LibraryGame], analyses: [String: GameAnalysis],
                        publish: @MainActor @Sendable ([Exercise: MaiaScore]) -> Void) async -> Self {
        var cache = cache ?? Self()
        await cache.collect(MaiaMistake.confirmed(in: games, analyses: analyses),
                            ranker: MaiaRanker(), publish: publish)
        return cache
    }

    mutating func collect(_ queries: [MaiaMistake], ranker: MaiaRanker,
                          publish: @MainActor @Sendable ([Exercise: MaiaScore]) -> Void) async {
        var scores = [Exercise: MaiaScore]()
        // Warm starts should not wait for a model load or for a newly
        // imported game. Flush periodically so a quit loses little work.
        let pending = queries.filter { query in
            guard !Task.isCancelled, let score = lookup(query) else { return true }
            scores[query.moment.id] = score
            return false
        }
        guard !Task.isCancelled else { return }
        await publish(scores)
        var failures = 0
        var skipped = Set<String>()
        for (index, query) in pending.enumerated() {
            do {
                try Task.checkCancellation()
                if !skipped.isEmpty && skipped.contains(key(query)) { continue }
                let score = try await query.score(using: ranker)
                try Task.checkCancellation()
                failures = 0
                scores[query.moment.id] = score
                insert(score, for: query)
                if (index + 1).isMultiple(of: 32) {
                    flush()
                    await publish(scores)
                }
            } catch is CancellationError {
                break
            } catch {
                // Skip this position for this pass only and bound retries
                // if the model becomes unavailable.
                skipped.insert(key(query))
                failures += 1
                if failures == 3 { break }
            }
        }
        await ranker.stop()
        flush()
        if !pending.isEmpty && !Task.isCancelled { await publish(scores) }
    }
}

extension Library {
    public func clearMaiaRanks() { maiaScores = [:] }

    @discardableResult
    public func refreshMaiaRanks() async -> Bool {
        guard ready, !temporary, !Task.isCancelled else { return false }
        let available = await MaiaOpponent.verifiedInstallation()
        guard !Task.isCancelled else { return false }
        guard available else { clearMaiaRanks(); return false }
        let revision = maiaRevision
        maiaCache = await MaiaScoreCache.collect(cache: maiaCache, games: games, analyses: analyses) { scores in
            if !Task.isCancelled, self.maiaRevision == revision { self.maiaScores = scores }
        }
        return true
    }
}
#endif
