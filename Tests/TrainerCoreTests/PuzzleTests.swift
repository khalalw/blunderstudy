import Foundation
import Testing
@testable import TrainerCore

struct PuzzleTests {
    private let clock = Date(timeIntervalSince1970: 1_790_000_000)

    private func sample(_ n: Int, opening: String = "e4 e5", witness: Bool = true,
                        stable: Bool = true, grade: Assessment.Grade = .miss,
                        detector: Int = MaterialReview.version) throws -> (LibraryGame, GameAnalysis) {
        let pgn = Data("""
        [Event "Synthetic \(n)"]
        [White "Student"]
        [Black "Example"]
        [TimeControl "600+5"]

        1.\(opening) 2.Nf3 1-0
        """.utf8)
        let game = try #require(PGN.parse(pgn).games.first)
        let item = LibraryGame(game: game, side: .white, imported: clock)
        let best = "b1c3", played = "g1f3"
        let proof = SearchWitness(discovery: best, best: [best], played: [played])
        let assessment = Assessment(best: best, bestLine: [best], playedLine: [played], verdict: "Fixture",
            detail: "", stable: stable, grade: grade, material: .init([], .clear, "Fixture", detector: detector),
            witness: witness ? proof : nil)
        var job = GameAnalysis(item)
        try job.record(.init(assessment: assessment, engine: "Fixture", checked: clock), at: 2, in: item)
        if witness && stable && grade == .miss {
            try job.recordPuzzle(.unique([.engine(gap: 250, runner: [played])]), at: 2, in: item)
        }
        return (item, job)
    }

    @Test func earlierPuzzleCanFinishButCannotBeDealtUntilRechecked() throws {
        let (item, old) = try sample(301, detector: MaterialReview.previousVersion)
        let (_, refreshed) = try sample(301)
        let previous = [item.id: old], current = [item.id: refreshed]
        let exercise = Exercise.game(item.id, 2)
        var practice = Practice()
        #expect(PersonalPuzzles(games: [item], analyses: previous, practice: practice, now: clock).items.isEmpty)
        #expect(PersonalPuzzles.solution(for: exercise, games: [item], analyses: previous) == nil)
        #expect(practice.plan(for: exercise, library: [item], analyses: previous) == nil)

        practice.scheduleReview(exercise, days: 1, now: clock.addingTimeInterval(-86400))
        // Persist the already-issued exercise before restoring its older proof.
        let issued = PersonalPuzzles(games: [item], analyses: current, practice: practice, now: clock)
        practice.startPuzzles(issued, count: 1)
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        let move = try #require(item.game.positions[2].parse("b1c3"))
        #expect(practice.plan(for: exercise, library: [item], analyses: previous)?.line == [move.uci])
        let answered = practice.playPuzzle(move, exercise: exercise, expectedPly: 0, seconds: 2,
                                           library: [item], analyses: previous, now: clock)
        #expect(answered)
        #expect(practice.answer?.score == .sound)
        let due = try #require(practice.dueDate(exercise))
        practice.finish()
        #expect(practice.availableReviews(in: [item], analyses: previous, now: due, dueOnly: true).isEmpty)
        #expect(practice.availableReviews(in: [item], analyses: current, now: due, dueOnly: true) == [exercise])
        #expect(practice.dueDate(exercise) == due && practice.attempts.count == 1)
    }

    @MainActor @Test func deferredAnswerInNewestTenLetsOlderGamesFinishThenReleasesUpgrade() async throws {
        let (item, current) = try sample(820)
        var (_, outdated) = try sample(820, detector: MaterialReview.previousVersion)
        let exercise = Exercise.game(item.id, 2)
        let issued = [item.id: current]
        var practice = Practice()
        practice.startPuzzles(PersonalPuzzles(games: [item], analyses: issued, practice: practice, now: clock), count: 1)
        let answer = try #require(item.game.positions[2].parse("d2d4"))
        try #require(practice.playPuzzle(answer, exercise: exercise, expectedPly: 0, seconds: 2,
                                         library: [item], analyses: issued, now: clock) == true)
        let request = try #require(practice.active?.run?.requestID)
        try #require(practice.resolvePuzzle(request, check: nil, library: [item], analyses: issued, now: clock) == true)
        let attempt = try #require(practice.answer?.id)
        practice.finish()

        let others = try (1...10).map { i in
            LibraryGame(game: try sample(820 + i).0.game, side: .white, imported: clock.addingTimeInterval(-Double(i)))
        }
        let oldest = try #require(others.last)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item] + others, analyze: true)
        library.setAnalysis(.paused, for: Array(others.dropLast()))
        let opening = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["e2e4"], verdict: "",
                                 detail: "", stable: true, material: .init([], .clear, "Fixture"))
        let first = ReviewedMove(assessment: opening, engine: "Fixture", checked: clock)
        let reply = GameReportTests().move(played: "e7e5", best: "e7e5", before: 500, after: 500)
        try outdated.record(first, at: 0, in: item)
        outdated.set(.queued, batch: library.analysisBatch)
        try #require(library.save(practice, jobs: [outdated]))
        let session = UUID()
        func phase() -> AnalysisPhase? {
            .current(games: library.games, analyses: library.analyses, reporting: [], reviewSources: library.reviewSources)
        }
        #expect(phase() == .recent && library.gameAnalysisActive)
        // The opponent's reply shares board 2 with the protected upgrade.
        let drafts = await library.candidates(session: session, now: clock).select(local: [0, 1, 2, 3], remote: [],
            worker: nil, allowed: [.screen], starting: 0, reserved: [], drawing: [], preparing: []).work
        #expect(drafts.map { $0.2.ply } == [1, 2])
        try outdated.recordReply(reply, at: 1, in: item, screening: true)
        library.checkpoint([outdated])
        #expect(phase() == .players && library.nextAnalysis(session: session)?.gameID == oldest.id)
        var other = try #require(library.analyses[oldest.id])
        try other.record(first, at: 0, in: oldest, screening: true)
        try other.record(try #require(current.results[2]), at: 2, in: oldest, screening: true)
        library.checkpoint([other])
        #expect(phase() == .replies && library.nextAnalysis(session: session)?.ply == 1)
        try other.recordReply(reply, at: 1, in: oldest, screening: true)
        library.checkpoint([other])
        #expect(library.hasQueuedAnalysis && !library.gameAnalysisActive && phase() == nil)
        #expect(library.nextAnalysis(session: session) == nil)
        #expect(library.analyses[item.id]?.results[2]?.stale == true && library.practice.active == nil)

        // Stepping through the game publishes both replay records without
        // changing the outstanding answer. Grading it edits the same attempt.
        let revision = library.practiceChangeNumber
        library.sawDecision(.game(item.id, 0))
        library.revealedSolution(.game(item.id, 0))
        #expect(library.practiceChangeNumber == revision + 2)
        #expect(library.reviewSources == [item.id: [2]])

        let check = Assessment(best: "b1c3", bestLine: ["b1c3"], playedLine: [answer.uci],
                               verdict: "", detail: "", stable: true, grade: .sound)
        try #require(library.edit {
            $0.recordDeferredPuzzle(check, for: attempt, library: library.games, analyses: library.analyses)
        })
        #expect(library.practice.attempts.count == 1 && library.reviewSources.isEmpty)
        #expect(library.gameAnalysisActive && phase() == .recent)
        let ticket = try #require(library.nextAnalysis(session: session))
        #expect(ticket.gameID == item.id && ticket.ply == 2 && library.validScreen(ticket, nil))
    }

    @Test func personalFollowUpRequiresAgreementAndIndependentProof() throws {
        let (item, original) = try sample(77)
        var job = original
        let exercise = Exercise.game(item.id, 2)
        let root = item.game.positions[2]
        let line = ["b1c3", "b8c6", "g1f3", "g8f6", "f1c4"]
        let result = Assessment(best: line[0], bestLine: line, playedLine: ["g1f3"], verdict: "", detail: "",
            stable: true, grade: .miss, material: .init([], .clear, "Fixture"),
            witness: SearchWitness(discovery: line[0], best: line, played: ["g1f3"]))
        try job.record(.init(assessment: result, engine: "Fixture", checked: clock), at: 2, in: item)
        try job.recordPuzzle(.unique([.engine(gap: 350, runner: ["g1f3"])]), at: 2, in: item)
        func ticket() -> AnalysisTicket? {
            PersonalPuzzles.nextCheck(games: [item], analyses: [item.id: job], practice: Practice(),
                                      session: UUID(), now: clock, excluding: [])
        }
        #expect(ticket()?.ply == 2)
        #expect(job.puzzlePlan(at: 2, root: root)?.line == ["b1c3"])
        #expect(throws: EngineProbe.Failure.self) {
            try job.recordFollowUps([.engine(gap: 200, runner: ["f1c4"])], at: 2, in: item)
        }
        var stopped = job
        try stopped.recordFollowUps([], at: 2, in: item)
        #expect(stopped.puzzlePlan(at: 2, root: root)?.line == ["b1c3"])
        try job.recordFollowUps([.engine(gap: 420, runner: ["f1c4"])], at: 2, in: item)
        #expect(ticket() == nil)
        let restored = try JSONDecoder().decode(GameAnalysis.self, from: JSONEncoder().encode(job))
        #expect(restored.validate(in: item))
        let jobs = [item.id: restored]
        var practice = Practice()
        let deck = PersonalPuzzles(games: [item], analyses: jobs, practice: practice, now: clock, combinationsOnly: true)
        #expect(deck.items == [exercise])
        practice.startPuzzles(deck, count: 1)
        #expect(practice.plan(for: exercise, library: [item], analyses: jobs)?.line == Array(line.prefix(3)))
        #expect(practice.playPuzzle(try #require(root.parse("b1c3")), exercise: exercise, expectedPly: 0,
                                    seconds: 1, library: [item], analyses: jobs))
        #expect(practice.answer == nil && practice.active?.run?.ply == 2)
        let next = try #require(root.replay(Array(line.prefix(2)))?.last?.position)
        #expect(practice.playPuzzle(try #require(next.parse("g1f3")), exercise: exercise, expectedPly: 2,
                                    seconds: 1, library: [item], analyses: jobs))
        #expect(practice.answer?.score == .sound)
        try job.record(.init(assessment: result, engine: "Fixture", checked: clock), at: 2, in: item)
        #expect(job.puzzleFollowUps?[2] == nil)
    }

    @Test func personalMateFilterRequiresTheProvenLineToReachMate() throws {
        let data = Data("[White \"Student\"]\n[Black \"Example\"]\n[TimeControl \"600+5\"]\n\n1.e4 e5 2.Bc4 d6 3.Nf3 1-0".utf8)
        let game = try #require(PGN.parse(data).games.first)
        let item = LibraryGame(game: game, side: .white, imported: clock)
        let line = ["d1h5", "b8c6", "h5f7"]
        let runner = PuzzleCheck.Step.engine(gap: 350, runner: ["g1f3"])
        for complete in [false, true] {
            var job = GameAnalysis(item)
            var result = Assessment(best: line[0], bestLine: line, playedLine: ["g1f3"], verdict: "", detail: "",
                stable: true, grade: .miss, material: .init([], .clear, "Fixture"),
                witness: SearchWitness(discovery: line[0], best: complete ? line : [line[0]], played: ["g1f3"]))
            result.mateOpportunity = line
            try job.record(.init(assessment: result, engine: "Fixture", checked: clock), at: 4, in: item)
            try job.recordPuzzle(.unique(complete ? [runner, runner] : [runner]), at: 4, in: item)
            let puzzles = PersonalPuzzles(games: [item], analyses: [item.id: job], practice: Practice(), now: clock, skill: .mate)
            #expect(puzzles.ready == (complete ? 1 : 0))
        }
    }

    @Test func puzzleSearchWaitsForBothNewEvidenceAndItsCooldown() {
        let start = ContinuousClock.now
        var search = PuzzleSearch()
        #expect(search.due(revision: 1, at: start))
        search.searched(revision: 1, found: false, at: start)
        #expect(!search.due(revision: 2, at: start + .seconds(2)))
        #expect(!search.due(revision: 1, at: start + .seconds(30)))
        #expect(search.due(revision: 2, at: start + .seconds(3)))
        search.searched(revision: 2, found: true, at: start + .seconds(3))
        #expect(!search.due(revision: 2, at: start + .seconds(5)))
        search.finished(at: start + .seconds(12))
        #expect(!search.due(revision: 3, at: start + .seconds(12)))
        #expect(search.due(revision: 3, at: start + .seconds(15)))
    }

    @MainActor @Test func onlyOneMacSlotChecksFinishedGamesDuringBothOlderPhases() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let games = try (0..<24).map { i in
            LibraryGame(game: try sample(900 + i).0.game, side: .white, imported: clock.addingTimeInterval(Double(i)))
        }
        library.confirmImport(games, analyze: true)
        let session = UUID()
        let plan = BatchPlan(startedAt: .distantPast, stopAt: nil, hourlyUSDMills: 0, budgetUSDCents: 0,
                             allowCompletedGames: true, persistent: true)
        func refill(preparing: Set<String> = []) async -> (work: [AnalysisCandidates.Assignment], searched: Bool) {
            await library.candidates(session: session, now: clock).select(local: [0, 1, 2], remote: Array(3..<27),
                worker: plan, allowed: Set(AnalysisPool.Kind.allCases), starting: 0,
                reserved: [], drawing: [], preparing: preparing)
        }
        let opening = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["e2e4"], verdict: "",
                                 detail: "", stable: true, material: .init([], .clear, "Fixture"))
        let first = ReviewedMove(assessment: opening, engine: "Fixture", checked: clock)
        let second = try #require(try sample(900).1.results[2])
        let reply = GameReportTests().move(played: "e7e5", best: "e7e5", before: 500, after: 500)
        func save(_ item: LibraryGame, finish: Bool) throws {
            var job = try #require(library.analyses[item.id])
            try job.record(first, at: 0, in: item, screening: true)
            try job.record(second, at: 2, in: item, screening: true)
            if finish { try job.recordReply(reply, at: 1, in: item, screening: true) }
            library.checkpoint([job])
        }
        // Even a newer idle personal miss is ineligible while its reply is missing.
        let partial = LibraryGame(game: try sample(960).0.game, side: .white, imported: clock.addingTimeInterval(100))
        library.confirmImport([partial])
        library.checkpoint([GameAnalysis(partial)])
        try save(partial, finish: false)
        for item in games.suffix(9) { try save(item, finish: true) }
        let recent = await refill()
        #expect(!recent.searched && recent.work.allSatisfy { $0.1 == .screen })
        try save(games[14], finish: true)
        let revision = library.puzzleInputsRevision
        for phase in [AnalysisPhase.players, .replies] {
            let jobs = library.candidates(session: session, now: clock)
            #expect(jobs.screeningQueue.stage == phase)
            let shared = await refill()
            let puzzles = shared.work.filter { $0.1 == .puzzle }
            #expect(shared.searched && puzzles.count == 1)
            let puzzle = try #require(puzzles.first)
            #expect(puzzle.0 < 3 && puzzle.2.gameID == games[23].id)
            #expect(library.validPreparation(puzzle.2, nil, puzzle: true))
            #expect(!library.validPreparation(puzzle.2, nil))
            #expect(shared.work.count == 27 && shared.work.count { $0.1 == .screen } == 26)
            let busy = await refill(preparing: [puzzle.2.gameID])
            #expect(!busy.searched && busy.work.allSatisfy { $0.1 == .screen })
            if phase == .players {
                for item in games.prefix(14) { try save(item, finish: false) }
                #expect(library.puzzleInputsRevision == revision)
            }
        }
    }

    @MainActor @Test func newestGameHoldsPuzzleChecksEvenWhileWaitingForDrafts() async throws {
        let (item, checked) = try sample(555)
        let (other, original) = try sample(556, opening: "d4 d5")
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item, other])
        var pending = original
        try pending.record(try #require(original.results[2]), at: 2, in: other)
        library.checkpoint([pending])
        let session = UUID()
        func snapshot() -> AnalysisCandidates { library.candidates(session: session, now: clock) }
        let puzzle = try #require(snapshot().puzzle(skipping: []))
        #expect(library.validPreparation(puzzle, nil))

        var job = checked
        let opening = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["e2e4"], verdict: "",
                                 detail: "", stable: true, material: .init([], .clear, "Fixture"))
        try job.record(.init(assessment: opening, engine: "Fixture", checked: clock), at: 0, in: item)
        job.set(.queued)
        library.checkpoint([job])
        let candidates = snapshot()
        #expect(job.pendingAnalysis(in: item) == [1])
        #expect(!library.validPreparation(puzzle, nil))
        #expect(candidates.puzzle(skipping: []) == nil)
        #expect(PersonalPuzzles.solution(for: .game(item.id, 2), games: library.games, analyses: library.analyses) != nil)
        for start in AnalysisPool.Kind.allCases.indices {
            let work = await candidates.select(local: [0, 1], remote: [], worker: nil,
                allowed: Set(AnalysisPool.Kind.allCases), starting: start, reserved: [],
                drawing: [.game(item.id, 1)], preparing: []).work
            #expect(work.count == 1 && work[0].1 == .screen && work[0].2.ply == 2)
        }
        let waiting = await candidates.select(local: [0], remote: [], worker: nil,
            allowed: Set(AnalysisPool.Kind.allCases), starting: 0, reserved: [],
            drawing: [.game(item.id, 1), .game(item.id, 2)], preparing: []).work
        #expect(waiting.isEmpty)

        library.setAnalysis(.paused, for: [item])
        #expect(snapshot().puzzle(skipping: []) == puzzle)
        library.setAnalysis(.queued, for: [item])
        #expect(snapshot().puzzle(skipping: []) == nil)
        var resumed = try #require(library.analyses[item.id])
        let reply = GameReportTests().move(played: "e7e5", best: "e7e5", before: 500, after: 500)
        try resumed.recordReply(reply, at: 1, in: item, screening: true)
        library.checkpoint([resumed])
        #expect(!library.gameAnalysisActive && snapshot().puzzle(skipping: []) == puzzle)
        #expect(library.validPreparation(puzzle, nil))
    }

    @MainActor @Test(arguments: [false, true])
    func puzzlePreparationYieldsOnlyWhileTheLabIsOnScreen(end: Bool) async throws {
        try await OfflineAnalysisCoverageTests().withEngine { engine, folder in
            let library = Library()
            await library.open(file: folder.appendingPathComponent("practice.sqlite"))
            let (game, checked) = try sample(559)
            library.confirmImport([game])
            var pending = checked
            try pending.record(try #require(checked.results[2]), at: 2, in: game)
            library.checkpoint([pending])
            try #require(library.startLab(try LabTests().sample()))
            let run = try #require(library.standaloneLab)
            engine.workerCount = 1
            let pool = AnalysisPool()
            defer { pool.stop() }
            let hold = folder.appendingPathComponent("simulator.hold")
            try Data().write(to: hold)
            func refill() async {
                await pool.update(library: library, engine: engine, hold: nil, mixed: false,
                                  episodes: false, recheckWitnesses: false, now: clock)
            }

            await refill()
            let ticket = try #require(library.nextPuzzle(engine: engine, now: clock))
            let work = try #require(pool.running[0])
            #expect(work.kind == .puzzle && work.ticket == ticket)
            try await waitForSearch(in: folder)
            library.labOnScreen = true
            await refill()
            #expect(work.task.isCancelled && pool.running.isEmpty)
            await work.task.value
            #expect(library.nextPuzzle(engine: engine, now: clock) == nil)
            #expect(!library.validPreparation(ticket, engine, puzzle: true))
            #expect(!library.leaveLab(UUID(), end: end) && library.labBlocksBackgroundWork)

            try FileManager.default.removeItem(at: hold)
            try #require(library.leaveLab(run.token, end: end))
            #expect(library.hasPausedLab == !end && !library.labBlocksOtherPractice)
            #expect(library.validPreparation(ticket, engine, puzzle: true))
            await refill()
            let resumed = try #require(pool.running[0])
            #expect(resumed.ticket == ticket)
            await resumed.task.value
            #expect(library.analyses[game.id]?.puzzleChecks?[2] != nil && library.puzzleProblem == nil)
        }
    }

    private func waitForSearch(in folder: URL) async throws {
        let started = folder.appendingPathComponent("simulator.searching")
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: started.path) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: started.path))
    }

    @MainActor @Test func gameWorkPreemptsPuzzleVerificationAndRespectsManualPause() async throws {
        try await OfflineAnalysisCoverageTests().withEngine { engine, folder in
            let library = Library()
            await library.open(file: folder.appendingPathComponent("test.sqlite"))
            let (item, checked) = try sample(557)
            let (other, _) = try sample(558, opening: "d4 d5")
            library.confirmImport([item, other])
            var pending = checked
            try pending.record(try #require(checked.results[2]), at: 2, in: item)
            library.checkpoint([pending])
            engine.workerCount = 1
            let pool = AnalysisPool()
            defer { pool.stop() }
            let hold = folder.appendingPathComponent("simulator.hold")
            try Data().write(to: hold)
            func update(puzzles: Bool = true) async {
                await pool.update(library: library, engine: engine, hold: nil, puzzles: puzzles,
                                  mixed: false, episodes: false, recheckWitnesses: false, now: clock)
            }
            await update()
            let work = try #require(pool.running[0])
            try #require(work.kind == .puzzle)
            try await waitForSearch(in: folder)
            library.setAnalysis(.queued, for: [other])
            await update()
            #expect(work.task.isCancelled && pool.running[0]?.kind == .screen)
            await work.task.value
            #expect(library.analyses[item.id]?.puzzleChecks?[2] == nil && library.puzzleProblem == nil)
            library.setAnalysis(.paused, for: [other])
            await update(puzzles: false)
            #expect(pool.running.isEmpty)
            await update()
            #expect(pool.running[0]?.kind == .puzzle)
        }
    }

    @Test func legacyMissNeedsSeparateSingleSolutionEvidence() throws {
        let (item, checked) = try sample(555)
        let review = try #require(checked.results[2])
        var job = checked
        let exercise = Exercise.game(item.id, 2)
        try job.record(review, at: 2, in: item)
        #expect(PersonalPuzzles.candidate(exercise, item: item, job: job))
        #expect(!PersonalPuzzles.verified(exercise, item: item, job: job))
        let ticket = PersonalPuzzles.nextCheck(games: [item], analyses: [item.id: job], practice: Practice(),
                                               session: UUID(), now: clock, excluding: [])
        #expect(ticket?.ply == 2)
        for check: PuzzleCheck in [.unique([]), .unique([.forced]), .unique([.engine(gap: 200, runner: ["g1f3"])]),
                                    .unique([.engine(gap: 450, runner: ["b1c3"])]),
                                    .unique([.engine(gap: 450, runner: ["a1a8"])])] {
            #expect(!check.valid(at: item.game.positions[2], solution: review.assessment))
        }
        try job.recordPuzzle(.withheld, at: 2, in: item)
        #expect(!PersonalPuzzles.verified(exercise, item: item, job: job))
        #expect(job.results[2]?.assessment == review.assessment)
        #expect(PersonalPuzzles.nextCheck(games: [item], analyses: [item.id: job], practice: Practice(),
                                          session: UUID(), now: clock, excluding: []) == nil)
    }

    @Test func multipleWinningMovesOrIncompleteTablesExcludeThePuzzle() throws {
        let board = try Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1")
        var results = Dictionary(uniqueKeysWithValues: board.legalMoves.map { ($0, LabOutcome.draw) })
        let first = board.legalMoves[0], other = board.legalMoves[1]
        func unique() -> Bool {
            PuzzleCheck.unique(LabChoices(before: .win, results: results, principal: first), at: board, move: first)
        }
        results[first] = .win
        #expect(unique())
        results[other] = .win
        #expect(!unique())
        results[other] = nil
        #expect(!unique())
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realOpeningHasOtherGoodMoves() async throws {
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])))
        defer { engine.disconnect() }
        let root = try LabLine(start: Position())
        let assessment = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["f2f3"], verdict: "",
            detail: "", stable: true, grade: .miss,
            witness: SearchWitness(discovery: "e2e4", best: ["e2e4"], played: ["f2f3"]))
        let plan = try #require(PuzzlePlan(root: root.board, solution: assessment))
        let result = try await engine.verifyPuzzle(root, plan: plan)
        #expect(!result.accepted)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realFollowUpsStopAtChoiceAndContinueToMate() async throws {
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])))
        defer { engine.disconnect() }
        func extensionCount(_ start: Position, _ line: [String]) async throws -> Int {
            let base = try #require(PuzzlePlan(root: start, best: [line[0]], earlier: [line[0]]))
            let solution = Assessment(best: line[0], bestLine: line, playedLine: [], verdict: "",
                detail: "", stable: true, grade: .miss,
                witness: SearchWitness(discovery: line[0], best: line, played: []))
            return try await engine.puzzleFollowUps(LabLine(start: start), base: base, solution: solution).count
        }
        let choice = try await extensionCount(Position(), ["e2e4", "e7e5", "g1f3"])
        #expect(choice == 0)
        let mate = try await extensionCount(Position(fen: "5r1k/6pp/4Q2N/8/8/q7/5PPP/6K1 w - - 0 2"),
                                            ["e6g8", "f8g8", "h6f7"])
        #expect(mate == 1)
    }

    @Test func onlyVerifiedDecisionsAndDistinctBoards() throws {
        let pairs = try [sample(1), sample(2), sample(3, opening: "d4 d5", witness: false),
                         sample(4, opening: "e3 e6", stable: false), sample(5, opening: "d3 e6", grade: .sound)]
        let games = pairs.map(\.0)
        let jobs = Dictionary(uniqueKeysWithValues: pairs.map { ($0.0.id, $0.1) })
        let deck = PersonalPuzzles(games: games, analyses: jobs, practice: Practice(), now: clock)
        #expect(deck.ready == 1 && deck.items.count == 1 && deck.fresh == 1)
        var practice = Practice()
        practice.scheduleReview(.game(games[0].id, 2), days: 1, now: clock)
        #expect(PersonalPuzzles(games: games, analyses: jobs, practice: practice, now: clock).items.isEmpty)
        let due = PersonalPuzzles(games: games, analyses: jobs, practice: practice, now: clock.addingTimeInterval(86400))
        #expect(due.due == 1 && due.items == [.game(games[0].id, 2)])
    }

    @Test func savedSolutionGradesOfflineAndPersistsOnce() throws {
        let (item, job) = try sample(9)
        let games = [item], jobs = [item.id: job]
        let exercise = Exercise.game(item.id, 2)
        var practice = Practice()
        practice.scheduleReview(exercise, days: 1, now: clock.addingTimeInterval(-86400))
        let deck = PersonalPuzzles(games: games, analyses: jobs, practice: practice, now: clock)
        practice.startPuzzles(deck, count: 1)
        let solution = try #require(PersonalPuzzles.solution(for: exercise, games: games, analyses: jobs))
        let best = try #require(item.game.positions[2].parse(solution.best))
        #expect(practice.answer == nil)
        let accepted = practice.submit(best, library: games, analyses: jobs, now: clock)
        #expect(accepted)
        let graded = try #require(practice.answer?.assessment)
        #expect(graded.grade == .sound && graded.stable && graded.verdict == "Best move")
        #expect(graded.playedLine == solution.bestLine && graded.witness == nil && graded.material == nil)
        #expect(solution.grade == .miss && graded.playedLine != solution.playedLine)
        let due = try #require(practice.dueDate(exercise))
        #expect(due > clock)
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        let duplicate = practice.submit(best, library: games, analyses: jobs, now: clock)
        #expect(!duplicate && practice.attempts.count == 1 && practice.dueDate(exercise) == due)
        #expect(practice.answer?.assessment == graded)
    }

    @Test func alternativesAndMissingProofNeverEarnInstantCredit() throws {
        let (item, job) = try sample(10)
        let (_, unverified) = try sample(10, witness: false)
        let games = [item], jobs = [item.id: job]
        let deck = PersonalPuzzles(games: games, analyses: jobs, practice: Practice(), now: clock)
        for (move, analysis) in [("g1f3", job), ("b1c3", unverified)] {
            var practice = Practice()
            practice.startPuzzles(deck, count: 1)
            let answer = try #require(item.game.positions[2].parse(move))
            practice.submit(answer, library: games, analyses: [item.id: analysis], now: clock)
            #expect(practice.answer != nil && practice.answer?.assessment == nil)
        }
    }

    @Test func replacementAndPausePreservePuzzleMode() throws {
        let pairs = try [sample(1), sample(2, opening: "d4 d5"), sample(3, opening: "c4 e5")]
        let games = pairs.map(\.0)
        let jobs = Dictionary(uniqueKeysWithValues: pairs.map { ($0.0.id, $0.1) })
        var practice = Practice()
        let deck = PersonalPuzzles(games: games, analyses: jobs, practice: practice, now: clock)
        practice.startPuzzles(deck, count: 2)
        let original = try #require(practice.active)
        #expect(original.items.count == 2 && original.puzzleSet != nil)
        let changed = practice.replaceRemembered(library: games, analyses: jobs, now: clock)
        let replacement = try #require(practice.active?.current)
        #expect(changed && !original.items.contains(replacement))
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        #expect(practice.active?.puzzleSet == original.puzzleSet)
        let current = try #require(practice.active?.current)
        let decision = try #require(Decision(current, library: games))
        practice.submit(decision.example, library: games, now: clock)
        let answer = try #require(practice.answer)
        #expect(answer.puzzleSet == original.puzzleSet)
        let assessment = try #require(jobs[current.gameID ?? ""]?.results[2]?.assessment)
        practice.record(assessment, for: answer.id, library: games)
        #expect(practice.dueDate(current) == clock.addingTimeInterval(86400))
        practice.advance()
        #expect(practice.active?.cursor == 1)
        let next = try #require(practice.active?.current)
        practice.skipUnavailablePuzzle(next)
        #expect(practice.active?.current == nil && practice.attempts.count == 1)
    }

    @MainActor @Test func backgroundTimeoutRetriesOnce() async throws {
        let (game, _) = try sample(8)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([game], analyze: true)
        let ticket = try #require(library.nextAnalysis(session: UUID()))
        var attempts = 0
        await library.analyze(ticket, engineName: "Fixture") { decision in
            attempts += 1
            if attempts == 1 { throw EngineProbe.Failure.timedOut }
            let move = decision.example.uci
            return Assessment(best: move, bestLine: [move], playedLine: [move], verdict: "Fixture",
                detail: "", stable: true, grade: .sound, material: .init([], .clear, "Fixture"))
        }
        #expect(attempts == 2 && library.analysisProblem == nil)
        #expect(library.analyses[game.id]?.results.count == 1)
    }

    @Test func corruptedWitnessCannotCreatePuzzle() throws {
        let (game, job) = try sample(1)
        var assessment = try #require(job.results[2]?.assessment)
        assessment.witness = SearchWitness(discovery: assessment.best, best: [assessment.best, "b1c3"], played: ["g1f3"])
        var copy = job
        #expect(throws: EngineProbe.Failure.self) {
            try copy.record(.init(assessment: assessment, engine: "Fixture", checked: clock), at: 2, in: game)
        }
    }

    @Test func legalExchangeUsesRecapturesAndPins() throws {
        // The pawn recaptures a knight. Giving up a queen for it still costs six points.
        let queen = try Position(fen: "k7/8/5n2/7Q/6P1/8/8/4K3 w - - 0 1")
        #expect(queen.immediateThreats(to: 39).isEmpty)
        #expect(queen.exchangeThreats(to: 39).map(\.uci) == ["f6h5"])
        let bishop = try Position(fen: "k7/8/5n2/7B/6P1/8/8/4K3 w - - 0 1")
        #expect(bishop.exchangeThreats(to: 39).isEmpty)
        let pinned = try Position(fen: "4k3/4n3/8/5Q2/8/8/3P4/K3R3 w - - 0 1")
        #expect(pinned.exchangeThreats(to: 37).isEmpty)
        let pinnedDefender = try Position(fen: "k5r1/8/5n2/7B/6P1/8/8/6K1 w - - 0 1")
        #expect(pinnedDefender.exchangeThreats(to: 39).map(\.uci) == ["f6h5"])
    }

    @Test func moveComparisonBackfillKeepsSavedEvidenceAndHonorsStop() throws {
        let (item, saved) = try sample(10)
        var job = saved
        let result = Assessment(best:"e2e4", bestLine:["e2e4"], playedLine:["e2e4"], verdict:"Fixture",
                                detail:"", stable:true, grade:.sound, material:.init([], .clear, "Fixture"))
        try job.record(.init(assessment:result, engine:"Fixture", checked:clock), at:0, in:item)
        let raw = try JSONEncoder().encode(job)
        var object = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        object.removeValue(forKey:"requestedComparisons")
        var results = try #require(object["results"] as? [String:[String:Any]])
        for key in results.keys { results[key]?.removeValue(forKey: "compared") }
        object["results"] = results
        var legacy = try JSONDecoder().decode(GameAnalysis.self, from: JSONSerialization.data(withJSONObject:object))
        #expect(legacy.pending(in: item) == [0, 2])
        let queued = legacy.queueUpgrade(in: item)
        #expect(queued && legacy.state == .queued && legacy.results[2]?.assessment.witness != nil)
        legacy.set(.idle)
        let stopped = legacy.queueUpgrade(in: item)
        #expect(!stopped && legacy.state == .idle)
    }

    @Test func upgradeOnceWithoutResumingPausedOrCancelledGames() throws {
        let (item, saved) = try sample(6)
        var job = saved
        let result = Assessment(best:"e2e4", bestLine:["e2e4"], playedLine:["e2e4"], verdict:"Fixture",
                                detail:"", stable:true, grade:.sound, material:.init([], .clear, "Fixture"))
        try job.record(.init(assessment:result, engine:"Fixture", checked:clock), at:0, in:item)
        let raw = try JSONEncoder().encode(job)
        var object = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        object.removeValue(forKey:"requestedDetector")
        var results = try #require(object["results"] as? [String:[String:Any]])
        for key in results.keys {
            var assessment = try #require(results[key]?["assessment"] as? [String:Any])
            var review = try #require(assessment["material"] as? [String:Any])
            review["detector"] = 1
            assessment["material"] = review
            results[key]?["assessment"] = assessment
        }
        object["results"] = results
        var legacy = try JSONDecoder().decode(GameAnalysis.self, from: JSONSerialization.data(withJSONObject:object))
        #expect(legacy.validate(in:item))
        let requested = legacy.queueUpgrade(in:item)
        #expect(requested && legacy.state == .queued && legacy.results.count == 2)
        legacy.set(.paused)
        let paused = legacy.queueUpgrade(in:item)
        #expect(!paused && legacy.state == .paused)
        legacy.set(.idle)
        let stopped = legacy.queueUpgrade(in:item)
        #expect(!stopped && legacy.state == .idle)
    }
}
