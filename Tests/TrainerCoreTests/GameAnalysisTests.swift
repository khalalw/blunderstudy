import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct GameAnalysisTests {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { dir.appendingPathComponent("Library.sqlite") }
    private let session = UUID()

    private func game(_ side: BoardPerspective = .black, name: String = "Example") throws -> LibraryGame {
        let bytes = Data("""
        [Event "\(name)"]
        [Result "0-1"]

        1.f3 e5 2.g4 Qh4# 0-1
        """.utf8)
        return LibraryGame(game: try #require(PGN.parse(bytes).games.first), side: side, imported: .now)
    }

    private func open() async throws -> Library {
        let library = Library()
        await library.open(file: file)
        try #require(library.ready)
        return library
    }

    private func assessment(_ decision: Decision) -> Assessment {
        let move = decision.example.uci
        let targets = MaterialProbe(position: decision.position, previous: decision.previous).targets
        return Assessment(best: move, bestLine: [move], playedLine: [move],
                          verdict: "Test", detail: "", stable: true,
                          material: .init(targets, targets.isEmpty ? .clear : .uncertain, "Fixture"))
    }

    private func backfill(_ library: Library) -> Library.Backfill {
        var request = Library.Backfill()
        for item in library.games {
            let job = library.analyses[item.id]
            request.add(item, job: job, missing: (job ?? GameAnalysis(item)).missing(in: item))
        }
        return request
    }

    // Synthetic comparisons for the four-ply fixture. Each side has one miss.
    private func backfillReview(_ ply: Int, in item: LibraryGame) throws -> ReviewedMove {
        let played = item.game.moves[ply].uci
        let best = [0: "e2e4", 1: "d7d5"][ply] ?? played
        var result = GameReportTests().move(played: played, best: best, before: 1100,
                                            after: best == played ? 1100 : 700).assessment
        if item.game.positions[ply].turn == item.side {
            let decision = try #require(Decision(.game(item.id, ply), library: [item]))
            result.material = assessment(decision).material
        }
        return ReviewedMove(assessment: result, engine: "Fixture", checked: item.imported)
    }

    @Test func preparationFailuresStayLocalAndTableWaitsFollowTheGame() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game()
        library.confirmImport([item])
        let schedule = library.analysisSchedule
        let ticket = AnalysisTicket(gameID: item.id, ply: 1, generation: UUID(), engineSession: session)
        #expect(AnalysisPool.Kind.allCases.allSatisfy { schedule.canStart($0, in: library) })
        schedule.failed(LabError.invalid, during: .mixed, ticket: ticket)
        #expect(!schedule.canStart(.mixed, in: library))
        #expect(schedule.canStart(.puzzle, in: library) && schedule.canStart(.screen, in: library))
        library.retryMixed()
        #expect(schedule.canStart(.mixed, in: library))

        schedule.failed(LabError.unavailable, during: .puzzle, ticket: ticket)
        #expect(library.needsPracticeTables && library.puzzleProblem == nil)
        #expect(library.candidates(session: session, now: .now).waitingForTables == [.game(item.id, 1)])
        library.remove(item)
        #expect(!library.needsPracticeTables)

        schedule.failed(LabError.invalid, during: .screen, ticket: ticket)
        #expect(AnalysisPool.Kind.allCases.allSatisfy { !schedule.canStart($0, in: library) })
        library.retryAnalysis()
        #expect(AnalysisPool.Kind.allCases.allSatisfy { schedule.canStart($0, in: library) })
    }

    @Test func opponentBackfillPreservesVerifiedPuzzleAndReviewHistory() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = try GameReportTests().example(side: .white)
        let exercise = Exercise.game(item.id, 0)
        var original = GameAnalysis(item)
        for ply in item.playerPlies {
            try original.record(backfillReview(ply, in: item), at: ply, in: item, screening: true)
        }
        try original.recordPuzzle(.unique([.engine(gap: 400, runner: ["f2f3"])]), at: 0, in: item)
        let jobs = [item.id: original]
        let now = item.imported
        var practice = Practice()
        practice.scheduleReview(exercise, days: 1, now: now.addingTimeInterval(-86400))
        let deck = PersonalPuzzles(games: [item], analyses: jobs, practice: practice, now: now)
        practice.startPuzzles(deck, count: 1)
        let best = try #require(item.game.positions[0].parse("e2e4"))
        practice.submit(best, library: [item], analyses: jobs, now: now)
        try #require(practice.answer?.score == .sound && practice.schedule[exercise]?.card != nil)
        practice.finish()
        try LocalStore(file: file).save(adding: [item.record], practice: JSONEncoder().encode(practice),
                                        revision: 0, analyses: [original])

        let library = try await open()
        library.queuePlayerMoves(for: library.games)
        #expect(!library.hasQueuedAnalysis)
        let request = backfill(library)
        #expect(request.count == 1 && request.moves.player == 0 && request.moves.opponent == 2)
        await library.queueMissingMoves(request)
        for ply in [1, 3] {
            let ticket = try #require(library.nextAnalysis(session: session))
            try #require(ticket.ply == ply && library.validScreen(ticket, nil))
            var job = try #require(library.analyses[item.id])
            try job.recordReply(backfillReview(ply, in: item), at: ply, in: item, screening: true)
            library.checkpoint([job])
        }

        let reopened = try await open()
        let saved = try #require(reopened.analyses[item.id])
        #expect(backfill(reopened).count == 0 && saved.state == .idle && saved.earlier == nil)
        #expect(saved.results.mapValues(\.assessment) == original.results.mapValues(\.assessment))
        #expect(saved.results.mapValues(\.checked) == original.results.mapValues(\.checked))
        #expect(item.game.quality(at: 0, analysis: saved) == item.game.quality(at: 0, analysis: original))
        #expect(saved.puzzleChecks == original.puzzleChecks)
        #expect(reopened.practice.attempts == practice.attempts && reopened.practice.schedule == practice.schedule)
        let report = GameReport(item: item, analysis: saved)
        #expect(report.turningPoints == [0, 1] && report.mistakes(in: item) == [0])
        #expect(SkillReport(items: [item], analyses: reopened.analyses).checked == item.playerPlies.count)
        let due = try #require(practice.dueDate(exercise))
        #expect(await reopened.personalPuzzles(now: due).items == [exercise])
    }

    @Test func mixedBackfillCountsOnlyGapsAndLeavesCompletedGamesAlone() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let complete = try game(name: "Complete"), partial = try game(name: "Partial")
        let untouched = try game(.white, name: "Untouched")
        library.confirmImport([complete, partial, untouched])
        for item in [complete, partial] {
            var job = GameAnalysis(item)
            for ply in item.game.moves.indices.prefix(item.id == complete.id ? 4 : 2) {
                let review = try backfillReview(ply, in: item)
                if item.game.positions[ply].turn == item.side {
                    try job.record(review, at: ply, in: item, screening: true)
                } else {
                    try job.recordReply(review, at: ply, in: item, screening: true)
                }
            }
            library.checkpoint([job])
        }
        let version = try #require(library.analysisVersion(for: complete.id))
        let request = backfill(library)
        #expect(request.count == 2 && request.moves.player == 3 && request.moves.opponent == 3)
        await library.queueMissingMoves(request)
        #expect(library.analysisVersion(for: complete.id) == version)
        #expect(library.analyses[partial.id]?.pendingAnalysis(in: partial) == [2, 3])
        #expect(library.analyses[untouched.id]?.pendingAnalysis(in: untouched) == [0, 1, 2, 3])
        #expect(backfill(library).count == 0)
    }

    @Test func libraryBackfillExtendsPlayerRequestsOnceAndKeepsReservationsAndPauses() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let current = try game(name: "Running"), paused = try game(name: "Paused")
        let untouched = try game(.white, name: "Untouched"), covered = try game(name: "Both")
        library.confirmImport([current, paused, untouched, covered])
        library.queuePlayerMoves(for: [current, paused])
        library.setAnalysis(.paused, for: [paused])
        let ticket = try #require(library.nextAnalysis(session: session))
        let batch = try #require(library.analyses[current.id]?.queueBatch)
        library.setAnalysis(.queued, for: [covered])
        let request = backfill(library)
        #expect(request.count == 2 && request.moves.player == 2 && request.moves.opponent == 4)
        let later = try game(name: "Imported after confirmation opened")
        library.confirmImport([later])
        await library.queueMissingMoves(request)
        let revision = library.changeNumber
        await library.queueMissingMoves(request)
        #expect(revision == library.changeNumber && library.validScreen(ticket, nil))
        #expect(library.analyses[current.id]?.queueBatch == batch)
        #expect(library.analyses[untouched.id]?.queueBatch == batch)
        #expect(library.analyses[later.id] == nil)
        await library.analyze(ticket, engineName: "Fixture") { assessment($0) }
        let reopened = try await open()
        #expect(reopened.analyses[paused.id]?.state == .paused)
        #expect(reopened.analyses[paused.id]?.analyzesBothSides == false)
        #expect(reopened.analyses[current.id]?.pendingAnalysis(in: current).count == 3)
        #expect(backfill(reopened).count == 1)
        let preview = backfill(reopened)
        reopened.setAnalysis(.queued, for: [later])
        reopened.setAnalysis(.paused, for: [later])
        await reopened.queueMissingMoves(preview)
        #expect(reopened.analyses[later.id]?.state == .paused)
        #expect(backfill(reopened).count == 0)
    }

    @Test func durableQueueCanPauseAndResumeWithOnlyRepliesLeft() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = try game()
        let first = try await open()
        first.confirmImport([item], analyze: true)
        let ticket = try #require(first.nextAnalysis(session: session))
        #expect(ticket.ply == 1)
        await first.analyze(ticket, engineName: "Fixture") { decision in
            #expect(decision.prefix == ["f2f3"])
            #expect(decision.position.turn == .black)
            return assessment(decision)
        }
        let second = try await open()
        let next = try #require(second.nextAnalysis(session: session))
        #expect(next.ply == 3)
        second.setAnalysis(.queued, for: [item, item])
        #expect(next == second.nextAnalysis(session: session))
        await second.analyze(ticket, engineName: "Fixture") { _ in
            Issue.record("A completed move was scheduled again")
            throw CancellationError()
        }
        await second.analyze(next, engineName: "Fixture") { decision in
            #expect(decision.prefix == ["f2f3", "e7e5", "g2g4"])
            return try backfillReview(next.ply, in: item).assessment
        }
        let remaining = try await open()
        let pending = try #require(remaining.analyses[item.id])
        #expect(pending.state == .queued && pending.pending(in: item).isEmpty)
        #expect(pending.pendingAnalysis(in: item) == [0, 2])
        let previous = try #require(remaining.nextAnalysis(session: session))
        remaining.setAnalysis(.paused, for: [item])
        let paused = try await open()
        #expect(paused.analyses[item.id]?.state == .paused && !paused.hasQueuedAnalysis)
        paused.setAnalysis(.queued, for: [item])
        #expect(!paused.validScreen(previous, nil))
        let firstReply = try #require(paused.nextAnalysis(session: session))
        let lastReply = try #require(paused.nextAnalysis(session: session, excluding: [.game(item.id, firstReply.ply)]))
        #expect(Set([firstReply.ply, lastReply.ply]) == [0, 2])
        for ticket in [lastReply, firstReply] {
            try #require(paused.validScreen(ticket, nil))
            var job = try #require(paused.analyses[item.id])
            let move = item.game.moves[ticket.ply].uci
            let reply = GameReportTests().move(played: move, best: move, before: 1000, after: 1000)
            try job.recordReply(reply, at: ticket.ply, in: item, screening: true)
            paused.checkpoint([job])
            #expect(!paused.validScreen(ticket, nil))
        }
        let done = try await open()
        done.setAnalysis(.queued, for: [item])
        #expect(!done.hasQueuedAnalysis)
        let job = try #require(done.analyses[item.id])
        #expect(job.pendingAnalysis(in: item).isEmpty && job.earlier == nil)
        #expect(Set(job.results.keys) == [1, 3])
        #expect(job.results[3]?.assessment.playedLine == ["d8h4"])
        #expect(done.practice.attempts.isEmpty)
        #expect(done.practice.queue(personal: true, library: done.games, minutes: 10, analyses: done.analyses) == [.game(item.id, 3)])
    }

    @Test func earlierPausedQueuesFinishBeforeAnExplicitBackfill() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = try game(.white)
        var old = GameAnalysis(item)
        old.set(.paused)
        try LocalStore(file: file).save(adding: [item.record], practice: JSONEncoder().encode(Practice()),
                                        revision: 0, analyses: [old])
        let library = try await open()
        #expect(library.analyses[item.id]?.analyzesBothSides == false)
        library.setAnalysis(.queued, for: [item])
        for ply in item.playerPlies {
            let ticket = try #require(library.nextAnalysis(session: session))
            #expect(ticket.ply == ply)
            await library.analyze(ticket, engineName: "Fixture") { assessment($0) }
        }
        let restored = try await open()
        #expect(!restored.hasQueuedAnalysis)
        restored.setAnalysis(.queued, for: [item])
        let pending = try #require(restored.analyses[item.id])
        #expect(pending.state == .queued && pending.analyzesBothSides)
        #expect(pending.pendingAnalysis(in: item) == [1, 3])
        #expect(pending.results.count == 2 && pending.earlier == nil)
    }

    @Test func aCompletedGameWithOnlyAnOpponentMoveStillGetsAReport() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let single = try #require(PGN.parse(Data("1.e4 1-0".utf8)).games.first)
        let item = LibraryGame(game: single, side: .black, imported: .now)
        let library = try await open()
        library.confirmImport([item], analyze: true)
        let reopened = try await open()
        let ticket = try #require(reopened.nextAnalysis(session: session))
        #expect(ticket.ply == 0 && reopened.validScreen(ticket, nil))
        #expect(reopened.analyses[item.id]?.pending(in: item).isEmpty == true)
    }

    @Test func pauseCancelAndStaleResultsAfterReimport() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = try game(.white)
        let first = try await open()
        first.confirmImport([item])
        #expect(!first.hasQueuedAnalysis)
        first.setAnalysis(.queued, for: [item])
        let ticket = try #require(first.nextAnalysis(session: session))
        #expect(ticket.ply == 0)
        await first.analyze(ticket, engineName: "Fixture") { decision in
            first.setAnalysis(.paused, for: [item])
            return assessment(decision)
        }
        let resumed = try await open()
        #expect(resumed.analyses[item.id]?.state == .paused)
        #expect(resumed.analyses[item.id]?.results.isEmpty == true)
        resumed.setAnalysis(.queued, for: [item])
        let second = try #require(resumed.nextAnalysis(session: session))
        #expect(ticket != second)
        await resumed.analyze(second, engineName: "Fixture") { decision in
            resumed.remove(item)
            resumed.confirmImport([item], analyze: true)
            return assessment(decision)
        }
        let replacement = try await open()
        #expect(replacement.analyses[item.id]?.results.isEmpty == true)
        let third = try #require(replacement.nextAnalysis(session: session))
        await replacement.analyze(third, engineName: "Fixture") { decision in assessment(decision) }
        replacement.setAnalysis(.idle, for: [item])
        #expect(!replacement.hasQueuedAnalysis)
        #expect(replacement.analyses[item.id]?.results.count == 1)
        replacement.remove(item)
        let empty = try await open()
        #expect(empty.games.isEmpty && empty.analyses.isEmpty)
    }

    @Test func cancellationFailureInvalidLineAndRetry() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game()
        library.confirmImport([item], analyze: true)
        let ticket = try #require(library.nextAnalysis(session: session))
        await library.analyze(ticket, engineName: "Fixture") { _ in throw CancellationError() }
        #expect(library.nextAnalysis(session: session) == ticket)
        // Only preparation jobs wait for tables. Screening uses the ordinary retry path.
        await library.analyze(ticket, engineName: "Fixture") { _ in throw LabError.unavailable }
        #expect(library.analysisProblem != nil && !library.needsPracticeTables)
        library.retryAnalysis()
        #expect(library.nextAnalysis(session: session) == ticket)
        await library.analyze(ticket, engineName: "Fixture") { _ in throw EngineProbe.Failure.disconnected }
        #expect(library.nextAnalysis(session: session) == nil)
        #expect(library.analysisProblem != nil)
        library.retryAnalysis()
        await library.analyze(ticket, engineName: "Fixture") { _ in
            Assessment(best: "e7e5", bestLine: ["e7e5", "e7e5"], playedLine: ["e7e5"],
                       verdict: "Invalid", detail: "", stable: false)
        }
        #expect(library.analysisProblem != nil)
        #expect(library.analyses[item.id]?.results.isEmpty == true)
        library.retryAnalysis()
        await library.analyze(ticket, engineName: "Fixture") { decision in assessment(decision) }
        #expect(library.analyses[item.id]?.results.count == 1)
    }

    @Test func staleDatabaseWriterCannotResurrectDeletedData() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game()
        library.confirmImport([item], analyze: true)
        let ticket = try #require(library.nextAnalysis(session: session))
        let revision = library.changeNumber
        let concurrent = try await open()
        concurrent.remove(item)
        await library.analyze(ticket, engineName: "Fixture") { decision in assessment(decision) }
        #expect(library.analysisProblem != nil && library.problem == library.analysisProblem)
        #expect(library.changeNumber == revision)
        #expect(library.analyses[item.id]?.results.isEmpty == true)
        let empty = try await open()
        #expect(empty.games.isEmpty && empty.analyses.isEmpty)
    }

    @Test func concurrentScreenersCommitBothPlies() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game()
        library.confirmImport([item], analyze: true)
        let revision = library.changeNumber
        let first = try #require(library.nextAnalysis(session: session))
        let second = try #require(library.nextAnalysis(session: session, excluding: [.game(item.id, first.ply)]))
        let sibling = Task {
            await library.analyze(second, engineName: "Second") { decision in
                #expect(library.changeNumber == revision)
                return assessment(decision)
            }
        }
        await library.analyze(first, engineName: "First") { assessment($0) }
        await sibling.value
        let reopened = try await open()
        for copy in [library, reopened] {
            #expect(copy.changeNumber == revision + 2)
            #expect(copy.analyses[item.id]?.results[first.ply]?.engine == "First")
            #expect(copy.analyses[item.id]?.results[second.ply]?.engine == "Second")
            #expect(copy.hasQueuedAnalysis && copy.analyses[item.id]?.pendingAnalysis(in: item) == [0, 2])
        }
    }

    @Test(arguments: ["edit", "delete", "quit"])
    func pendingCheckpointBeforeSynchronousChange(_ action: String) async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game()
        library.confirmImport([item], analyze: true)
        let revision = library.changeNumber
        let ticket = try #require(library.nextAnalysis(session: session))
        let exercise = Exercise.game(item.id, ticket.ply)
        // Queue the command on this actor before the writer can notify it.
        let command = Task {
            #expect(library.changeNumber == revision)
            #expect(library.analyses[item.id]?.results.isEmpty == true)
            switch action {
            case "edit": #expect(library.edit { $0.start(items: [exercise], minutes: 5) })
            case "delete": library.remove(item)
            default: library.finishPendingWrite()
            }
            #expect(library.changeNumber == revision + (action == "quit" ? 1 : 2))
        }
        await library.analyze(ticket, engineName: "Fixture") { assessment($0) }
        await command.value
        let reopened = try await open()
        for copy in [library, reopened] {
            #expect(copy.problem == nil && copy.analysisProblem == nil)
            #expect(copy.changeNumber == revision + (action == "quit" ? 1 : 2))
            if action == "delete" {
                #expect(copy.games.isEmpty && copy.analyses.isEmpty)
            } else {
                #expect(copy.analyses[item.id]?.results[ticket.ply] != nil)
                if action == "edit" { #expect(copy.practice.active?.current == exercise) }
            }
        }
    }

    @Test func batchPrioritizesNewestAndCanPauseAndResumeAll() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let first = try game(.white, name: "First")
        let older = LibraryGame(game: first.game, side: .white, imported: .distantPast)
        let recent = try game(.black, name: "Second")
        library.confirmImport([older, recent], analyze: true)
        #expect(library.nextAnalysis(session: session)?.gameID == recent.id)
        library.setAnalysis(.paused, for: [recent])
        #expect(library.nextAnalysis(session: session)?.gameID == older.id)
        library.setAnalysis(.paused, for: library.games)
        #expect(!library.hasQueuedAnalysis)
        let reopened = try await open()
        #expect(reopened.analyses.count == 2)
        #expect(!reopened.hasQueuedAnalysis)
        reopened.setAnalysis(.queued, for: reopened.games)
        #expect(reopened.nextAnalysis(session: session)?.gameID == recent.id)
    }

    @Test func thermalRecoveryStages() {
        var policy = AnalysisThermals()
        #expect(!policy.update(warm: false, hot: false, uptime: 0).reduced)
        let fair = policy.update(warm: true, hot: false, uptime: 1)
        #expect(fair.reduced && !fair.hold)
        #expect(policy.update(warm: false, hot: true, uptime: 2).hold)
        #expect(policy.update(warm: true, hot: false, uptime: 16).hold)
        let limited = policy.update(warm: false, hot: false, uptime: 17)
        #expect(limited.reduced && !limited.hold)
        #expect(!policy.update(warm: false, hot: false, uptime: 61).reduced)
        #expect(policy.update(warm: false, hot: true, uptime: 62).hold)
        #expect(policy.update(warm: false, hot: true, uptime: 74).hold)
        #expect(policy.update(warm: false, hot: false, uptime: 81).hold)
    }

    @Test func backgroundWorkOnlyWaitsForSleepHeatAndLowPowerMode() {
        #expect(AnalysisHold.reason(lowPower: false, hot: false, sleeping: false) == nil)
        #expect(AnalysisHold.reason(lowPower: true, hot: true, sleeping: true) == .sleeping)
        #expect(AnalysisHold.reason(lowPower: true, hot: false, sleeping: false) == .lowPower)
        #expect(AnalysisHold.reason(lowPower: false, hot: true, sleeping: false) == .hot)
        #expect(AnalysisHold.reason(lowPower: false, hot: false, sleeping: true) == .sleeping)
        #expect(AnalysisHold.reason(lowPower: true, hot: true, sleeping: false) == .hot)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realStockfishOfflineRestore() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = try await open()
        let item = try game()
        library.confirmImport([item], analyze: true)
        let engine = LocalEngine()
        #expect(library.nextAnalysis(engine: engine, hold: nil) == nil)
        try await engine.connect(URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])))
        #expect(library.nextAnalysis(engine: engine, hold: .lowPower) == nil)
        try await library.checkMove(1, in: item, using: engine)
        let ticket = try #require(library.nextAnalysis(engine: engine, hold: nil))
        #expect(ticket.ply == 3)
        await library.analyze(ticket, using: engine)
        for _ in 0..<2 {
            let reply = try #require(library.nextAnalysis(engine: engine, hold: nil))
            #expect(!item.playerPlies.contains(reply.ply))
            await library.analyze(reply, using: engine)
        }
        engine.disconnect()
        let reopened = try await open()
        let job = try #require(reopened.analyses[item.id])
        #expect(job.results.count == 2)
        #expect(job.results[3]?.assessment.verdict == "Forced mate")
        #expect(job.results[3]?.engine.hasPrefix("Stockfish") == true)
        #expect(GameReport(item: item, analysis: job).missing.isEmpty)
        #expect(!reopened.hasQueuedAnalysis)
    }
}

extension GameAnalysisTests {
    @Test func reversedCompletionsAndUnrelatedSavesKeepTheirTickets() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = try await open()
        let item = try game(), other = try game(name: "Second")
        lib.confirmImport([item], analyze: true)
        let first = try #require(lib.nextAnalysis(session: session))
        let second = try #require(lib.nextAnalysis(session: session, excluding: [.game(item.id, first.ply)]))
        #expect(first.ply != second.ply)
        await lib.analyze(first, engineName: "Fixture") { outer in
            lib.confirmImport([other], analyze: true)
            await lib.analyze(second, engineName: "Fixture") { assessment($0) }
            await lib.analyze(second, engineName: "Fixture") { _ in
                Issue.record("Reserved ply committed twice")
                throw CancellationError()
            }
            return assessment(outer)
        }
        let saved = try await open()
        #expect(saved.analyses[item.id]?.results.count == 2)
        #expect(saved.analyses[item.id]?.earlier == nil)
        #expect(saved.analyses[other.id]?.state == .queued)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realWorkerParityAndCancellationUnderLoad() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = LocalEngine(preferences: defaults)
        #expect(engine.workerCount == max(1, ProcessInfo.processInfo.activeProcessorCount - 2))
        engine.automatic = AnalysisProfile(.deep)
        #expect(engine.automatic.threads == 1)
        engine.automatic = AnalysisProfile(.standard)
        engine.workerCount = 1
        try await engine.connect(URL(fileURLWithPath: #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])))
        let item = try game()
        var baseline = [Int: Assessment]()
        for ply in item.playerPlies.reversed() {
            baseline[ply] = try await engine.reviewMove(item, ply: ply, kind: .screen, remote: false) { true }.assessment
        }
        let lib = try await open()
        lib.confirmImport([item], analyze: true)
        let pool = AnalysisPool()
        defer { pool.stop(); engine.disconnect() }
        engine.workerCount = min(2, LocalEngine.workerLimit)
        #expect(LocalEngine(preferences: defaults).workerCount == engine.workerCount)
        await pool.update(library: lib, engine: engine, hold: nil)
        let work = Array(pool.running.values)
        #expect(work.count == engine.workerCount && Set(work.map(\.ticket.ply)).count == work.count)
        await pool.update(library: lib, engine: engine, hold: nil, reduced: true)
        #expect(pool.running.count == work.count && work.allSatisfy { !$0.task.isCancelled })
        try await Task.sleep(for: .milliseconds(35))
        await pool.update(library: lib, engine: engine, hold: .hot)
        for task in work { await task.task.value }
        #expect(lib.analyses[item.id]?.results.isEmpty == true && pool.running.isEmpty)
        await pool.update(library: lib, engine: engine, hold: nil, reduced: true)
        #expect(pool.running.count == 1)
        for _ in 0..<(item.game.positions.count + item.game.moves.count) where lib.hasQueuedAnalysis {
            await pool.update(library: lib, engine: engine, hold: nil)
            let pending = pool.running
            let completed = pool.completions
            await pool.update(library: lib, engine: engine, hold: nil)
            // Terminal boards and cache hits can finish while the scheduler
            // selects other work. Keep every unfinished reservation intact.
            let retained = pending.count { slot, work in pool.running[slot]?.task == work.task }
            #expect(retained + pool.completions - completed == pending.count)
            #expect(pending.values.allSatisfy { !$0.task.isCancelled })
            for job in pending.values { await job.task.value }
        }
        let saved = try #require(lib.analyses[item.id])
        #expect(!lib.hasQueuedAnalysis && saved.earlier == nil)
        #expect(saved.results.mapValues(\.assessment) == baseline)
        #expect(GameReport(item: item, analysis: saved).missing.isEmpty)
    }
}

extension GameAnalysisTests {
    @Test func v15LibraryQueuesEachLegacyDecisionOnceAndPreservesReviews() async throws {
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = try game()
        var legacy = GameAnalysis(item)
        for ply in item.playerPlies {
            let d = try #require(Decision(.game(item.id, ply), library: [item]))
            var result = assessment(d)
            result.material = MaterialProbe(position: d.position, previous: d.previous).confirm(nil)
            let review = ReviewedMove(assessment: result, engine: "Old", checked: .distantPast)
            #expect(throws: EngineProbe.Failure.invalidResponse) {
                try legacy.record(review, at: ply, in: item, screening: true)
            }
            #expect(legacy.results[ply] == nil)
            try legacy.record(review, at: ply, in: item)
        }
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        json["requestedDetector"] = 2
        legacy = try JSONDecoder().decode(GameAnalysis.self, from: JSONSerialization.data(withJSONObject: json))
        let exercise = Exercise.game(item.id, 1)
        var saved = Practice()
        saved.scheduleReview(exercise, days: 3)
        let store = try LocalStore(file: file)
        try store.save(adding: [item.record], practice: JSONEncoder().encode(saved), revision: 0, analyses: [legacy])
        try Connection.transaction(path: file.path) { try $0.run("PRAGMA user_version=15") }

        let first = try await open()
        #expect(first.problem == nil && first.hasQueuedAnalysis)
        #expect(first.analyses[item.id]?.pending(in: item) == item.playerPlies)
        #expect(MaterialHistory(items: [item], analyses: first.analyses).screened == 0)
        let backup = try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("Before-v16-") })
        try Connection.transaction(path: backup.path) { db in
            let version = try db.number("PRAGMA user_version")
            #expect(version == 15)
            let count = try db.number("SELECT COUNT(*) FROM game_analysis")
            #expect(count == 1)
        }
        let ticket = try #require(first.nextAnalysis(session: session))
        await first.analyze(ticket, engineName: "Current") { self.assessment($0) }

        let resumed = try await open()
        #expect(MaterialHistory(items: [item], analyses: resumed.analyses).screened == 1)
        let next = try #require(resumed.nextAnalysis(session: session))
        #expect(next.ply != ticket.ply)
        await resumed.analyze(next, engineName: "Current") { self.assessment($0) }
        let reopened = try await open()
        let job = try #require(reopened.analyses[item.id])
        #expect(!reopened.hasQueuedAnalysis && job.pending(in: item).isEmpty)
        #expect(item.playerPlies.allSatisfy { job.results[$0]?.assessment.material?.detector == 15 })
        #expect(item.playerPlies.allSatisfy { job.earlier?[$0]?.first?.assessment.material?.detector == 2 })
        #expect(reopened.practice.dueDate(exercise) == saved.dueDate(exercise))
        #expect(reopened.games.first?.game.raw == item.game.raw)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("Before-v16-") }.count == 1)
    }
}
