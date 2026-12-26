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

    @Test func onlyRecognizePublicPuzzleExportLinks() {
        #expect(puzzleRow().hasPuzzleGameLink)
        #expect(puzzleRow("https://lichess.org/abcDE123#13").hasPuzzleGameLink)
        for url in ["", "https://lichess.org/analysis#1", "https://lichess.org/training#1",
                    "https://lichess.org/game/abcdefghABCD#1", "https://lichess.org/abcdefgh",
                    "https://lichess.org/example/abcdefgh#1", "http://lichess.org/abcdefgh#1",
                    "https://user@lichess.org/abcdefgh#1", "https://lichess.org.example/abcdefgh#1"] {
            #expect(!puzzleRow(url).hasPuzzleGameLink)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func onlyOptedInPuzzleBatchesUseIdleWorker() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let engine = try await connected()
        defer { engine.disconnect() }
        let batch = try worker(engine)
        engine.useBatchWorker(batch, plan: plan())
        let input = ExampleInput.csv(puzzleRow())
        let local = try await engine.verifyExample(input, background: true)
        let original = try #require(local)
        #expect(original.puzzle.engine == engine.name)
        let epoch = engine.backgroundSession
        engine.setPublicPuzzles(true)
        let foreground = try await engine.verifyExample(input)
        let noLink = try await engine.verifyExample(.csv(puzzleRow("")), background: true)
        #expect(foreground?.puzzle.engine == engine.name)
        #expect(noLink?.puzzle.engine == engine.name)
        #expect(engine.workerPuzzlesReturned == 0)
        let remote = try await engine.verifyExample(input, background: true)
        #expect(remote?.puzzle.engine == batch.provenance)
        #expect(remote?.puzzle.proof == original.puzzle.proof)
        #expect(remote?.solution == original.solution)
        #expect(engine.workerPuzzlesReturned == 1 && !engine.workerPuzzleRunning)
        #expect(engine.workerReturned == 0 && engine.workerVerified == 0)
        engine.setPublicPuzzles(false)
        #expect(engine.remoteScreening && engine.backgroundSession == epoch)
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
        _ = try await engine.verifyExample(.collection(local), background: true)
        #expect(engine.workerPuzzlesReturned == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func failedPuzzleSearchLeavesRowPendingForLocalRestart() async throws {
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
                engine: engine, importer: importer, limit: 1, background: true)
        }
        await #expect(throws: CancellationError.self) { try await check() }
        #expect(!engine.remoteScreening && !engine.remotePuzzles)
        #expect(engine.workerPuzzlesReturned == 0)
        #expect(try await importer.pending(.mate, range: 1000...1600, limit: 1).count == 1)
        #expect(try await store.exampleSummary().verified.isEmpty)
        let retried = try await check()
        #expect(retried.checked == 1 && retried.verified[.mate] == 1)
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
            let decision = try #require(Decision(.game(item.id, ply), library: [item]))
            let local = try await engine.evaluateInBackground(decision)
            #expect(local == saved.assessment)
            if ply == 2 {
                #expect(local.grade == .miss)
                #expect(saved.engine.hasSuffix("verified locally"))
            }
        }
        #expect(engine.workerRunning == 0)
        #expect(engine.workerReturned == 2)
        #expect(engine.workerVerified == 2)
        engine.useLocalAnalysis()
        let reopened = try await open()
        #expect(reopened.analyses[item.id]?.results.count == 2)
        #expect(reopened.nextAnalysis(engine: engine, hold: nil) == nil)
    }

    @Test(arguments: [true, false])
    func trainingOnlyRemoteMissNeedsLocalAgreement(agrees: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game()
        library.confirmImport([item], analyze: true)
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
                        *searchmoves*f2f3) root=f2f3; cp=\(agrees ? -180 : -20); : > "$0.checked" ;;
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
        defer { engine.disconnect() }
        let batch = BatchWorker(testExecutable: file, arguments: ["remote"], name: stub.name, digest: stub.digest)
        engine.useBatchWorker(batch, plan: plan())
        let ticket = try #require(library.nextAnalysis(engine: engine, hold: nil))
        await library.analyze(ticket, using: engine)
        #expect(engine.workerReturned == 1)
        #expect(FileManager.default.fileExists(atPath: file.path + ".checked"))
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
