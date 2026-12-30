import Foundation
import TrainerCore

enum BenchmarkError: Error { case missing, failed, timeout }
func require<T>(_ value: T?) throws -> T {
    guard let value else { throw BenchmarkError.missing }
    return value
}

/// A fixed batch of synthetic, completed games. Copy this file to an earlier
/// checkout to compare the same public APIs with the same engine.
@main @MainActor enum AnalysisBenchmark {
    static let games = [
        "1.e4 e5 2.Bc4 Nc6 3.Qh5 Nf6 4.Qxf7# 1-0",
        "1.e4 e5 2.Bc4 Nc6 3.Qh5 Nf6 4.Qe2 Nd4 5.Qd1 Nxe4 0-1",
        "1.e4 e5 2.Nf3 d6 3.Bc4 Bg4 4.Nc3 g6 5.Nxe5 Bxd1 6.Bxf7+ Ke7 7.Nd5# 1-0",
        "1.f3 e5 2.g4 Qh4# 0-1"
    ]

    // Ten opening pairs with five continuations each. Every score sheet
    // is distinct, with an equal number of games from either seat.
    static let importGames: [String] = [
        ("e4 e5", ["Nf3 Nc6 Bb5 a6", "Nf3 Nc6 Bc4 Bc5", "Nc3 Nf6 f4 d5", "f4 exf4 Nf3 g5", "Bc4 Nf6 d3 Nc6"]),
        ("e4 c5", ["Nf3 d6 d4 cxd4", "Nf3 Nc6 d4 cxd4", "c3 d5 exd5 Qxd5", "Nc3 Nc6 g3 g6", "d4 cxd4 c3 dxc3"]),
        ("e4 e6", ["d4 d5 e5 c5", "d4 d5 Nc3 Bb4", "d4 d5 Nd2 Nf6", "d4 d5 exd5 exd5", "Nf3 d5 Nc3 Nf6"]),
        ("e4 c6", ["d4 d5 e5 Bf5", "d4 d5 Nc3 dxe4", "d4 d5 exd5 cxd5", "Nc3 d5 Nf3 Bg4", "c4 d5 exd5 cxd5"]),
        ("d4 d5", ["c4 e6 Nc3 Nf6", "c4 c6 Nf3 Nf6", "c4 dxc4 Nf3 Nf6", "Nf3 Nf6 Bf4 e6", "Bf4 c5 e3 Nc6"]),
        ("d4 Nf6", ["c4 g6 Nc3 Bg7", "c4 e6 Nc3 Bb4", "c4 c5 d5 e6", "Nf3 g6 c4 Bg7", "Bg5 Ne4 Bf4 d5"]),
        ("c4 e5", ["Nc3 Nf6 Nf3 Nc6", "Nc3 Nc6 g3 g6", "g3 Nf6 Bg2 d5", "Nf3 e4 Nd4 Nc6", "e3 Nf6 d4 exd4"]),
        ("c4 c5", ["Nc3 Nc6 g3 g6", "Nc3 Nf6 Nf3 d5", "g3 g6 Bg2 Bg7", "Nf3 Nf6 d4 cxd4", "e3 Nc6 d4 cxd4"]),
        ("Nf3 d5", ["g3 Nf6 Bg2 e6", "d4 Nf6 c4 e6", "c4 d4 e3 Nc6", "b3 c5 Bb2 Nc6", "e3 Nf6 c4 e6"]),
        ("Nf3 Nf6", ["g3 g6 Bg2 Bg7", "d4 d5 c4 c6", "c4 e6 Nc3 d5", "b3 d5 Bb2 e6", "e3 d5 c4 c6"])
    ].flatMap { opening, lines in lines.map { "\(opening) \($0) 1/2-1/2" } }

    static func main() async {
        do { try await measure() }
        catch {
            print("Benchmark failed", error)
            exit(1)
        }
    }

    static func measure() async throws {
        let env = ProcessInfo.processInfo.environment
        let mode = try require(env["MEASURE_ANALYSIS"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        let engine = LocalEngine(preferences: defaults)
        engine.workerCount = min(4, LocalEngine.workerLimit)
        engine.automatic = AnalysisProfile(.standard)
        defer {
            engine.disconnect()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try await engine.connect(URL(fileURLWithPath: try require(env["STOCKFISH_PATH"])).resolvingSymlinksInPath())
        let batch = mode == "import50" ? importGames : games
        let items = try batch.enumerated().map { number, pgn in
            let game = try require(PGN.parse(Data(pgn.utf8)).games.first)
            return LibraryGame(game: game, side: number.isMultiple(of: 2) ? .black : .white,
                               imported: Date(timeIntervalSince1970: Double(100 - number)))
        }
        let library = Library(preferences: defaults)
        await library.open(file: root.appendingPathComponent("Bench.sqlite"))
        library.confirmImport(items, analyze: mode != "report")
        guard library.games.count == items.count else { throw BenchmarkError.failed }
        let clock = ContinuousClock()
        let start = clock.now
        func elapsed() -> Double {
            let duration = (clock.now - start).components
            return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        }
        if mode == "import50" {
            guard items.count == 50, items.allSatisfy({ $0.game.moves.count == 6 }) else { throw BenchmarkError.failed }
            let pool = AnalysisPool()
            defer { pool.stop() }
            var previous = -1
            while true {
                guard !library.temporary, library.analysisProblem == nil else { throw BenchmarkError.failed }
                guard elapsed() < 1_800 else { throw BenchmarkError.timeout }
                if previous != pool.completions {
                    previous = pool.completions
                    if items.allSatisfy({ library.analyses[$0.id]?.pending(in: $0).isEmpty == true }) { break }
                    await pool.update(library: library, engine: engine, hold: nil, puzzles: false, mixed: false,
                                      episodes: false, recheckWitnesses: false)
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            let seconds = elapsed()
            var players = 0, opponents = 0
            for (number, item) in items.enumerated() {
                let job = try require(library.analyses[item.id])
                for ply in item.game.moves.indices {
                    if item.game.positions[ply].turn == item.side {
                        let row = try require(job.results[ply])
                        players += 1
                        print("PLAYER", number, ply, job.grade(at: ply)?.rawValue ?? "?", row.assessment.best)
                    } else if job.reportMove(at: ply) != nil {
                        opponents += 1
                    }
                }
            }
            guard players == 150 else { throw BenchmarkError.failed }
            print("BENCH", mode, "workers", engine.workerCount, "players", players, "opponents", opponents,
                  "allPlayerMoves", seconds)
            return
        }
        var draft: Double?, miss: Double?, personal: Double?
        var complete = false
        let work = Task { @MainActor in
            defer { complete = true }
            if mode == "report" {
                for item in items {
                    try await library.buildReport(for: item, using: engine, onVerifying: {
                        if draft == nil { draft = elapsed() }
                    }) { _, _ in }
                }
            } else {
                guard mode == "queue" else { throw BenchmarkError.failed }
                let pool = AnalysisPool()
                defer { pool.stop() }
                var previous = -1
                while library.hasQueuedAnalysis {
                    guard library.analysisProblem == nil else { throw BenchmarkError.failed }
                    guard elapsed() < 300 else { throw BenchmarkError.timeout }
                    if previous != pool.completions {
                        previous = pool.completions
                        await pool.update(library: library, engine: engine, hold: nil, puzzles: false, mixed: false,
                                          episodes: false, recheckWitnesses: false)
                    }
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
        }
        defer { work.cancel() }
        while !complete {
            for item in items where personal == nil {
                guard let job = library.analyses[item.id] else { continue }
                if miss == nil, item.game.moves.indices.contains(where: { job.grade(at: $0) == .miss }) {
                    miss = elapsed()
                }
                if job.results.keys.contains(where: { job.grade(at: $0) == .miss }) { personal = elapsed() }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await work.value
        let total = elapsed()
        guard !library.temporary, library.analysisProblem == nil else { throw BenchmarkError.failed }
        var count = 0
        for (number, item) in items.enumerated() {
            let job = try require(library.analyses[item.id])
            for ply in item.game.moves.indices {
                guard let row = job.reportMove(at: ply) else {
                    guard mode == "queue", item.game.positions[ply].turn != item.side else { throw BenchmarkError.failed }
                    continue
                }
                count += 1
                print("VERDICT", number, ply, job.grade(at: ply)?.rawValue ?? "?", row.assessment.best,
                      item.game.quality(at: ply, analysis: job)?.rawValue ?? "?")
            }
        }
        print("BENCH", mode, "workers", engine.workerCount, "moves", count, "draft", draft ?? -1,
              "firstMiss", miss ?? -1, "firstPersonal", personal ?? -1, "total", total)
    }
}
