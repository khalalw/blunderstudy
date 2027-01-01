import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct OfflineAnalysisCoverageTests {
    private func example(_ side: BoardPerspective) throws -> LibraryGame {
        let game = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 1-0".utf8)).games.first)
        return LibraryGame(game: game, side: side, imported: .distantPast)
    }

    // Synthetic UCI scores exercise legal replay and publication rules.
    // These scores provide no evidence of actual move quality.
    func withEngine(_ test: (LocalEngine, URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let domain = "OfflineAnalysis-" + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: domain))
        let engine = LocalEngine(preferences: preferences)
        defer {
            engine.disconnect()
            preferences.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: folder)
        }
        let file = folder.appendingPathComponent("simulator")
        let script = """
        #!/bin/sh
        while IFS= read -r line; do
            case "$line" in
                uci)
                    echo 'id name Stockfish simulation'
                    echo 'option name UCI_ShowWDL type check default false'
                    echo 'option name MultiPV type spin default 1 min 1 max 5'
                    echo uciok ;;
                isready) echo readyok ;;
                "go infinite") echo 'info depth 1' ;;
                stop) echo 'bestmove e2e4' ;;
                position*7k/8/6p1*) best=a1a2 ;;
                position*" moves e2e4 e7e5 g1f3") best=b8c6 ;;
                position*" moves e2e4 e7e5") best=g1f3 ;;
                position*" moves e2e4") best=e7e5 ;;
                position*) best=e2e4 ;;
                go*)
                    if [ -f "$0.hold" ]; then : > "$0.searching"; continue; fi
                    root=$best
                    case "$line" in
                        *searchmoves*" a1a4"*) root=a1a4 ;;
                        *searchmoves*) set -- ${line#*searchmoves }; root=$1 ;;
                    esac
                    case "$root" in
                        a1a3) score='-400 wdl 0 0 1000' ;;
                        a1*) score='0 wdl 0 1000 0' ;;
                        "$best") score='100 wdl 500 500 0' ;;
                        *) score='0 wdl 0 1000 0' ;;
                    esac
                    echo "info depth 12 score cp $score pv $root"
                    echo "bestmove $root" ;;
                quit) exit 0 ;;
            esac
        done
        """
        try Data(script.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        try await engine.connect(file)
        try await test(engine, folder)
    }

    @Test(arguments: [false, true])
    func immediateRecheckWaitsForCancelledMoveOrReport(report: Bool) async throws {
        try await withEngine { engine, folder in
            let library = Library()
            await library.open(file: folder.appendingPathComponent("test.sqlite"))
            let item = try example(.white)
            library.confirmImport([item])
            try await library.checkMove(0, in: item, using: engine)
            let original = try #require(library.analyses[item.id]?.results[0])
            let hold = folder.appendingPathComponent("simulator.hold")
            try Data().write(to: hold)
            let first = Task {
                if report {
                    try await library.buildReport(for: item, using: engine)
                } else {
                    try await library.checkMove(0, in: item, using: engine)
                }
            }
            defer { first.cancel() }
            let deadline = ContinuousClock.now + .seconds(5)
            while engine.localRunning == 0 && ContinuousClock.now < deadline { await Task.yield() }
            try #require(engine.localRunning > 0 && library.reportingGames.contains(item.id))
            #expect(library.gameAnalysisActive && !library.hasQueuedAnalysis)
            let jobs = library.candidates(session: try #require(engine.backgroundSession), now: .now)
            let waiting = await jobs.select(local: [0], remote: [], worker: nil, allowed: [.screen, .puzzle],
                                            starting: 0, reserved: [], drawing: [], preparing: [])
            #expect(waiting.work.isEmpty && !waiting.searched)
            if report {
                do {
                    try await library.checkMove(0, in: item, using: engine)
                    Issue.record("A running report lost its reservation")
                } catch Library.ReviewInProgress.report {
                    #expect(Library.ReviewInProgress.report.localizedDescription.contains("report is running"))
                }
            }
            first.cancel()
            try FileManager.default.removeItem(at: hold)
            // Intentionally start the next check before awaiting the old task.
            try #require(library.reportingGames.contains(item.id))
            try await library.checkMove(0, in: item, using: engine)
            await #expect(throws: CancellationError.self) { try await first.value }
            #expect(!library.gameAnalysisActive)
            let saved = try #require(library.analyses[item.id])
            #expect(saved.earlier?[0]?.count == 1 && saved.earlier?[0]?.first?.checked == original.checked)
            #expect(saved.results[0]?.checked != original.checked && library.reportingGames.isEmpty)
            #expect(saved.reportMove(at: 1) == nil && saved.reportMove(at: 2) == nil)
        }
    }

    @Test func cancelledDraftReleasesItsReservationAndReopenedReportNeedsNoSearch() async throws {
        try await withEngine { engine, folder in
            let file = folder.appendingPathComponent("test.sqlite")
            let library = Library()
            await library.open(file: file)
            let item = try example(.black)
            library.confirmImport([item], analyze: true)
            engine.workerCount = 1
            let task = Task {
                try await library.buildReport(for: item, using: engine, onVerifying: {}) { ply, score in
                    #expect(ply == 0 && score == 25)
                    #expect(library.nextAnalysis(engine: engine, hold: nil) == nil)
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(library.reportingGames.isEmpty)
            #expect(library.nextAnalysis(engine: engine, hold: nil)?.ply == 1)
            #expect(library.analyses[item.id]?.reportMove(at: 0) == nil)
            var preview = [Int: Double]()
            try await library.buildReport(for: item, using: engine, onVerifying: {
                #expect(preview == [0: 25, 1: 75, 2: 25, 3: 75])
            }) { ply, score in preview[ply] = score }
            let reopened = Library()
            await reopened.open(file: file)
            let job = try #require(reopened.analyses[item.id])
            #expect(Set(job.results.keys) == [1])
            #expect(GameReport(item: item, analysis: job).missing.isEmpty)
            let revision = reopened.changeNumber
            try await reopened.buildReport(for: item, using: engine, onVerifying: {}) { _, _ in
                Issue.record("A verified move was drafted twice")
            }
            #expect(reopened.changeNumber == revision)
        }
    }

    @Test func poolReleasesCancelledSlotsAndSleepDefersResumption() async throws {
        try await withEngine { engine, _ in
            let library = Library()
            library.useTemporaryLibrary()
            let item = try example(.white)
            library.confirmImport([item], analyze: true)
            let pool = AnalysisPool()
            defer { pool.stop() }
            engine.workerCount = 1
            await pool.update(library: library, engine: engine, hold: nil)
            let cancelled = try #require(pool.running[0])
            #expect(cancelled.ticket.ply == 0)
            await pool.update(library: library, engine: engine, hold: .sleeping)
            await cancelled.task.value
            #expect(pool.running.isEmpty && pool.completions == 0)
            #expect(library.analyses[item.id]?.results.isEmpty == true)
            for index in 0...3 {
                await pool.update(library: library, engine: engine, hold: nil, reduced: true)
                let work = try #require(pool.running[0])
                #expect(work.ticket.isDraft && work.ticket.ply == index)
                await work.task.value
                #expect(library.analyses[item.id]?.results.isEmpty == true)
            }
            #expect(library.draftScores(for: item, using: engine) == [0: 75, 1: 25, 2: 75, 3: 25])
            // Verify the first trainable player decision before the other checks.
            for ply in [2, 0, 1] {
                await pool.update(library: library, engine: engine, hold: nil, reduced: true)
                let current = try #require(pool.running[0])
                #expect(current.ticket.ply == ply)
                await current.task.value
                #expect(library.analysisProblem == nil)
            }
            #expect(pool.completions == 7 && pool.running.isEmpty)
            #expect(library.draftScores(for: item, using: engine).isEmpty)
            #expect(library.analyses[item.id]?.reportMove(at: 1)?.assessment.playedLine.first == "e7e5")
            #expect(await engine.reviewCache.hits >= 3)
            let analysis = try #require(library.analyses[item.id])
            #expect(Set(analysis.results.keys) == [0, 2])
            #expect(!library.hasQueuedAnalysis)
        }
    }

    @Test func resumingHigherPriorityWorkInvalidatesRefillsButMoveSavesDoNot() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let games = try (0..<12).map { i in
            let text = "[Event \"Synthetic \(i)\"]\n\n1.e4 e5 2.Nf3 1-0"
            let game = try #require(PGN.parse(Data(text.utf8)).games.first)
            return LibraryGame(game: game, side: .white, imported: Date(timeIntervalSince1970: Double(i)))
        }
        library.confirmImport(games, analyze: true)
        library.setAnalysis(.paused, for: Array(games.suffix(10)))
        let revision = library.queueRevision
        func phase() -> AnalysisPhase? { .current(games: games, analyses: library.analyses, reporting: []) }
        #expect(phase() == .players)
        for game in games.prefix(2) {
            var job = try #require(library.analyses[game.id])
            for ply in game.playerPlies {
                let move = game.game.moves[ply].uci
                let result = Assessment(best: move, bestLine: [move], playedLine: [move], verdict: "Fixture",
                                        detail: "", stable: true, material: .init([], .clear, "Fixture"))
                try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: ply, in: game, screening: true)
                library.checkpoint([job])
                #expect(library.queueRevision == revision)
            }
        }
        #expect(phase() == .replies)
        library.setAnalysis(.queued, for: [games[11]])
        #expect(phase() == .recent && library.queueRevision != revision)
    }

    @Test func newestTenThenEveryPlayerMoveBeforeOlderRepliesAcrossRestart() async throws {
        try await withEngine { engine, folder in
            let file = folder.appendingPathComponent("priority.sqlite")
            let games = try (0..<13).map { index in
                let raw = "[Event \"Synthetic \(index)\"]\n\n1.e4 e5 2.Nf3 1-0"
                let game = try #require(PGN.parse(Data(raw.utf8)).games.first)
                return LibraryGame(game: game, side: index.isMultiple(of: 2) ? .white : .black,
                                   imported: Date(timeIntervalSince1970: Double(index)))
            }
            let recent = Set(games.suffix(10).map(\.id))
            let older = games.prefix(3)
            var library = Library()
            await library.open(file: file)
            library.confirmImport(games, analyze: true)
            engine.workerCount = 1
            let pool = AnalysisPool()
            defer { pool.stop() }
            var verified = 0
            var drafted = Set<String>()
            var resumed = false
            for _ in 0..<120 where library.hasQueuedAnalysis {
                await pool.update(library: library, engine: engine, hold: nil,
                                  puzzles: false, mixed: false, episodes: false, recheckWitnesses: false)
                let unit = try #require(pool.running[0])
                let ticket = unit.ticket
                let item = try #require(library.gamesByID[ticket.gameID])
                let phase = AnalysisPhase.current(games: games, analyses: library.analyses, reporting: [])
                if verified < 30 {
                    #expect(phase == .recent)
                    #expect(recent.contains(item.id))
                } else {
                    #expect(!recent.contains(item.id))
                    let playerPending = older.contains { library.analyses[$0.id]?.pending(in: $0).isEmpty == false }
                    #expect(phase == (playerPending ? .players : .replies))
                    if !ticket.isDraft { #expect(item.playerPlies.contains(ticket.ply) == playerPending) }
                }
                if ticket.isDraft { drafted.insert(item.id) } else { verified += 1 }
                await unit.task.value
                try #require(library.analysisProblem == nil)
                if verified == 32 && !resumed {
                    // The newest older game is missing only its opponent's move.
                    // Resuming must not promote that reply above other players.
                    let pending = Array(older)
                    library.setAnalysis(.paused, for: pending)
                    #expect(!library.hasQueuedAnalysis)
                    library = Library()
                    await library.open(file: file)
                    library.setAnalysis(.queued, for: pending)
                    resumed = true
                    let jobs = library.candidates(session: ticket.engineSession, now: .now)
                    let plan = BatchPlan(startedAt: .distantPast, stopAt: nil, hourlyUSDMills: 0,
                                         budgetUSDCents: 0, allowCompletedGames: true, persistent: true)
                    let work = await jobs.select(local: Array(0..<12), remote: Array(12..<24), worker: plan,
                                                 allowed: [.screen], starting: 0, reserved: [], drawing: [], preparing: []).work
                    let remote = work.filter { $0.0 >= 12 }.map(\.2)
                    #expect(!remote.isEmpty)
                    for move in remote where !move.isDraft {
                        #expect(library.gamesByID[move.gameID]?.playerPlies.contains(move.ply) == true)
                    }
                    #expect(work.allSatisfy { $0.2.gameID != games[2].id })
                }
            }
            #expect(verified == 39 && drafted.count == 13 && resumed)
            #expect(!library.hasQueuedAnalysis)
            for item in games {
                let job = try #require(library.analyses[item.id])
                #expect(job.earlier == nil && job.pendingAnalysis(in: item).isEmpty)
                #expect(Set(job.results.keys) == Set(item.playerPlies))
            }
        }
    }

    @Test func draftsShareBothPoolsAndCannotBeReusedAfterPauseOrAnEngineChange() async throws {
        try await withEngine { engine, folder in
            let item = try example(.white)
            let library = Library()
            await library.open(file: folder.appendingPathComponent("draft.sqlite"))
            library.confirmImport([item], analyze: true)
            let session = try #require(engine.backgroundSession)
            let plan = BatchPlan(startedAt: .distantPast, stopAt: nil, hourlyUSDMills: 0,
                                 budgetUSDCents: 0, allowCompletedGames: true, persistent: true)
            let jobs = library.candidates(session: session, now: .now)
            let work = await jobs.select(local: [0, 1, 2, 3], remote: [4, 5], worker: plan, allowed: [.screen],
                                         starting: 0, reserved: [], drawing: [], preparing: []).work
            let local = work.filter { $0.0 < 4 }.map(\.2)
            let remote = work.filter { $0.0 >= 4 }.map(\.2)
            #expect(remote.count == 2 && local.count == 2)
            let boards = remote + local
            #expect(boards.map(\.ply).sorted() == [0, 1, 2, 3] && boards.allSatisfy(\.isDraft))
            let first = try #require(boards.first { $0.ply == 0 })
            await library.analyze(first, using: engine)
            #expect(library.draftScores(for: item, using: engine) == [0: 75])
            #expect(!library.validScreen(first, engine))
            library.setAnalysis(.paused, for: [item])
            library.setAnalysis(.queued, for: [item])
            #expect(library.draftScores(for: item, using: engine).isEmpty)
            #expect(local.allSatisfy { !library.validScreen($0, engine) })
            let resumed = await library.candidates(session: session, now: .now).select(
                local: [0], remote: [], worker: nil, allowed: [.screen], starting: 0, reserved: [], drawing: [], preparing: []).work
            let next = try #require(resumed.first?.2)
            await library.analyze(next, using: engine)
            engine.disconnect()
            #expect(library.draftScores(for: item, using: engine).isEmpty)
            #expect(library.analyses[item.id]?.results.isEmpty == true)
        }
    }

    #if DEBUG
    @Test func remoteScreeningHasSeparateSlotsAndKeepsPrivateGamesLocal() async throws {
        try await withEngine { engine, folder in
            let library = Library()
            await library.open(file: folder.appendingPathComponent("test.sqlite"))
            let games = try (0..<14).map { index in
                let pgn = """
                [Event "Synthetic \(index)"]
                [OriginalLocalOnly "\(index == 13 ? "yes" : "no")"]
                [Result "1-0"]

                1.e4 e5 2.Nf3 Nc6 3.Bb5 1-0
                """
                let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
                return LibraryGame(game: game, side: .white, imported: Date(timeIntervalSince1970: Double(index)))
            }
            library.confirmImport(games, analyze: true)
            engine.workerCount = 1
            let worker = BatchWorker(testExecutable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [],
                                     name: "Stockfish simulation", digest: String(repeating: "0", count: 64), limit: 24)
            let plan = BatchPlan(startedAt: .distantPast, stopAt: nil, hourlyUSDMills: 0,
                                 budgetUSDCents: 0, allowCompletedGames: true, persistent: true)
            engine.useBatchWorker(worker, plan: plan)
            let pool = AnalysisPool()
            defer { pool.stop() }
            // A private slot must wait for the newest ten even if every
            // eligible board is already in flight.
            let recent = Set(games.suffix(10).map(\.id))
            let reserved = Set(games.suffix(10).flatMap { item in
                item.game.positions.indices.map { Exercise.game(item.id, $0) }
            })
            let candidates = library.candidates(session: try #require(engine.backgroundSession), now: .now)
            let overflow = await candidates.select(local: [], remote: [1], worker: plan, allowed: [.screen],
                                                   starting: 0, reserved: [], drawing: reserved, preparing: []).work
            #expect(overflow.isEmpty)
            // Inspect reservations on the main actor, then cancel before any search starts.
            for reduced in [true, false] {
                await pool.update(library: library, engine: engine, hold: nil, reduced: reduced)
                let reservations = pool.running
                pool.stop()
                #expect(reservations[0]?.ticket.gameID == games.last?.id && reservations[0]?.ticket.isDraft == true)
                #expect(reservations.count == (reduced ? 13 : 25))
                #expect(reservations.values.allSatisfy { recent.contains($0.ticket.gameID) })
                #expect(reservations.allSatisfy { $0.key == 0 || $0.value.ticket.gameID != games[13].id })
                let remote = reservations.filter { $0.key > 0 }.values.map(\.ticket)
                #expect(remote.allSatisfy { $0.isDraft })
                let positions = remote.map { Exercise.game($0.gameID, $0.ply) }
                #expect(Set(positions).count == positions.count)
            }
            // Once drafts finish, all 24 slots can take either color.
            let epoch = try #require(engine.backgroundSession)
            for item in games {
                let generation = try #require(library.analyses[item.id]?.generation)
                var draft = BackgroundDraft(generation: generation, session: epoch)
                draft.unavailable = Set(item.game.positions.indices)
                library.drafts[item.id] = draft
            }
            for reduced in [true, false] {
                await pool.update(library: library, engine: engine, hold: nil, reduced: reduced)
                let reservations = pool.running
                pool.stop()
                let remote = reservations.filter { $0.key > 0 }.values.map(\.ticket)
                #expect(remote.count == (reduced ? 12 : 24))
                #expect(remote.contains { $0.ply.isMultiple(of: 2) } && remote.contains { !$0.ply.isMultiple(of: 2) })
                #expect(Set(remote).count == remote.count)
                #expect(remote.allSatisfy { !$0.isDraft && recent.contains($0.gameID) && $0.gameID != games[13].id })
                #expect(reservations[0]?.ticket.gameID == games[13].id)
            }
            engine.useLocalAnalysis()
            await pool.update(library: library, engine: engine, hold: nil)
            #expect(pool.running.count == 1)
        }
    }
    #endif

    @Test func puzzleCheckRequiresAnIndependentGapAndLegalHistory() async throws {
        try await withEngine { engine, _ in
            let root = Position()
            let line = try LabLine(start: root)
            let plan = try #require(PuzzlePlan(root: root, best: ["e2e4"], earlier: ["e2e4"]))
            let proof = try await engine.verifyPuzzle(line, plan: plan)
            #expect(proof.accepted && proof.valid(at: root, plan: plan))
            let second = try #require(PuzzlePlan(root: root, best: ["d2d4"], earlier: ["d2d4"]))
            let withheld = try await engine.verifyPuzzle(line, plan: second)
            #expect(!withheld.accepted)
            let item = try example(.white)
            let decision = try #require(Decision(.game(item.id, 0), library: [item]))
            await #expect(throws: LabError.self) {
                try await engine.checkPrediction(decision, line: ["e2e4", "e2e3"], at: 1)
            }
            let reply = try await engine.checkPrediction(decision, line: ["e2e4", "e7e5"], at: 1)
            #expect(reply.grade == .sound && reply.best == "e7e5")
        }
    }

    @Test func savedEndingEstimatesRemainProvisionalAndRejectDuplicateStudies() async throws {
        try await withEngine { engine, _ in
            let library = Library()
            library.useTemporaryLibrary()
            let fen = "7k/8/6p1/8/8/8/1PP5/R5K1 w - - 0 1"
            let study = try await LabStudy.parse(name: "Rook", original: Data(fen.utf8), ply: 0)
            try await library.saveStudy(study, using: engine)
            await #expect(throws: StorageError.self) { try await library.saveStudy(study, using: engine) }
            let entries = try #require(library.lab.catalog?.entries)
            #expect(entries.count == 1 && entries.first?.original == study.original)
            let seed = try #require(entries.first?.seed)
            #expect(seed.goal == .draw && seed.savedByPlayer == true)
            #expect(library.startLab(seed))
            let run = try #require(library.lab.current)
            let hint = try await engine.labHint(run)
            #expect(hint.uci == "a1a2")
            let played = try #require(study.line.board.parse("Ra3"))
            #expect(library.playLab(played, token: run.token))
            let pending = try #require(library.lab.current)
            let check = try #require(pending.waiting)
            let verdict = try await engine.checkLab(pending)
            #expect(!verdict.exact && verdict.before == .draw && verdict.after == .loss)
            #expect(verdict.kept(seed.goal) == false && verdict.best == hint.uci)
            #expect(library.finishLabCheck(verdict, id: check.id))
            #expect(!library.finishLabCheck(verdict, id: check.id))
            #expect(library.lab.current?.decisions.count == 1)
            let alternative = try await engine.opponentMove(in: study.line, settings: .init(), avoiding: [hint.uci])
            #expect(alternative != hint && study.line.board.legalMoves.contains(alternative))
            let maximum = try await engine.opponentMove(in: study.line, settings: .init(difficulty: .maximum))
            #expect(maximum == hint)
        }
    }
}
