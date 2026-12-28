#if os(macOS)
import CryptoKit
import Foundation

/// Inputs end immediately before the player's turn. Neither the game result
/// nor any subsequent moves or practice records enter the cache key.
struct MurphyPosition {
    let item: LibraryGame
    let ratings: MurphyRatings

    init?(_ item: LibraryGame) {
        guard !item.isSparring, !item.hasProgramTag, item.game.lichess?.humanPlayers != false,
              ["1-0", "0-1", "1/2-1/2"].contains(item.game.tags["Result"]),
              Self.blitzOrRapid(item.game),
              let ratings = MurphyRatings(item) else { return nil }
        self.item = item
        self.ratings = ratings
    }

    private static func blitzOrRapid(_ game: Game) -> Bool {
        guard !game.id.hasPrefix("chesscom-daily-") else { return false }
        if let speed = game.speed { return speed == "blitz" || speed == "rapid" }
        // Without a recorded speed, use Murphy v1.0's combined clock range.
        guard let clock = TimeUse.controlSeconds(game) else { return false }
        return (180..<1500).contains(clock.base + 40 * clock.increment)
    }

    func eligible(_ ply: Int) -> Bool {
        let game = item.game
        return ply >= 10 && game.moves.indices.contains(ply) &&
            game.positions[ply].turn == item.side && game.positions[ply].legalMoves.count > 1
    }

    func key(at ply: Int, engine: String) -> String {
        let game = item.game
        let inputs = ["murphy-v1/sf19/1t/1MiB/5000/clear/95%/8", Murphy1.sha256, engine,
                      MaiaModel.sha256, MaiaInput.encoderVersion, String(ratings.mover), String(ratings.opponent),
                      game.positions[0].fen, game.moves.prefix(ply).map(\.uci).joined(separator: " ")]
        return Data(SHA256.hash(data: Data(inputs.joined(separator: "\n").utf8))).base64EncodedString()
    }
}

/// A separate SQLite file. Hold no database lock across an inference or a
/// search. A missing, damaged or unwritable cache cannot affect the library.
struct MurphyCache {
    static func location(for library: URL) -> URL {
        library.deletingPathExtension().appendingPathExtension("murphy.sqlite")
    }

    struct Score: Codable {
        let date: Date
        let before: Double
        let forecast: Double?  // Cache the out-of-range screen as well.

        var valid: Bool {
            guard (0...100).contains(before) else { return false }
            if let forecast { return (10...90).contains(before) && (0...1).contains(forecast) }
            return !(10...90).contains(before)
        }
    }

    let file: URL
    private(set) var scores = [String: Score]()

    init(file: URL) throws {
        self.file = file
        try Connection.transaction(path: file.path) { db in
            let id = try db.number("PRAGMA application_id")
            if id == 0, try db.number("SELECT count(*) FROM sqlite_master") == 0 {
                try db.run("PRAGMA application_id = 0x4D555231") // MUR1
                try db.run("CREATE TABLE forecasts (key TEXT PRIMARY KEY, record BLOB NOT NULL)")
                try db.run("CREATE TABLE answers (key TEXT PRIMARY KEY, record BLOB NOT NULL)")
                try db.run("CREATE TABLE retries (key TEXT PRIMARY KEY, record BLOB NOT NULL)")
            } else if id != 0x4D555231 { throw Murphy1.PredictionError.unsupportedFormat }
            let decoder = JSONDecoder()
            try db.records("SELECT key, record FROM forecasts") { key, bytes in
                try Task.checkCancellation()
                if let score = try? decoder.decode(Score.self, from: bytes), score.valid { scores[key] = score }
            }
        }
    }

    mutating func save(_ score: Score, for key: String) throws {
        guard score.valid else { throw Murphy1.PredictionError.invalidScore }
        try Connection.transaction(path: file.path) { db in
            try Task.checkCancellation()
            try db.run("INSERT OR REPLACE INTO forecasts VALUES (?,?)", key: key, data: JSONEncoder().encode(score))
        }
        scores[key] = score
    }
}

enum MurphyWatch {
    struct Stats {
        var scored = 0
        var skipped = 0
        var reused = 0
        private(set) var failed = Set<String>()
        private var consecutiveFailures = 0
        var stopped: Bool { consecutiveFailures >= 3 }

        // Only fresh evaluations count. Cache hits and repeated positions
        // neither reset the streak nor retry a failed input during this pass.
        mutating func evaluate<T>(_ key: String, _ body: () async throws -> T) async throws -> T? {
            try Task.checkCancellation()
            guard !stopped, !failed.contains(key) else { return nil }
            do {
                let result = try await body()
                try Task.checkCancellation()
                consecutiveFailures = 0
                return result
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                if let failure = error as? EngineProbe.Failure, failure == .invalidFile || failure == .wrongEngine {
                    throw error
                }
                failed.insert(key)
                consecutiveFailures += 1
                return nil
            }
        }
    }

    @discardableResult
    static func run(games: [LibraryGame], engine: MurphyEngine, model: URL = MaiaModel.location,
                    file: URL, practice: Practice = Practice(), analyses: [String: GameAnalysis] = [:],
                    scan: Bool = true,
                    observed: @MainActor @Sendable ([String: Set<Int>]) -> Void = { _ in }) async throws -> Stats {
        try Task.checkCancellation()
        let predictor = try MurphyPredictor(engine: engine, model: model)
        var cache = try MurphyCache(file: file)
        var stats = Stats()
        if !cache.scores.isEmpty {
            let index = games.indexed
            let submissions = try MurphySubmission.recorded(in: practice, games: index)
            var plies = [String: Set<Int>]()
            for answer in submissions {
                if case let .game(id, ply) = answer.exercise { plies[id, default: []].insert(ply) }
            }
            await observed(plies)
            try await cache.observe(submissions, games: index, practice: practice, analyses: analyses,
                                    engine: engine, stats: &stats)
        }
        guard !stats.stopped, scan || cache.scores.isEmpty else { return stats }
        for item in games {
            try Task.checkCancellation()
            guard let position = MurphyPosition(item) else { continue }
            let game = item.game
            var line = try LabLine(start: game.positions[0])
            for ply in game.moves.indices where position.eligible(ply) {
                try Task.checkCancellation()
                let key = position.key(at: ply, engine: engine.digest)
                if cache.scores[key] != nil {
                    stats.reused += 1
                    continue
                }
                guard line.advance(to: ply, in: game.moves), line.ended == nil else { break }
                let score = try await stats.evaluate(key) {
                    let best = try await engine.search(line)
                    let forecast = (10...90).contains(best.winPercent)
                        ? try await predictor.predict(line, ratings: position.ratings, best: best).forecast : nil
                    return MurphyCache.Score(date: .now, before: best.winPercent, forecast: forecast)
                }
                if stats.stopped { return stats }
                guard let score else { continue }
                try cache.save(score, for: key)
                if score.forecast == nil { stats.skipped += 1 } else { stats.scored += 1 }
            }
        }
        return stats
    }
}
#endif
