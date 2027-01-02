#if os(macOS)
import CryptoKit
import Foundation

/// Inputs end immediately before the player's turn. Neither the game result
/// nor any subsequent moves or practice records enter the cache key.
struct MurphyPosition {
    let item: LibraryGame
    let ratings: MurphyRatings

    init?(_ item: LibraryGame) {
        guard item.automaticPractice, !item.isSparring, !item.hasProgramTag, item.game.lichess?.humanPlayers != false,
              ["1-0", "0-1", "1/2-1/2"].contains(item.game.tags["Result"]),
              Self.blitzOrRapid(item.game),
              let ratings = MurphyRatings(item) else { return nil }
        self.item = item
        self.ratings = ratings
    }

    private static func blitzOrRapid(_ game: Game) -> Bool {
        guard !game.id.hasPrefix("chesscom-daily-") else { return false }
        if let speed = game.speed { return speed == "blitz" || speed == "rapid" }
        // Without a recorded speed, use Murphy's combined clock range.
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
        let inputs = ["murphy-v2/sf19/1t/1MiB/5000/clear/95%/8", engine,
                      MurphyFast.sha256, MurphyFast.treesSHA256, MurphyFast.calibrationSHA256,
                      MaiaModel.sha256, MaiaInput.encoderVersion, String(ratings.mover), String(ratings.opponent),
                      game.positions[0].fen, game.moves.prefix(ply).map(\.uci).joined(separator: " ")]
        return Data(SHA256.hash(data: Data(inputs.joined(separator: "\n").utf8))).base64EncodedString()
    }
}

/// A separate SQLite file. Hold no database lock across an inference or a
/// search. A missing, damaged or unwritable cache cannot affect the library.
struct MurphyCache {
    // Keep the existing file identity. The original forecasts, answers and
    // retries are an archive. Only the local report reads the old answers.
    static let applicationID = 0x4D555231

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
                try db.run("PRAGMA application_id = \(Self.applicationID)")
            } else if id != Self.applicationID { throw MurphyTrees.PredictionError.unsupportedFormat }
            for table in ["forecasts2", "picks2", "answers2"] {
                try db.run("CREATE TABLE IF NOT EXISTS \(table) (key TEXT PRIMARY KEY, record BLOB NOT NULL)")
            }
            let decoder = JSONDecoder()
            try db.records("SELECT key, record FROM forecasts2") { key, bytes in
                try Task.checkCancellation()
                if let score = try? decoder.decode(Score.self, from: bytes), score.valid { scores[key] = score }
            }
        }
    }

    mutating func save(_ score: Score, for key: String) throws {
        guard score.valid else { throw MurphyTrees.PredictionError.invalidScore }
        try Connection.transaction(path: file.path) { db in
            try Task.checkCancellation()
            try db.run("INSERT OR REPLACE INTO forecasts2 VALUES (?,?)", key: key, data: JSONEncoder().encode(score))
        }
        scores[key] = score
    }
}

enum MurphyScoring {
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
                    fastModel: URL = MurphyFast.location, file: URL, practice: Practice = Practice(), analyses: [String: GameAnalysis] = [:],
                    scan: Bool = true,
                    publish: @MainActor @Sendable ([Exercise: MurphyForecast]) -> Void = { _ in },
                    observed: @MainActor @Sendable ([String: Set<Int>]) -> Void = { _ in }) async throws -> Stats {
        try Task.checkCancellation()
        let predictor = try MurphyPredictor(engine: engine, model: model, fastModel: fastModel)
        var cache = try MurphyCache(file: file)
        var stats = Stats()
        // Publish warm hits before starting a potentially long scan of new
        // games. Keep only missing plies, and recheck transpositions below.
        var pending = [(MurphyPosition, [Int])]()
        if scan || cache.scores.isEmpty {
            var warm = [Exercise: MurphyForecast]()
            for item in games {
                try Task.checkCancellation()
                guard let position = MurphyPosition(item) else { continue }
                var missing = [Int]()
                for ply in item.game.moves.indices where position.eligible(ply) {
                    try Task.checkCancellation()
                    guard !cache.scores.isEmpty else { missing.append(ply); continue }
                    let key = position.key(at: ply, engine: engine.digest)
                    guard let score = cache.scores[key] else { missing.append(ply); continue }
                    stats.reused += 1
                    if let risk = score.forecast {
                        warm[.game(item.id, ply)] = MurphyForecast(key: key, probability: risk)
                    }
                }
                if !missing.isEmpty { pending.append((position, missing)) }
            }
            await publish(warm)
        }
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
        guard !stats.stopped else { return stats }
        for (position, plies) in pending {
            try Task.checkCancellation()
            let game = position.item.game
            var line = try LabLine(start: game.positions[0])
            for ply in plies {
                try Task.checkCancellation()
                let key = position.key(at: ply, engine: engine.digest)
                let score: MurphyCache.Score
                if let saved = cache.scores[key] {
                    stats.reused += 1
                    score = saved
                } else {
                    guard line.advance(to: ply, in: game.moves), line.ended == nil else { break }
                    let result = try await stats.evaluate(key) {
                        let best = try await engine.search(line)
                        let forecast = (10...90).contains(best.winPercent)
                            ? try await predictor.predict(line, ratings: position.ratings, best: best).forecast : nil
                        return MurphyCache.Score(date: .now, before: best.winPercent, forecast: forecast)
                    }
                    if stats.stopped { return stats }
                    guard let result else { continue }
                    try cache.save(result, for: key)
                    score = result
                    if score.forecast == nil { stats.skipped += 1 } else { stats.scored += 1 }
                }
                if let risk = score.forecast {
                    await publish([.game(position.item.id, ply): MurphyForecast(key: key, probability: risk)])
                }
            }
        }
        return stats
    }
}
#endif
