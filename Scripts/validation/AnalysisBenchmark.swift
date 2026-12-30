import Foundation
import Darwin
@testable import TrainerCore

enum BenchmarkError: Error { case missing, failed, timeout }
func require<T>(_ value: T?) throws -> T {
    guard let value else { throw BenchmarkError.missing }
    return value
}

/// Synthetic, completed games only. Build with -D BULK_ANALYSIS for the new
/// queue API. Without it run against the two-sided queue on the main baseline.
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
            // Never print the requested host, configuration, or executable path.
            print("Benchmark failed", (error as? BenchmarkError) ?? .failed)
            exit(1)
        }
    }

    static func measure() async throws {
        let env = ProcessInfo.processInfo.environment
        let mode = try require(env["MEASURE_ANALYSIS"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        let libraryRun = ["A", "B", "C", "D"].contains(mode)
        let remote = env["BLUNDERSTUDY_SYNTHETIC_WORKER"] == "1"
        let connection = EngineConnection(preferences: defaults)
        let engine = connection.engine
        engine.workerCount = min(libraryRun ? 7 : 4, LocalEngine.workerLimit)
        engine.automatic = AnalysisProfile(.standard)
        defer {
            connection.disconnect()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let stockfish = URL(fileURLWithPath: try require(env["STOCKFISH_PATH"])).resolvingSymlinksInPath()
        if remote {
            guard libraryRun else { throw BenchmarkError.failed }
            guard let file = env["BLUNDERSTUDY_WORKER_CONFIG"], !file.isEmpty else {
                print("SKIP", mode, "no private worker configuration")
                return
            }
            // Use app validation, including the pinned engine and parity receipt.
            // Persistent choices only exist in this disposable defaults suite.
            connection.selectWorker(configuration: URL(fileURLWithPath: file))
            guard connection.availableWorker != nil else { throw BenchmarkError.failed }
            await connection.approve(stockfish, resolved: stockfish, remember: connection.persistentPlan)
            if connection.persistentPlan { await connection.usePersistentWorker() }
            else { await connection.useWorkerForThisLaunch() }
            guard engine.remoteScreening else { throw BenchmarkError.failed }
        } else {
            try await engine.connect(stockfish)
        }
        if libraryRun {
            try await measureLibrary(mode, engine: engine, defaults: defaults, root: root)
            return
        }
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

extension AnalysisBenchmark {
    // The first two players missed mate. The other short games share opening
    // searches on purpose. The long cohort varies both opening and middlegame.
    static let short = [
        "1.f3 e5 2.g4 Nc6 1/2-1/2",
        """
        [SetUp "1"]
        [FEN "r5k1/5ppp/8/8/8/1q6/4R3/4R1K1 w - - 0 1"]

        1.Ra2 Rxa2 0-1
        """
    ] + [
        ("e4 e5 Nf3", "Nc6 Nf6 d6 f5 Bc5 Qe7 Qf6 d5"),
        ("e4 c5 Nf3", "d6 Nc6 e6 g6 a6 Nf6 d5 b6"),
        ("e4 e6 d4", "d5 c5 b6 Nf6 Nc6 d6 g6 a6"),
        ("d4 d5 c4", "c6 e6 dxc4 Nf6 Nc6 c5 e5 Bf5"),
        ("c4 e5 Nc3", "Nc6 Nf6 d6 c6 Bb4 f5 g6 Bc5"),
        ("Nf3 d5 g3", "c6 c5 Nc6 Nf6 e6 Bf5 g6 e5")
    ].flatMap { prefix, replies in replies.split(separator: " ").map { "\(prefix) \($0) 1/2-1/2" } }

    static let longer = [
        "e4 c5 Nf3 d6 d4 cxd4 Nxd4 Nf6 Nc3 a6 Be3 e5 Nb3 Be6 f3 Be7 Qd2 O-O O-O-O Nbd7 g4 b5 g5 b4 Ne2 Nh5 Ng3 a5 1/2-1/2",
        "d4 d5 c4 e6 Nc3 Nf6 Bg5 Be7 e3 O-O Nf3 Nbd7 Rc1 c6 Bd3 dxc4 Bxc4 Nd5 Bxe7 Qxe7 O-O Nxc3 Rxc3 e5 Qc2 e4 1/2-1/2",
        "c4 e5 Nc3 Nf6 g3 d5 cxd5 Nxd5 Bg2 Nb6 Nf3 Nc6 O-O Be7 d3 O-O Be3 Be6 Rc1 f5 Na4 Nxa4 Qxa4 Bd5 Rfd1 Kh8 1/2-1/2"
    ]

    // Import Stockfish results from run B, using the ordinary validators and
    // checkpoints. Neither the old pool nor its search cache survives the run.
    static func seed(_ mode: String, items: [LibraryGame], library: Library, file: URL) throws {
        let records = try JSONDecoder().decode([String: GameAnalysis].self, from: Data(contentsOf: file))
        let jobs = try items.enumerated().compactMap { index, item -> GameAnalysis? in
            // C cycles through partial, untouched, player-only and complete.
            let kind = mode == "A" ? 2 : index % 4
            guard kind != 1 else { return nil }
            let source = try require(records[item.id])
            var job = GameAnalysis(item)
            for ply in item.game.moves.indices {
                if kind == 0 && ply >= 2 { break }
                if let own = source.results[ply] {
                    try job.record(own, at: ply, in: item)
                } else if kind != 2 {
                    try job.recordReply(require(source.reportMove(at: ply)), at: ply, in: item)
                }
            }
            return job
        }
        library.checkpoint(jobs)
        guard library.analyses.count == jobs.count else { throw BenchmarkError.failed }
    }

    static func measureLibrary(_ mode: String, engine: LocalEngine, defaults: UserDefaults, root: URL) async throws {
        let env = ProcessInfo.processInfo.environment
        let remoteSlots = engine.screeningWorker?.slots ?? 0
        let items = try (mode == "D" ? longer : short).enumerated().map { index, pgn in
            let game = try require(PGN.parse(Data(pgn.utf8)).games.first)
            return LibraryGame(game: game, side: index.isMultiple(of: 2) ? .black : .white,
                               imported: Date(timeIntervalSince1970: Double(100 - index)))
        }
        guard items.count == (mode == "D" ? 3 : 50) else { throw BenchmarkError.failed }
        let library = Library(preferences: defaults)
        await library.open(file: root.appendingPathComponent("Bench.sqlite"))
        let backfill = mode == "A" || mode == "C"
        if backfill {
            library.confirmImport(items, analyze: false)
            try seed(mode, items: items, library: library, file: URL(fileURLWithPath: require(env["ANALYSIS_SEED"])))
        }
        let previous = library.analyses
        let plies = items.reduce(0) { $0 + $1.game.moves.count }
        let saved = items.reduce(0) { count, item in
            count + item.game.moves.indices.count { previous[item.id]?.reportMove(at: $0) != nil }
        }
        let pool = AnalysisPool()
        defer { pool.stop() }
        var resources = Resources()
        resources.sample()
        let start = ContinuousClock.now
        func elapsed() -> Double {
            let delta = (ContinuousClock.now - start).components
            return Double(delta.seconds) + Double(delta.attoseconds) / 1e18
        }
        if backfill {
            #if BULK_ANALYSIS
            var request = Library.Backfill()
            for item in items {
                let job = library.analyses[item.id]
                request.add(item, job: job, missing: (job ?? GameAnalysis(item)).missing(in: item))
            }
            await library.queueMissingMoves(request)
            #else
            library.setAnalysis(.queued, for: items)
            #endif
        } else {
            library.confirmImport(items, analyze: true)
        }
        guard library.games.count == items.count, library.hasQueuedAnalysis else { throw BenchmarkError.failed }
        var firstMiss: Double?, firstPuzzle: Double?, playerDone: Double?, opponentDone: Double?
        var changes = -1, completed = -1, samples = 0, lastSample = 0.0, slotSeconds = 0.0
        var remoteSeconds = 0.0, lastLog = -15.0
        while true {
            guard remoteSlots == 0 || engine.remoteScreening, !library.temporary,
                  library.analysisProblem == nil, library.puzzleProblem == nil else {
                throw BenchmarkError.failed
            }
            let now = elapsed()
            guard now < 3600 else { throw BenchmarkError.timeout }
            if changes != library.analysisChangeNumber {
                let time = changes < 0 ? 0 : now
                changes = library.analysisChangeNumber
                if firstMiss == nil, library.analyses.values.contains(where: { job in
                    job.results.keys.contains { job.grade(at: $0) == .miss }
                }) { firstMiss = time }
                if firstPuzzle == nil, PersonalPuzzles(games: items, analyses: library.analyses,
                                                       practice: library.practice).ready > 0 { firstPuzzle = time }
                if playerDone == nil, items.allSatisfy({ library.analyses[$0.id]?.pending(in: $0).isEmpty == true }) {
                    playerDone = time
                }
                if opponentDone == nil, items.allSatisfy({ item in
                    item.game.moves.indices.allSatisfy { ply in
                        item.game.positions[ply].turn == item.side || library.analyses[item.id]?.reportMove(at: ply) != nil
                    }
                }) { opponentDone = time }
            }
            // Integrate reserved local slot time, including validation, cache waits and saves.
            let local = pool.running.keys.count { $0 < engine.workerCount }
            slotSeconds += (now - lastSample) * Double(local)
            remoteSeconds += (now - lastSample) * Double(pool.running.count - local)
            lastSample = now
            if now >= Double(samples) / 10 {
                resources.sample()
                samples += 1
            }
            if now - lastLog >= 15 {
                print("PROGRESS", mode, Int(now), "seconds", changes, "changes", pool.completions, "tasks")
                lastLog = now
            }
            if completed != pool.completions {
                completed = pool.completions
                await pool.update(library: library, engine: engine, hold: nil, puzzles: true, mixed: false,
                                  episodes: false, recheckWitnesses: false)
            }
            if pool.running.isEmpty && !library.hasQueuedAnalysis && changes == library.analysisChangeNumber { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let total = elapsed()
        resources.sample()
        for (index, item) in items.enumerated() {
            let job = try require(library.analyses[item.id])
            guard job.pendingAnalysis(in: item).isEmpty, job.state == .idle else { throw BenchmarkError.failed }
            for ply in item.game.moves.indices {
                let row = try require(job.reportMove(at: ply))
                if let old = previous[item.id]?.reportMove(at: ply) {
                    guard old.assessment == row.assessment, old.checked == row.checked, old.engine == row.engine
                    else { throw BenchmarkError.failed }
                }
                let s = try require(row.assessment.scores)
                print("PLY", index, ply, s.earlyBest, s.earlyPlayed, s.best, s.played, s.agreed,
                      row.assessment.grade?.rawValue ?? "-", job.grade(at: ply)?.rawValue ?? "-",
                      row.assessment.best, item.game.quality(at: ply, analysis: job)?.rawValue ?? "-")
            }
        }
        if mode == "B", let path = env["SAVE_ANALYSIS_SEED"] {
            try JSONEncoder().encode(library.analyses).write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
        if remoteSlots > 0 {
            print("PRIVATE", mode, "workers", remoteSlots, "slotFraction", remoteSeconds / total / Double(remoteSlots),
                  "returned", engine.workerReturned, "saved", engine.workerVerified)
            #if BULK_ANALYSIS
            print("PRIVATE_CACHE", mode, "cacheHits", await engine.remoteReviewCache.hits,
                  "cacheSearches", await engine.remoteReviewCache.searches)
            #endif
        }
        let moves = plies - saved
        print("BENCH", mode, "games", items.count, "workers", engine.workerCount, "new", moves, "reused", saved,
              "firstMiss", firstMiss ?? -1, "firstPuzzle", firstPuzzle ?? -1, "players", try require(playerDone),
              "opponents", try require(opponentDone), "seconds", total, "movesPerSecond", Double(moves) / total,
              "slotFraction", slotSeconds / total / Double(engine.workerCount),
              "cacheHits", await engine.reviewCache.hits, "cacheSearches", await engine.reviewCache.searches,
              "cpuSeconds", resources.cpuSeconds, "peakMiB", resources.peakMiB)
    }
}

// Approximate process + direct child CPU time and combined peak resident size.
// A child that exits between samples may be missed. RSS can count shared pages twice.
private struct Resources {
    private var ticks = [pid_t: UInt64]()
    private let secondsPerTick: Double = {
        var ratio = mach_timebase_info_data_t()
        mach_timebase_info(&ratio)
        return Double(ratio.numer) / Double(ratio.denom) / 1e9
    }()
    private(set) var cpuSeconds = 0.0
    private(set) var peakMiB = 0.0

    mutating func sample() {
        var children = [pid_t](repeating: 0, count: 128)
        let bytes = Int32(children.count * MemoryLayout<pid_t>.size)
        let count = proc_listchildpids(getpid(), &children, bytes)
        var memory: UInt64 = 0
        for pid in [getpid()] + children.prefix(max(0, Int(count))) {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { continue }
            let cpu = info.pti_total_user + info.pti_total_system
            let last = ticks[pid] ?? (pid == getpid() ? cpu : 0)
            if cpu > last { cpuSeconds += Double(cpu - last) * secondsPerTick }
            ticks[pid] = cpu
            memory += info.pti_resident_size
        }
        peakMiB = max(peakMiB, Double(memory) / 1_048_576)
    }
}
