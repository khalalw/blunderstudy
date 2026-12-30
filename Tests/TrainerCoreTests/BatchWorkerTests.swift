#if os(macOS) && DEBUG
import CryptoKit
import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct BatchWorkerTests {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let stub = BatchWorker(testExecutable: URL(fileURLWithPath: "/usr/bin/false"),
                                   arguments: [], name: "Stockfish 19", digest: String(repeating: "0", count: 64))

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func reportsAndMoveChecksMatchStockfishOverLocalPipes() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game(side: .black)
        library.confirmImport([item])
        let engine = try await connected()
        defer { engine.disconnect() }
        engine.workerCount = 1
        let batch = try worker(engine)
        engine.useBatchWorker(batch, plan: plan())

        // A temporary library must stay local even with a working private pool.
        let local = Library()
        local.useTemporaryLibrary()
        local.confirmImport([item])
        var expected = [Int: Double]()
        try await local.buildReport(for: item, using: engine, onVerifying: {}) { expected[$0] = $1 }
        let baseline = try #require(local.analyses[item.id])
        #expect(engine.workerReturned == 0 && engine.workerVerified == 0)
        #expect(await engine.remoteReviewCache.searches == 0)

        // Stop at the phase boundary to prove the private pool ran drafts.
        var preview = [Int: Double]()
        let draft = Task {
            try await library.buildReport(for: item, using: engine, onVerifying: {
                withUnsafeCurrentTask { $0?.cancel() }
            }) { preview[$0] = $1 }
        }
        await #expect(throws: CancellationError.self) { try await draft.value }
        #expect(preview == expected && preview.count == 5)
        #expect(await engine.remoteReviewCache.searches > 0)
        #expect(library.reportingGames.isEmpty && library.analyses[item.id] == nil)
        #expect(engine.remoteScreening && engine.workerReturned == 0)

        // 2.g4 is the opponent's miss. 2...Qh4# is the player's move.
        for ply in [2, 3] {
            try await library.checkMove(ply, in: item, using: engine)
            let check = try #require(library.analyses[item.id]?.reportMove(at: ply))
            #expect(check.engine.hasPrefix(batch.provenance))
            #expect(check.assessment == baseline.reportMove(at: ply)?.assessment)
        }
        let miss = try #require(library.analyses[item.id]?.reportMove(at: 2))
        #expect(miss.assessment.grade == .miss && miss.engine.hasSuffix("verified locally"))
        #expect(engine.workerVerified == 2)
        try await library.buildReport(for: item, using: engine)
        let report = try #require(library.analyses[item.id])
        #expect(engine.workerVerified > 2 && engine.workerVerified == engine.workerReturned)
        #expect(Set(report.results.keys) == [1, 3] && report.earlier == nil)
        for ply in item.game.moves.indices {
            #expect(report.reportMove(at: ply)?.assessment == baseline.reportMove(at: ply)?.assessment)
        }

        let hits = await engine.remoteReviewCache.hits
        let searches = await engine.remoteReviewCache.searches
        let localHits = await engine.reviewCache.hits
        let saved = engine.workerVerified
        for ply in [2, 3] {
            try await library.checkMove(ply, in: item, using: engine)
            let job = try #require(library.analyses[item.id])
            #expect(job.reportMove(at: ply)?.engine.hasPrefix(batch.provenance) == true)
            #expect(job.earlier?[ply]?.count == 1)
        }
        #expect(engine.workerVerified == saved + 2)
        #expect(await engine.remoteReviewCache.hits == hits)
        #expect(await engine.remoteReviewCache.searches == searches)
        #expect(await engine.reviewCache.hits == localHits)
        #expect(engine.localRunning == 0 && engine.workerRunning == 0)
    }

    private func simulatedWorker(waitForQuit: Bool = false) async throws -> (LocalEngine, BatchWorker, URL) {
        let file = dir.appendingPathComponent("simulator")
        // On the first search, either disconnect or wait for cancellation.
        // Only record that a request arrived, never its contents.
        let script = """
        #!/bin/sh
        if [ "$1" = remote ]; then
            echo 'blunderstudy-worker-v1 \(stub.digest) \(BatchWorker.network) \(stub.name)'
            IFS= read -r line || exit 1
            case "$line" in *'"search"'*) echo x >> "$0.received" ;; esac
            if [ "$2" = wait ]; then IFS= read -r line; fi
            exit 1
        fi
        while IFS= read -r line; do
            case "$line" in
                uci) echo 'id name Stockfish 19'
                     echo 'option name UCI_ShowWDL type check default false'
                     echo uciok ;;
                isready) echo readyok ;;
                position*" moves e2e4") best=d7d5 ;;
                position*) best=d2d4 ;;
                go*) root=$best
                     case "$line" in *searchmoves*) set -- ${line#*searchmoves }; root=$1 ;; esac
                     echo "info depth 12 score cp 0 wdl 0 1000 0 pv $root"
                     echo "bestmove $root" ;;
                quit) exit 0 ;;
            esac
        done
        """
        try Data(script.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        let engine = LocalEngine(preferences: try #require(UserDefaults(suiteName: UUID().uuidString)))
        try await engine.connect(file)
        let batch = BatchWorker(testExecutable: file, arguments: waitForQuit ? ["remote", "wait"] : ["remote"],
                                name: stub.name, digest: stub.digest)
        engine.workerCount = 1
        return (engine, batch, file.appendingPathExtension("received"))
    }

    @Test func privateGamesAndInterruptedRequestsKeepLocalEvidence() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let (engine, batch, marker) = try await simulatedWorker()
        defer { engine.disconnect() }
        engine.useBatchWorker(batch, plan: plan())

        func example(localOnly: Bool) throws -> LibraryGame {
            let raw = "[BlunderstudyLocalOnly \"\(localOnly ? "yes" : "no")\"]\n\n1.e4 e5 1-0"
            return LibraryGame(game: try #require(PGN.parse(Data(raw.utf8)).games.first), side: .white, imported: .now)
        }
        let item = try example(localOnly: false)
        let restricted = try example(localOnly: true)
        let temporary = Library()
        temporary.useTemporaryLibrary()
        for (target, game) in [(library, restricted), (temporary, item)] {
            target.confirmImport([game])
            try await target.buildReport(for: game, using: engine, onVerifying: {}) { _, _ in }
            try await target.checkMove(1, in: game, using: engine)
            #expect(engine.remoteScreening && !FileManager.default.fileExists(atPath: marker.path))
            #expect(target.analyses[game.id]?.reportMove(at: 1)?.engine == engine.name)
        }

        library.confirmImport([item])
        try await library.checkMove(0, in: item, using: engine)
        let first = try #require(library.analyses[item.id]?.results[0])
        #expect(!engine.remoteScreening && first.engine == engine.name)
        engine.useBatchWorker(batch, plan: plan())
        try await library.buildReport(for: item, using: engine)
        let job = try #require(library.analyses[item.id])
        #expect(!engine.remoteScreening && job.reportMove(at: 1)?.engine == engine.name)
        #expect(job.earlier == nil && job.results[0]?.checked == first.checked)
        #expect(library.reportingGames.isEmpty && library.analysisProblem == nil)
        engine.useBatchWorker(batch, plan: plan())
        try await library.checkMove(1, in: item, using: engine)
        #expect(!engine.remoteScreening && engine.workerVerified == 0)
        #expect(library.analyses[item.id]?.earlier?[1]?.count == 1)
        #expect(try String(contentsOf: marker, encoding: .utf8) == "x\nx\nx\n")
    }

    private func wait(until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(ready())
    }

    @Test(arguments: [false, true])
    func lowPowerRechecksOnTheMacUnlessCancelled(cancel: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let (engine, batch, marker) = try await simulatedWorker(waitForQuit: true)
        defer { engine.disconnect() }
        let game = try #require(PGN.parse(Data("1.e4 e5 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        library.confirmImport([item])
        try await library.checkMove(1, in: item, using: engine)
        let original = try #require(library.analyses[item.id]?.reportMove(at: 1))
        engine.useBatchWorker(batch, plan: plan())

        let check = Task { try await library.checkMove(1, in: item, using: engine) }
        defer { check.cancel() }
        try await wait { FileManager.default.fileExists(atPath: marker.path) }
        try #require(engine.workerRunning == 1)
        engine.updatePool(hold: .lowPower, reduced: false)
        if cancel { check.cancel() }
        try await wait { library.reportingGames.isEmpty }
        if cancel {
            await #expect(throws: CancellationError.self) { try await check.value }
            #expect(library.analyses[item.id]?.reportMove(at: 1)?.checked == original.checked)
            #expect(library.analyses[item.id]?.earlier == nil)
        } else {
            try await check.value
            #expect(library.analyses[item.id]?.reportMove(at: 1)?.engine == engine.name)
            #expect(library.analyses[item.id]?.earlier?[1]?.map(\.checked) == [original.checked])
        }
        #expect(engine.workerHold == .lowPower && engine.remoteScreening && engine.workerNotice == nil)
        #expect(engine.workerRunning == 0 && engine.workerReturned == 0 && engine.workerVerified == 0)
        #expect(try String(contentsOf: marker, encoding: .utf8) == "x\n")
    }

    @Test func lowPowerReleasesQueuedMoveButResumesReport() async throws {
        let pool = AnalysisWorkers(limit: 1, batch: stub)
        var starts = 0
        let report = Task {
            try await pool.run(.requested) { _ in
                starts += 1
                if starts == 1 { try await Task.sleep(for: .seconds(10)) }
            }
        }
        defer { report.cancel() }
        try await wait { starts == 1 }
        let move = Task {
            try await pool.run(.manual) { _ in Issue.record("Admitted a paused move") }
        }
        defer { move.cancel() }
        try await wait { pool.waitingCount == 1 }
        pool.update(hold: .lowPower, reduced: false)
        try #require(pool.waitingCount == 0)
        await #expect(throws: CancellationError.self) { try await move.value }
        try await wait { pool.waitingCount == 1 }
        pool.update(hold: nil, reduced: false)
        try await report.value
        #expect(starts == 2 && pool.waitingCount == 0)
    }

    @Test func coldPoolBoundsSSHHandshakesAndCancelsWaiters() async throws {
        let starts = BatchHandshakes()
        let first = (0..<8).map { _ in
            Task { try await starts.run { try await Task.sleep(for: .seconds(10)) } }
        }
        defer { for task in first { task.cancel() } }
        let deadline = ContinuousClock.now + .seconds(3)
        while await starts.opening < 8, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await starts.opening == 8)
        let queued = (0..<16).map { _ in Task { try await starts.run { 42 } } }
        defer { for task in queued { task.cancel() } }
        while await starts.waitingCount < 16, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await starts.waitingCount == 16)
        queued[0].cancel()
        await #expect(throws: CancellationError.self) { try await queued[0].value }
        #expect(await starts.waitingCount == 15)
        first[0].cancel()
        for next in queued.dropFirst() { #expect(try await next.value == 42) }
        #expect(await starts.waitingCount == 0)
    }

    private func game(_ site: String = "Example", side: BoardPerspective = .white) throws -> LibraryGame {
        let bytes = Data("""
        [Event "Synthetic"]
        [Site "\(site)"]
        [Result "0-1"]

        1.f3 e5 2.g4 Qh4# 0-1
        """.utf8)
        return LibraryGame(game: try #require(PGN.parse(bytes).games.first), side: side, imported: .now)
    }

    private func plan(_ seconds: Double = 3600, budget: Int = 13, consent: Bool = true) -> BatchPlan {
        let start = Date.now
        return BatchPlan(startedAt: start, stopAt: start.addingTimeInterval(seconds), hourlyUSDMills: 125,
                         budgetUSDCents: budget, allowCompletedGames: consent)
    }

    private func finishedSparring(localOnly: Bool = false) throws -> LibraryGame {
        let start = Position()
        let line = try LabLine(start: start, moves: [#require(start.parse("e4"))])
        let now = Date.now
        return try LibraryGame.sparring(line: line, plies: 1, side: .white, opponent: "Maia", level: 1500,
                                       coached: false, assisted: false, ending: .resigned, id: UUID(),
                                       started: now.addingTimeInterval(-10), finished: now, localOnly: localOnly)
    }

    @Test func completedSparringUsesItsOwnPoolAndNormalWorkerConsent() throws {
        let item = try finishedSparring()
        let file = try game()
        #expect(item.sourceCategory == "Sparring")
        #expect(MaterialPool(item).source == "Sparring")
        #expect(MaterialPool(file).source == "PGN")
        #expect(plan().permits(item))
        #expect(!plan(consent: false).permits(item))
        let ongoing = BatchPlan(startedAt: .now, stopAt: nil, hourlyUSDMills: 52, budgetUSDCents: 125,
                                allowCompletedGames: true, persistent: true)
        #expect(ongoing.permitsWork(at: .now) && ongoing.permits(item))
        let fromStudy = try finishedSparring(localOnly: true)
        #expect(fromStudy.requiresLocalAnalysis)
        #expect(!ongoing.permits(fromStudy) && !plan().permits(fromStudy))
    }

    @Test func singlePermissionAndBoundedRun() throws {
        let window = plan()
        let end = try #require(window.stopAt)
        #expect(window.reservedCents == 13)
        #expect(window.permitsWork(at: window.startedAt))
        #expect(!window.permitsWork(at: end))
        #expect(!window.permitsWork(at: window.startedAt.addingTimeInterval(-1)))
        #expect(!plan(budget: 12).permitsWork(at: .now))
        #expect(!plan(86_401, budget: 999).permitsWork(at: .now))
        #expect(!plan(consent: false).permitsWork(at: .now))
        for site in ["Chess.com", "https://lichess.org", "Local file", "Unknown source"] {
            let item = try game(site)
            #expect(window.permits(item))
            #expect(!plan(consent: false).permits(item))
        }
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let connection = EngineConnection(preferences: defaults)
        #expect(connection.availableWorker == nil)
        #expect(!connection.engine.remoteScreening)
        let invalid = EngineConnection(preferences: defaults, arguments: ["--allow-completed-game-upload"])
        #expect(invalid.workerConfigurationError != nil)
        #expect(!invalid.engine.remoteScreening)
    }

    @Test func ongoingPermissionRequiresExplicitConsentAndADailyBudget() throws {
        let start = Date.now
        func ongoing(_ persistent: Bool? = true, stop: Date? = nil, budget: Int = 125,
                     consent: Bool = true) -> BatchPlan {
            BatchPlan(startedAt: start, stopAt: stop, hourlyUSDMills: 52, budgetUSDCents: budget,
                      allowCompletedGames: consent, persistent: persistent)
        }
        let later = start.addingTimeInterval(3 * 86_400)
        let plan = ongoing()
        #expect(plan.reservedCents == 125)
        #expect(!plan.permitsWork(at: start.addingTimeInterval(-1)))
        #expect(plan.permitsWork(at: start))
        #expect(plan.permitsWork(at: later))
        #expect(!ongoing(nil).permitsWork(at: start))
        #expect(!ongoing(false).permitsWork(at: start))
        #expect(!ongoing(stop: start.addingTimeInterval(3600)).permitsWork(at: start))
        #expect(!ongoing(budget: 124).permitsWork(at: start))
        #expect(!ongoing(consent: false).permitsWork(at: start))

        // Legacy finite plans omit the opt-in field entirely.
        let finite = ongoing(nil, stop: start.addingTimeInterval(3600))
        let encoded = try JSONEncoder().encode(finite)
        let decoded = try JSONDecoder().decode(BatchPlan.self, from: encoded)
        #expect(decoded.permitsWork(at: start))
        #expect(!decoded.permitsWork(at: later))
    }

    @Test func onlySendRequiredHistoryAndLegalCandidates() throws {
        let start = "position fen \(Position().fen)"
        let root = try BatchPosition(start + " moves e2e4 e7e5 g1f3 b8c6")
        let payload = try root.request(for: stub, nodes: 200_000, hashMB: 16, allowed: ["f1b5"])
        let json = try #require(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        #expect(Set(json.keys) == Set(["type", "engine", "network", "sha256", "fen", "moves", "nodes", "hashMB", "allowed"]))
        #expect(json["moves"] as? [String] == ["g1f3", "b8c6"])
        #expect(!payload.contains("e2e4"))
        let restored = try LabLine(initialFEN: root.fen, prefix: root.moves)
        #expect(restored.board == root.board)
        #expect(throws: EngineProbe.Failure.invalidRequest) {
            try root.request(for: stub, nodes: 200_000, hashMB: 16, allowed: ["e2e4"])
        }
        #expect(throws: EngineProbe.Failure.invalidRequest) { try BatchPosition("position fen \(root.board.fen)") }
        #expect(throws: EngineProbe.Failure.invalidRequest) { try BatchPosition(start + " moves e2e5") }
    }

    @Test func rejectWrongRootIllegalContinuationAndImpossibleMate() throws {
        func line(_ pv: String, score: String = "cp 1") throws -> SearchLine {
            try #require(SearchLine("info depth 8 score \(score) wdl 500 0 500 pv \(pv)"))
        }
        let start = "position fen \(Position().fen)"
        let root = try BatchPosition(start)
        try root.validate(line("e2e4 e7e5"), bestMove: "e2e4", allowed: ["e2e4"])
        #expect(throws: EngineProbe.Failure.invalidResponse) {
            try root.validate(line("d2d4"), bestMove: "e2e4", allowed: ["e2e4"])
        }
        #expect(throws: EngineProbe.Failure.invalidResponse) {
            try root.validate(line("e2e4 e7e4"), bestMove: "e2e4", allowed: [])
        }
        #expect(throws: EngineProbe.Failure.invalidResponse) {
            try root.validate(line("e2e4", score: "mate 1"), bestMove: "e2e4", allowed: [])
        }
        let mate = try BatchPosition(start + " moves f2f3 e7e5 g2g4")
        try mate.validate(line("d8h4", score: "mate 1"), bestMove: "d8h4", allowed: [])
        #expect(throws: EngineProbe.Failure.invalidResponse) {
            try mate.validate(line("d8h4"), bestMove: "d8h4", allowed: [])
        }
    }

    private func open() async throws -> Library {
        let library = Library()
        await library.open(file: dir.appendingPathComponent("test.sqlite"))
        try #require(library.ready && !library.temporary)
        return library
    }

    private func connected() async throws -> LocalEngine {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let engine = LocalEngine(preferences: defaults)
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: path))
        return engine
    }

    private func worker(_ engine: LocalEngine) throws -> BatchWorker {
        let binary = try #require(engine.url)
        let name = try #require(engine.name)
        let digest = SHA256.hash(data: try Data(contentsOf: binary, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
        let config = dir.appendingPathComponent("server.json")
        try JSONSerialization.data(withJSONObject: ["engine": binary.path, "sha256": digest,
            "name": name, "workers": 1]).write(to: config)
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Scripts/worker/serve.py")
        return BatchWorker(testExecutable: URL(fileURLWithPath: "/usr/bin/python3"),
                           arguments: ["-I", "-B", script.path, "--local-test", "--config", config.path],
                           name: name, digest: digest)
    }

    private func puzzleRow(_ url: String = "https://lichess.org/game/abcdefgh/black#3") -> PuzzleRow {
        PuzzleRow(id: "Queen", fen: "5r1k/6pp/4Q2N/8/q7/8/5PPP/6K1 b - - 0 1",
                  moves: ["a4a3", "e6g8", "f8g8", "h6f7"], rating: 1100, themes: "mate", url: url,
                  digest: String(repeating: "a", count: 64), row: 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func publicReferenceScanRequiresExplicitPerBatchChoice() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let engine = try await connected()
        defer { engine.disconnect() }
        let batch = try worker(engine)
        engine.useBatchWorker(batch, plan: plan(), publicPuzzles: true)
        let row = ReferenceRecord(id: 8, fen: "5r1k/6pp/4Q2N/8/8/q7/5PPP/6K1 w - - 0 1", result: "1-0",
            plies: 3, data: Data([44,62,61,62,47,53]), white: nil, black: nil, event: nil, year: nil)
        let candidates = try ReferenceCandidate.scan(ReferenceGame(row), digest: String(repeating: "b", count: 64),
                                                      summary: row.summary, skipping: [])
        let candidate = try #require(candidates.first { $0.origin.ply == 0 })
        let offline = try await engine.referencePuzzle(candidate)
        let local = try #require(offline)
        #expect(local.engine == engine.name)
        #expect(engine.workerPuzzlesReturned == 0)
        let online = try await engine.referencePuzzle(candidate, publicScan: true)
        #expect(online?.engine == batch.provenance)
        #expect(online?.proof == local.proof)
        #expect(engine.workerPuzzlesReturned == 1)
        _ = try await engine.verifyCollection(local)
        #expect(engine.workerPuzzlesReturned == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func publishedPuzzleNeverUsesOptedInWorker() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ReferencePuzzleStore(file: dir.appendingPathComponent("proofs"))
        let importer = PuzzleImport(file: dir.appendingPathComponent("import"))
        let file = dir.appendingPathComponent("puzzles.csv"), row = puzzleRow()
        try """
        PuzzleId,FEN,Moves,Rating,Themes,GameUrl
        \(row.id),\(row.fen),\(row.moves.joined(separator: " ")),1100,\(row.themes),\(row.url)
        """.write(to: file, atomically: true, encoding: .utf8)
        _ = try await importer.read(file)
        let engine = try await connected()
        defer { engine.disconnect() }
        engine.useBatchWorker(stub, plan: plan(), publicPuzzles: true)
        func check() async throws -> ExampleBatch {
            try await store.prepareExamples(skill: .mate, source: .lichess, range: 1000...1600,
                engine: engine, importer: importer, limit: 1)
        }
        let prepared = try await check()
        #expect(prepared.checked == 1 && prepared.verified[.mate] == 1)
        #expect(engine.remoteScreening && engine.remotePuzzles)
        #expect(engine.workerPuzzlesReturned == 0 && !engine.workerPuzzleRunning)
        #expect(try await importer.pending(.mate, range: 1000...1600, limit: 1).isEmpty)
        #expect(try await check().checked == 0)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func savedSparringReachesAnOptedInWorkerOverLocalPipes() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        // A unique back-rank mate. Moving the rook away loses to the queen.
        let root = try Position(fen: "4r1k1/5ppp/8/8/8/1Q6/5PPP/6K1 b - - 0 1")
        let line = try LabLine(start: root, moves: [#require(root.parse("Ra8"))])
        let item = try LibraryGame.sparring(line: line, plies: 1, side: .black, opponent: "Maia", level: 1500,
                                            coached: false, assisted: false, ending: .resigned, id: UUID(),
                                            started: .now.addingTimeInterval(-30), finished: .now)
        try library.saveSparring(item)
        let engine = try await connected()
        defer { engine.disconnect() }
        let batch = try worker(engine)
        engine.useBatchWorker(batch, plan: plan())
        let ticket = try #require(library.nextAnalysis(engine: engine, hold: nil))
        #expect(ticket.gameID == item.id && ticket.ply == 0)
        await library.analyze(ticket, using: engine)
        let saved = try #require(library.analyses[item.id]?.results[ticket.ply])
        #expect(saved.engine.hasPrefix(batch.provenance))
        #expect(engine.workerVerified == 1)
        #expect(saved.assessment.grade == .miss && saved.assessment.best == "e8e1")
        let puzzle = try #require(library.nextPuzzle(engine: engine, now: item.imported))
        await library.preparePuzzle(puzzle, using: engine)
        let deck = PersonalPuzzles(games: library.games, analyses: library.analyses, practice: library.practice, now: item.imported)
        #expect(deck.items == [.game(item.id, 0)])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realStockfishOverLocalPipesAndCheckpoint() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game("Chess.com")
        library.confirmImport([item], analyze: true)
        let engine = try await connected()
        defer { engine.disconnect() }
        let batch = try worker(engine)
        // The reconnect probe must release the only slot before a real job starts.
        try await batch.checkConnection()
        engine.useBatchWorker(batch, plan: plan())
        for ply in [0, 2] {
            let ticket = try #require(library.nextAnalysis(engine: engine, hold: nil))
            #expect(ticket.ply == ply)
            await library.analyze(ticket, using: engine)
            try #require(engine.remoteScreening)
            let saved = try #require(library.analyses[item.id]?.results[ply])
            #expect(saved.engine.hasPrefix(batch.provenance))
            let local = try await engine.reviewMove(item, ply: ply, kind: .screen, remote: false) { true }.assessment
            #expect(local == saved.assessment)
            if ply == 2 {
                #expect(local.grade == .miss)
                #expect(saved.engine.hasSuffix("verified locally"))
            }
        }
        #expect(engine.workerRunning == 0)
        #expect(engine.workerReturned == 2)
        #expect(engine.workerVerified == 2)
        for _ in 0..<2 {
            let ticket = try #require(library.nextAnalysis(engine: engine, hold: nil))
            try #require(!item.playerPlies.contains(ticket.ply))
            await library.analyze(ticket, using: engine)
            let reply = try #require(library.analyses[item.id]?.reportMove(at: ticket.ply))
            #expect(reply.engine.hasPrefix(batch.provenance) && library.analyses[item.id]?.results[ticket.ply] == nil)
        }
        #expect(engine.workerReturned == 4 && engine.workerVerified == 4)
        engine.useLocalAnalysis()
        let reopened = try await open()
        #expect(reopened.analyses[item.id]?.results.count == 2)
        #expect(reopened.nextAnalysis(engine: engine, hold: nil) == nil)
    }

    private func simulatedMiss(agrees: Bool = true, localDisconnects: Int = 0) async throws -> (LocalEngine, BatchWorker, URL) {
        // Same WDL for both moves. Only the centipawn drop makes f3 a miss.
        let file = dir.appendingPathComponent("stockfish")
        let script = """
        #!/bin/sh
        if [ "$1" = remote ]; then
            echo 'blunderstudy-worker-v1 \(stub.digest) \(BatchWorker.network) \(stub.name)'
        fi
        while IFS= read -r request; do
            case "$request" in
                uci) echo 'id name Stockfish 19'
                     echo 'option name UCI_ShowWDL type check default false'
                     echo uciok ;;
                isready) echo readyok ;;
                *quit*) exit 0 ;;
                go*|*'"search"'*)
                    case "$request" in
                        *searchmoves*f2f3)
                            root=f2f3; cp=\(agrees ? -180 : -20)
                            count=0
                            if [ -f "$0.checked" ]; then read -r count < "$0.checked"; fi
                            echo $((count + 1)) > "$0.checked"
                            if [ "$count" -lt \(localDisconnects) ]; then exit 1; fi ;;
                        *f2f3*) root=f2f3; cp=-180 ;;
                        *) root=e2e4; cp=0 ;;
                    esac
                    echo "info depth 12 score cp $cp wdl 0 1000 0 pv $root"
                    echo "bestmove $root" ;;
            esac
        done
        """
        try Data(script.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        let engine = LocalEngine(preferences: try #require(UserDefaults(suiteName: UUID().uuidString)))
        try await engine.connect(file)
        let batch = BatchWorker(testExecutable: file, arguments: ["remote"], name: stub.name, digest: stub.digest)
        return (engine, batch, file.appendingPathExtension("checked"))
    }

    @Test(arguments: [true, false])
    func trainingOnlyRemoteMissNeedsLocalAgreement(agrees: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game()
        library.confirmImport([item], analyze: true)
        let (engine, batch, checked) = try await simulatedMiss(agrees: agrees)
        defer { engine.disconnect() }
        engine.useBatchWorker(batch, plan: plan())
        let ticket = try #require(library.nextAnalysis(engine: engine, hold: nil))
        await library.analyze(ticket, using: engine)
        #expect(engine.workerReturned == 1)
        #expect(FileManager.default.fileExists(atPath: checked.path))
        if agrees {
            let saved = try #require(library.analyses[item.id]?.results[0])
            #expect(saved.assessment.grade == nil && saved.assessment.trainingGrade == .miss)
            #expect(saved.engine == batch.provenance + " · verified locally")
        } else {
            #expect(!engine.remoteScreening && engine.workerVerified == 0)
            #expect(library.analyses[item.id]?.results.isEmpty == true)
            let retry = try #require(library.nextAnalysis(engine: engine, hold: nil))
            await library.analyze(retry, using: engine)
            let saved = try #require(library.analyses[item.id]?.results[0])
            #expect(saved.engine == engine.name && saved.assessment.trainingGrade == .sound)
        }
    }

    @Test(arguments: [1, 2])
    func interruptedMacConfirmationKeepsThePrivatePool(localDisconnects: Int) async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game()
        library.confirmImport([item], analyze: true)
        let (engine, batch, checked) = try await simulatedMiss(localDisconnects: localDisconnects)
        defer { engine.disconnect() }
        engine.useBatchWorker(batch, plan: BatchPlan(startedAt: .distantPast, stopAt: nil, hourlyUSDMills: 0,
            budgetUSDCents: 0, allowCompletedGames: true, persistent: true))
        let ticket = try #require(library.nextAnalysis(engine: engine, hold: nil))
        await library.analyze(ticket, using: engine)
        #expect(engine.remoteScreening && engine.workerNotice == nil && engine.backgroundSession == ticket.engineSession)
        #expect(engine.workerReturned == 1)
        if localDisconnects == 1 {
            let saved = try #require(library.analyses[item.id]?.results[ticket.ply])
            #expect(saved.engine.hasSuffix("verified locally") && engine.workerVerified == 1)
            #expect(library.analysisProblem == nil)
        } else {
            #expect(try String(contentsOf: checked, encoding: .utf8) == "2\n")
            #expect(engine.workerVerified == 0 && library.analyses[item.id]?.results.isEmpty == true)
            #expect(library.analysisProblem?.contains("on this Mac stopped responding") == true)
            library.retryAnalysis()
            #expect(library.nextAnalysis(engine: engine, hold: nil) == ticket)
        }
    }

    @Test(arguments: [false, true])
    func cancelledOrPausedConfirmationKeepsWorkerConnected(pause: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game()
        library.confirmImport([item], analyze: true)
        let (engine, batch, checked) = try await simulatedMiss(localDisconnects: 1)
        defer { engine.disconnect() }
        engine.useBatchWorker(batch, plan: plan())
        let ticket = try #require(library.nextAnalysis(engine: engine, hold: nil))
        let work = Task { await library.analyze(ticket, using: engine) }
        defer { work.cancel() }
        try await wait { FileManager.default.fileExists(atPath: checked.path) && engine.localRunning == 0 }
        if pause { library.setAnalysis(.paused, for: [item]) }
        else { work.cancel() }
        await work.value
        #expect(engine.workerReturned == 1 && engine.workerVerified == 0)
        #expect(engine.remoteScreening && engine.backgroundSession == ticket.engineSession)
        #expect(library.analysisProblem == nil && library.analyses[item.id]?.results.isEmpty == true)
        #expect(library.analyses[item.id]?.state == (pause ? .paused : .queued))
        #expect(try String(contentsOf: checked, encoding: .utf8) == "1\n")
    }

    @Test func failedWitnessConfirmationKeepsOriginalReviewAndPrivatePool() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game()
        library.confirmImport([item])
        var job = GameAnalysis(item)
        let saved = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["f2f3"], verdict: "",
                               detail: "", stable: true, grade: .miss)
        let old = ReviewedMove(assessment: saved, engine: "Fixture", checked: .distantPast)
        let data = try JSONEncoder().encode(old)
        var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy["witnessCheck"] = nil
        try job.record(JSONDecoder().decode(ReviewedMove.self, from: JSONSerialization.data(withJSONObject: legacy)),
                       at: 0, in: item)
        library.checkpoint([job])
        let (engine, batch, _) = try await simulatedMiss(localDisconnects: 2)
        defer { engine.disconnect() }
        engine.useBatchWorker(batch, plan: plan())
        let epoch = try #require(engine.backgroundSession)
        let ticket = try #require(library.candidates(session: epoch, now: .now).witness(skipping: []))
        await AnalysisJobs(library: library).recheckWitness(ticket, using: engine, remote: true)
        let review = try #require(library.analyses[item.id]?.results[0])
        #expect(review.witnessCheck == .unavailable && review.assessment == saved)
        #expect(engine.remoteScreening && engine.backgroundSession == epoch)
        #expect(engine.workerReturned == 1 && engine.workerVerified == 0)
    }

    @Test func failedMacConfirmationKeepsWorkerAndPreviouslyCheckedReply() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let game = try #require(PGN.parse(Data("1.f3 0-1".utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .now)
        library.confirmImport([item])
        let (engine, batch, checked) = try await simulatedMiss(localDisconnects: 2)
        defer { engine.disconnect() }
        engine.useBatchWorker(batch, plan: plan())
        let epoch = engine.backgroundSession
        await #expect(throws: LocalEngine.LocalConfirmationFailure.self) {
            try await library.buildReport(for: item, using: engine)
        }
        try #require(engine.remoteScreening && library.analyses[item.id]?.reportMove(at: 0) == nil)
        try await library.checkMove(0, in: item, using: engine)
        let saved = try #require(library.analyses[item.id]?.reportMove(at: 0))
        // Interrupt both local attempts again for a recheck of the saved result.
        try FileManager.default.removeItem(at: checked)
        await #expect(throws: LocalEngine.LocalConfirmationFailure.self) {
            try await library.checkMove(0, in: item, using: engine)
        }
        #expect(engine.remoteScreening && engine.backgroundSession == epoch && engine.workerNotice == nil)
        #expect(engine.workerReturned == 3 && engine.workerVerified == 1)
        #expect(library.reportingGames.isEmpty && library.analyses[item.id]?.reportMove(at: 0)?.checked == saved.checked)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func failedWorkerInvalidatesOldTicketsAndResumesLocally() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game(side: .black)
        library.confirmImport([item], analyze: true)
        let engine = try await connected()
        defer { engine.disconnect() }
        engine.useBatchWorker(stub, plan: plan())
        let ticket = try #require(library.nextAnalysis(engine: engine, hold: nil))
        await library.analyze(ticket, using: engine)
        #expect(!engine.remoteScreening)
        #expect(engine.workerNotice != nil)
        #expect(library.analysisProblem == nil)
        #expect(engine.workerVerified == 0)
        await library.analyze(ticket, using: engine)
        #expect(library.analyses[item.id]?.results.isEmpty == true)
        let retry = try #require(library.nextAnalysis(engine: engine, hold: nil))
        #expect(ticket != retry && ticket.ply == retry.ply)
        await library.analyze(retry, using: engine)
        #expect(library.analyses[item.id]?.results[retry.ply]?.engine == engine.name)
        engine.useBatchWorker(stub, plan: plan())
        engine.updatePool(hold: .sleeping, reduced: false)
        #expect(!engine.remoteScreening)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func cancelledReservationAndExpiredRunDiscardLateReplies() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game()
        library.confirmImport([item], analyze: true)
        let engine = try await connected()
        defer { engine.disconnect() }
        let batch = try worker(engine)
        engine.useBatchWorker(batch, plan: plan())
        let ticket = try #require(library.nextAnalysis(engine: engine, hold: nil))
        let task = Task { await library.analyze(ticket, using: engine) }
        for _ in 0..<200 where engine.workerRunning == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(engine.workerRunning == 1)
        library.setAnalysis(.paused, for: [item])
        await task.value
        #expect(library.analyses[item.id]?.results.isEmpty == true)
        #expect(engine.workerVerified == 0)
        engine.useLocalAnalysis()
        engine.useBatchWorker(batch, plan: plan(0.15))
        #expect(engine.remoteScreening)
        try await Task.sleep(for: .milliseconds(350))
        #expect(!engine.remoteScreening)
    }
}
#endif
