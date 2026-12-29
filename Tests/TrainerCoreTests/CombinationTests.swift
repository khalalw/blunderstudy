import Testing
import Foundation
@testable import TrainerCore

struct CombinationTests {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    let line = ["e2e8", "a8e8", "e1e8"]

    @Test func shortMatesRequireEveryDefenseAndAnAvoidableLoss() throws {
        let fen = "r5k1/5ppp/8/8/1q6/8/4R3/4R1K1 b - - 0 1"
        let turn = try LabLine(start: Position(fen: fen))
        let miss = try #require(turn.board.parse("Qb3"))
        let defense = try #require(turn.board.parse("Qxe1+"))
        let alsoLoses = try #require(turn.board.parse("Qc4"))
        #expect(turn.mateAssessment(move: miss, solution: defense, verified: false) == nil)
        #expect(turn.mateAssessment(move: miss, solution: alsoLoses, verified: true) == nil)
        let result = try #require(turn.mateAssessment(move: miss, solution: defense, verified: true))
        #expect(result.grade == .miss && result.puzzleFeedback == .allowsMate)
        #expect(result.playedLine == [miss.uci] + line)
        #expect(Decision.validate(result, on: turn.board, for: miss))
        let after = try LabLine(start: turn.board, moves: [miss])
        let attack = try #require(after.board.parse("Re8+"))
        #expect(after.matingReply() == .consequence(attack, .allowsMate))
        let alternative = try #require(after.board.parse("Ra2"))
        let win = try #require(after.mateAssessment(move: attack, solution: alternative, verified: false))
        #expect(win.grade == .sound && win.playedLine == line && win.witness == nil)
        let escape = try LabLine(start: Position(fen: "r5k1/5pp1/7p/8/8/1q6/4R3/4R1K1 w - - 0 1"))
        #expect(escape.matingReply() == nil)
        let unknown = try LabLine(start: Position(fen: fen.replacingOccurrences(of: "0 1", with: "96 1")))
        #expect(unknown.mateAssessment(move: miss, solution: defense, verified: true) == nil)
    }

    @Test func verifiedPersonalPuzzleGradesAMatingReplyAndRetryOffline() throws {
        let data = Data("""
        [SetUp "1"]
        [FEN "r5k1/5ppp/8/8/1q6/8/4R3/4R1K1 b - - 0 1"]
        [TimeControl "600+5"]

        1... Qc4 2. Re8+ Rxe8 3. Rxe8# 1-0
        """.utf8)
        let game = try #require(PGN.parse(data).games.first)
        let item = LibraryGame(game: game, side: .black, imported: now.addingTimeInterval(-200000))
        let best = "b4e1"
        let witness = SearchWitness(discovery: best, best: [best], played: ["b4c4"])
        let result = Assessment(best: best, bestLine: [best], playedLine: ["b4c4"], verdict: "Fixture", detail: "",
                                stable: true, grade: .miss, material: .init([], .clear, "Fixture"), witness: witness)
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: now), at: 0, in: item)
        try job.recordPuzzle(.unique([.engine(gap: 900, runner: ["b4c4"])]), at: 0, in: item)
        let jobs = [item.id: job]
        var p = Practice()
        p.startPuzzles(PersonalPuzzles(games: [item], analyses: jobs, practice: p, now: now), count: 1)
        let exercise = try #require(p.active?.current)
        try play("Qb3", 0, &p, [item], jobs, exercise)
        let answer = try #require(p.answer)
        #expect(answer.score == .miss && answer.assessment?.puzzleFeedback == .allowsMate)
        #expect(p.active?.run == nil && answer.assessment?.comparisonBudgets == nil)
        let started = p.retryNow(answer.id, library: [item])
        #expect(started)
        let again = try #require(game.positions[0].parse("Qb2"))
        let retried = p.playRetry(again, attempt: answer.id, expectedPly: 0, library: [item], analyses: jobs)
        #expect(retried)
        #expect(p.active?.retry?.outcome == .missed && p.attempts.count == 1)
    }

    private func game() throws -> LibraryGame {
        let data = Data("""
        [SetUp "1"]
        [FEN "r5k1/5ppp/8/8/8/1q6/4R3/4R1K1 w - - 0 1"]
        [TimeControl "600+5"]

        1.Ra2 Rxa2 0-1
        """.utf8)
        let game = try #require(PGN.parse(data).games.first)
        return LibraryGame(game: game, side: .white, imported: now.addingTimeInterval(-200000))
    }

    private func setup(first: [String]? = nil) throws -> (Practice, [LibraryGame], [String: GameAnalysis], Exercise) {
        let item = try game()
        let proof = SearchWitness(discovery: line[0], best: first ?? line, played: ["e2a2"])
        let analysis = Assessment(best: line[0], bestLine: line, playedLine: ["e2a2", "b3a2"],
            verdict: "Fixture", detail: "", stable: true, grade: .miss, material: .init([], .clear, "Fixture"), witness: proof)
        var job = GameAnalysis(item)
        try job.record(.init(assessment: analysis, engine: "Fixture", checked: now), at: 0, in: item)
        var steps = [PuzzleCheck.Step.engine(gap: 900, runner: ["e2a2"])]
        if first == nil { steps.append(.engine(gap: 850, runner: ["e1f1"])) }
        try job.recordPuzzle(.unique(steps), at: 0, in: item)
        let jobs = [item.id: job]
        var p = Practice()
        let deck = PersonalPuzzles(games: [item], analyses: jobs, practice: p, now: now)
        p.startPuzzles(deck, count: 1)
        return (p, [item], jobs, try #require(p.active?.current))
    }

    private func alternative(_ grade: Assessment.Grade?) -> Assessment {
        Assessment(best: "e1e8", bestLine: ["e1e8"], playedLine: ["e1f1"],
                   verdict: "Fixture", detail: "", stable: grade != nil, grade: grade)
    }

    private func play(_ notation: String, _ ply: Int, _ p: inout Practice, _ games: [LibraryGame],
                      _ jobs: [String: GameAnalysis], _ e: Exercise) throws {
        let position = try #require(Decision(e, library: games)?.position)
        let board = p.active?.run?.position(from: position) ?? position
        let move = try #require(board.parse(notation))
        let accepted = p.playPuzzle(move, exercise: e, expectedPly: ply, seconds: 3, library: games,
                                    analyses: jobs, now: now)
        #expect(accepted)
    }

    @MainActor @Test(arguments: ["Re8+", "Ra2"])
    func sampledCombinationDefersReplyOrEngineCheckAndAsksOnlyOnce(_ notation: String) throws {
        let (session, games, jobs, exercise) = try setup()
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport(games)
        library.analyses = jobs
        library.edit { $0 = session }
        library.displayExercise(exercise, rate: 100)
        let root = games[0].game.positions[0]
        let first = try #require(root.parse(notation))
        library.edit {
            _ = $0.playPuzzle(first, exercise: exercise, expectedPly: 0, seconds: 4, library: games, analyses: jobs, now: now)
        }
        let prompt = try #require(library.practice.confidencePrompt)
        let board = try #require(prompt.preview(from: root))
        #expect(board.position == root.playing(first) && board.highlight == first)
        #expect(library.practice.active?.run == nil && library.practice.attempts.isEmpty)
        #expect(library.respondToConfidence(prompt.id, probability: 90))
        let run = try #require(library.practice.active?.run)
        if first.uci != line[0] {
            #expect(run.pending == first.uci && run.requestID != nil && run.ply == 0)
            return
        }
        #expect(run.ply == 2 && run.seconds == 4)
        let last = try #require(run.position(from: root)?.parse("Rxe8#"))
        library.edit {
            _ = $0.playPuzzle(last, exercise: exercise, expectedPly: 2, seconds: 2, library: games, analyses: jobs)
        }
        #expect(library.practice.confidencePrompt == nil && library.practice.answer?.score == .sound)
        #expect(library.practice.measurements?.records.first?.invitation?.probability == 90)
    }

    @Test func simpleSubmissionCannotSkipContinuation() throws {
        var (p, games, jobs, e) = try setup()
        let first = try #require(Decision(e, library: games)?.position.parse("Re8+"))
        let accepted = p.submit(first, library: games, analyses: jobs, now: now)
        #expect(accepted && p.active?.run?.ply == 2 && p.answer == nil && p.attempts.isEmpty)
    }

    @Test(arguments: [false, true])
    func reviewedCombinationSchedulesFromCompletionIncludingDeferredAlternatives(_ deferred: Bool) throws {
        var (p, games, jobs, exercise) = try setup()
        p.measurements = ObservationLog()
        p.measurements?.reveal(exercise, board: games[0].game.positions[0], at: now.addingTimeInterval(-60))
        try play("Re8+", 0, &p, games, jobs, exercise)
        #expect(p.dueDate(exercise) == nil)
        try play(deferred ? "Rf1" : "Rxe8#", 2, &p, games, jobs, exercise)
        if deferred {
            let id = try #require(p.active?.run?.requestID)
            p.resolvePuzzle(id, check: nil, library: games, analyses: jobs, now: now)
            let answer = try #require(p.answer?.id)
            #expect(p.dueDate(exercise) == nil)
            p.recordDeferredPuzzle(alternative(.sound), for: answer, library: games, analyses: jobs)
        }
        #expect(p.answer?.score == .sound && p.dueDate(exercise) == now.addingTimeInterval(3 * 86400))
    }

    @Test func resumeAndFinishOffline() throws {
        var (p, games, jobs, e) = try setup()
        try play("Re8+", 0, &p, games, jobs, e)
        #expect(p.attempts.isEmpty && p.answer == nil && p.dueDate(e) == nil)
        #expect(p.active?.run?.prefix == ["e2e8", "a8e8"])
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        #expect(p.validPuzzleHistory(in: games))
        try play("Rxe8#", 2, &p, games, jobs, e)
        let answer = try #require(p.answer)
        #expect(answer.assessment?.grade == .sound && answer.assessment?.playedLine == line)
        #expect(answer.puzzle?.run.seconds == 6 && answer.puzzle?.explanation.contains("checkmate") == true)
        #expect(p.validPuzzleHistory(in: games))
        #expect(p.attempts.count == 1 && p.active?.run == nil)
        let stats = PuzzleStats(p.attempts)
        #expect(stats.accuracy == 100 && stats.averageSeconds == 6)
    }

    @Test func unlimitedEarlyReturnKeepsCombinationAndDeferredCheckOffTheSchedule() async throws {
        var (p, games, jobs, exercise) = try setup()
        try play("Re8+", 0, &p, games, jobs, exercise)
        try play("Rxe8#", 2, &p, games, jobs, exercise)
        p.finish()
        p.scheduleReview(exercise, days: 3, now: now)
        let original = p.attempts
        let due = p.dueDate(exercise)
        p.active = await p.reviewBatch(.saved, games: games, analyses: jobs, now: now)
        #expect(p.active?.unscored == true)
        try play("Re8+", 0, &p, games, jobs, exercise)
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        #expect(p.validPuzzleHistory(in: games) && p.active?.run?.ply == 2)
        try play("Rf1", 2, &p, games, jobs, exercise)
        let request = try #require(p.active?.run?.requestID)
        p.resolvePuzzle(request, check: nil, library: games, analyses: jobs, now: now)
        let replay = try #require(p.answer)
        p.recordDeferredPuzzle(alternative(.sound), for: replay.id, library: games, analyses: jobs)
        #expect(p.answer?.assessment?.grade == .sound && p.validPuzzleHistory(in: games))
        p.advance()
        p.recordDeferredPuzzle(alternative(.miss), for: replay.id, library: games, analyses: jobs)
        #expect(p.answer == nil && p.attempts == original && p.dueDate(exercise) == due)
    }

    @MainActor @Test func laterFailureNeverOverwritesFirstMove() throws {
        let (session, games, jobs, exercise) = try setup()
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport(games)
        library.analyses = jobs
        library.edit { $0 = session }
        library.displayExercise(exercise, rate: 0)
        for (uci, ply) in [("e2e8", 0), ("e1f1", 2)] {
            let root = games[0].game.positions[0]
            let board = library.practice.active?.run?.position(from: root) ?? root
            let move = try #require(board.parse(uci))
            library.edit {
                _ = $0.playPuzzle(move, exercise: exercise, expectedPly: ply, seconds: 2,
                                  library: games, analyses: jobs, now: now)
            }
        }
        let request = try #require(library.practice.active?.run?.requestID)
        var failed = alternative(.miss)
        failed.firstMove = .init(.matched, .miss)
        library.edit { _ = $0.resolvePuzzle(request, check: failed, library: games, analyses: jobs, now: now) }
        let answer = try #require(library.practice.answer)
        #expect(answer.score == .miss)
        let retry = try #require(library.practice.active?.retry)
        #expect(retry.run.ply == 2 && retry.run.line == line)
        let attempts = library.practice.attempts
        let due = try #require(library.practice.dueDate(exercise))
        library.displayedFeedback(answer.id)
        library.displayedFeedback(answer.id, solution: true)
        library.displayedFeedback(answer.id, solution: true)
        let record = try #require(library.practice.measurements?.records.first)
        #expect(record.events.filter { $0.kind == .solution }.count == 1)
        #expect(library.practice.active?.retry?.run == retry.run)
        #expect(library.practice.attempts == attempts && library.practice.dueDate(exercise) == due)
        #expect(library.practice.measurements?.records.first?.soundness == Soundness(.saved, .sound))
        #expect(library.firstMoveSummary(answer.id) != nil)
        library.edit { $0.mixedDisputes = [exercise: now] }
        #expect(library.firstMoveSummary(answer.id) == nil)
    }

    @Test func missedRetryKeepsTheLatestTurn() throws {
        var (p, games, jobs, e) = try setup()
        p.requestHint(for: e, expectedPly: 0, library: games, analyses: jobs, now: now)
        let id = try #require(p.answer?.id)
        let root = games[0].game.positions[0]
        p.playRetry(try #require(root.parse("Re8+")), attempt: id, expectedPly: 0, library: games)
        let board = try #require(p.active?.retry?.run.position(from: root))
        p.playRetry(try #require(board.parse("Rf1")), attempt: id, expectedPly: 2, library: games)
        let request = try #require(p.active?.retry?.run.requestID)
        var failed = alternative(.miss)
        failed.puzzleFeedback = .allowsMate
        p.resolveRetry(request, check: failed, library: games)
        #expect(p.active?.retry?.outcome == .missed)
        #expect(p.active?.retry?.puzzleFeedback == .allowsMate)
        p.retryNow(id, library: games, automatic: true)
        #expect(p.active?.retry?.run.ply == 2 && p.active?.retry?.run.pending == nil)
        let resumed = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        #expect(resumed.validPuzzleHistory(in: games))
        #expect(resumed.active?.retry?.missedMove == board.parse("Rf1")?.uci)
        #expect(resumed.active?.retry?.run.position(from: root) == board)
        #expect(p.active?.retry?.puzzleFeedback == nil)
        #expect(p.answer?.score == .miss && p.attempts.count == 1)
    }

    @MainActor @Test func skillStreamEndsWithoutDrawingOrGradingAnotherPuzzle() async throws {
        let (_, games, jobs, e) = try setup()
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport(games)
        library.analyses = jobs
        let started = await library.beginSkillPuzzles(skill: .mate, combinationsOnly: true)
        #expect(started && library.practice.active?.current == e)
        let restored = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(library.practice))
        #expect(restored.active?.skillSession?.skill == .mate && restored.validPuzzleHistory(in: games))
        library.edit { $0.finishSkillPuzzles() }
        #expect(library.practice.active?.current == nil && library.practice.active?.needsMore == false)
        #expect(library.practice.attempts.isEmpty)
        library.edit { $0.finish() }
        let again = await library.beginSkillPuzzles(skill: .mate, combinationsOnly: true)
        #expect(again)
        library.edit { $0.replaceRemembered(library: games, analyses: jobs) }
        #expect(library.practice.active?.needsMore == true)
        let exhausted = await library.continueSkillPuzzles()
        #expect(exhausted && library.practice.active?.needsMore == false && library.practice.active?.current == nil)
        #expect(library.practice.attempts.isEmpty)
    }

    @MainActor private func skillLibrary() async throws -> Library {
        var games = [LibraryGame]()
        var analyses = [String: GameAnalysis]()
        for square in ["a3", "a4", "b3", "b4", "c3", "c4"] {
            let pgn = "[TimeControl \"600+5\"]\n\n1.\(square) a6 2.f3 e5 3.g4 Nc6 1-0"
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let item = LibraryGame(game: game, side: .black, imported: Date.now.addingTimeInterval(-200000))
            var job = GameAnalysis(item)
            let best = "d8h4", played = "b8c6"
            let proof = SearchWitness(discovery: best, best: [best], played: [played])
            let review = Assessment(best: best, bestLine: [best], playedLine: [played], verdict: "Fixture",
                detail: "", stable: true, grade: .miss, material: .init([], .clear, "Fixture"), witness: proof)
            try job.record(.init(assessment: review, engine: "Fixture", checked: .now), at: 5, in: item)
            try job.recordPuzzle(.unique([.engine(gap: 800, runner: [played])]), at: 5, in: item)
            games.append(item)
            analyses[item.id] = job
        }
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport(games)
        library.analyses = analyses
        let started = await library.beginSkillPuzzles(skill: .mate, combinationsOnly: false)
        #expect(started)
        return library
    }

    @MainActor private func solveMate(_ library: Library) throws {
        let exercise = try #require(library.practice.active?.current)
        let board = try #require(Decision(exercise, library: library.gamesByID)?.position)
        let mate = try #require(board.parse("Qh4#"))
        library.edit {
            $0.playPuzzle(mate, exercise: exercise, expectedPly: 0, seconds: 1,
                          library: library.gamesByID, analyses: library.analyses)
        }
    }

    @MainActor @Test(arguments: [false, true])
    func personalSkillStreamContinuesPastFiveAndNeverRepeats(prepared: Bool) async throws {
        let library = try await skillLibrary()
        let games = library.games
        let set = try #require(library.practice.active?.puzzleSet)
        for i in 0..<6 {
            try solveMate(library)
            if prepared {
                let before = library.practice
                let revision = library.changeNumber
                let preview = try #require(await library.prepareNextSkillPuzzle())
                #expect(library.practice == before && library.changeNumber == revision)
                #expect(library.advancePractice(seconds: 1, prepared: preview))
                #expect(library.changeNumber == revision + 1)
                #expect(library.practice.active?.needsMore == false)
                if i < 5 { #expect(library.practice.awaitingFirstDisplay) }
            } else {
                library.edit { $0.advance() }
                #expect(library.practice.active?.needsMore == true)
                #expect(await library.continueSkillPuzzles())
            }
            #expect(library.practice.active?.puzzleSet == set)
        }
        #expect(library.practice.active?.needsMore == false && library.practice.active?.current == nil)
        #expect(Set(library.practice.attempts.map(\.exercise)).count == 6)
        #expect(PuzzleStats(library.practice.attempts, set: set).solved == 6)
        #expect(library.practice.validPuzzleHistory(in: games))
    }

    @MainActor @Test(arguments: [false, true])
    func staleSkillDrawUsesOrdinaryRefill(expired: Bool) async throws {
        let library = try await skillLibrary()
        try solveMate(library)
        let exercise = try #require(library.practice.answer?.exercise)
        let start = Date.now
        library.edit { $0.reservations = [exercise: start.addingTimeInterval(5)] }
        let before = library.practice
        let cancelled = Task { await library.prepareNextSkillPuzzle(now: start) }
        cancelled.cancel()
        #expect(await cancelled.value == nil)
        let preview = try #require(await library.prepareNextSkillPuzzle(now: start))
        #expect(library.practice == before)
        if !expired { library.analyses[exercise.gameID!] = nil }
        let time = start.addingTimeInterval(expired ? 6 : 1)
        #expect(library.advancePractice(seconds: 1, prepared: preview, now: time))
        #expect(library.practice.active?.needsMore == true)
        #expect(await library.continueSkillPuzzles())
        #expect(library.practice.active?.current != exercise)
    }

    @Test func wrongSecondMoveSchedulesOnceAndRetryKeepsScore() throws {
        var (p, games, jobs, e) = try setup()
        try play("Re8+", 0, &p, games, jobs, e)
        try play("Rf1", 2, &p, games, jobs, e)
        let id = try #require(p.active?.run?.requestID)
        let stale = p.resolvePuzzle(UUID(), check: alternative(.sound), library: games, analyses: jobs)
        let changed = p.resolvePuzzle(id, check: alternative(.sound), library: games, analyses: [:])
        #expect(!stale && !changed && p.answer == nil)
        let resolved = p.resolvePuzzle(id, check: alternative(.miss), library: games, analyses: jobs, now: now)
        let duplicate = p.resolvePuzzle(id, check: alternative(.sound), library: games, analyses: jobs)
        #expect(resolved && !duplicate && p.attempts.count == 1)
        #expect(p.active?.retry?.run.ply == 2 && p.active?.retry?.showingHint == false)
        let original = try #require(p.answer)
        let board = try #require(p.active?.retry?.run.position(from: games[0].game.positions[0]))
        #expect(p.active?.retry?.outcome == .missed && p.active?.retry?.run.pending == "e1f1")
        let finish = try #require(board.parse("Rxe8#"))
        let blocked = p.playRetry(finish, attempt: original.id, expectedPly: 2, library: games)
        #expect(!blocked)
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        #expect(p.validPuzzleHistory(in: games) && p.active?.retry?.outcome == .missed)
        // Legacy misses contain no evidence of a specific refutation.
        #expect(p.answer?.assessment?.puzzleFeedback == nil && p.active?.retry?.puzzleFeedback == nil)
        p.retryNow(original.id, library: games)
        #expect(p.active?.retry?.run.pending == nil && p.active?.retry?.run.ply == 2)
        let solved = p.playRetry(finish, attempt: original.id, expectedPly: 2, library: games)
        #expect(solved && p.active?.retry?.outcome == .matched)
        #expect(p.attempts.count == 1 && p.answer?.score == .miss && PuzzleStats(p.attempts).missed == 1)
        #expect(p.answer?.assessment?.playedLine == ["e2e8", "a8e8", "e1f1"])
        #expect(p.dueDate(e) == now.addingTimeInterval(86400))
        let first = p.active?.puzzleSet
        p.advance()
        p.retryMisses(library: games, analyses: jobs)
        #expect(p.active?.retryOf == first)
        try play("Re8+", 0, &p, games, jobs, e)
        try play("Rxe8#", 2, &p, games, jobs, e)
        #expect(p.answer?.puzzle?.retry == true && p.attempts.count == 2)
        #expect(p.dueDate(e) == now.addingTimeInterval(86400))
        #expect(PuzzleStats(p.attempts).accuracy == 0)
        #expect(PuzzleStats(p.attempts, set: p.active?.puzzleSet).accuracy == 100)
        p.finish()
        p.start(items: [e], minutes: 10)
        #expect(p.usesPuzzle(e))
    }

    @Test func deferralChecksCorrectBoardAfterReopening() throws {
        var (p, games, jobs, e) = try setup()
        try play("Re8+", 0, &p, games, jobs, e)
        try play("Rf1", 2, &p, games, jobs, e)
        let id = try #require(p.active?.run?.requestID)
        let invalid = Assessment(best:"e1e8", bestLine:["e1e8"], playedLine:["e1f1","a8e8"],
                                 verdict:"", detail:"", stable:true, grade:.sound)
        let rejected = p.resolvePuzzle(id, check: invalid, library: games, analyses: jobs)
        #expect(!rejected)
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        let deferred = p.resolvePuzzle(id, check: nil, library: games, analyses: jobs)
        #expect(deferred && p.validPuzzleHistory(in: games))
        let saved = try #require(p.answer)
        #expect(saved.assessment == nil && p.dueDate(e) == nil)
        p.finish()
        // Even if the faster checker prefers the alternative, the saved
        // solution and the player's actual moves must stay distinct.
        let check = Assessment(best: "e1f1", bestLine: ["e1f1"], playedLine: ["e1f1"],
                               verdict: "Sound choice", detail: "", stable: true, grade: .sound,
                               puzzleEngine: "Stockfish 19 SmallNet")
        p.recordDeferredPuzzle(check, for: saved.id, library: games, analyses: jobs)
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        #expect(p.attempts.first?.assessment?.puzzleEngine == check.puzzleEngine)
        #expect(p.attempts.first?.assessment?.bestLine == line)
        #expect(p.attempts.first?.assessment?.playedLine == Array(line.prefix(2)) + ["e1f1"])
        #expect(p.attempts.first?.assessment?.grade == .sound && p.validPuzzleHistory(in: games))
        #expect(p.attempts.first?.assessment?.verdict == "Good alternative")
        #expect(PersonalPuzzles(games: games, analyses: jobs, practice: p, now: now).items.isEmpty)
        #expect(p.plan(for: e, library: games, analyses: jobs) == nil)
    }

    @Test func disagreementStaysSingleAndQuietTailStops() throws {
        var (p, games, jobs, e) = try setup(first: ["e2e8"])
        try play("Re8+", 0, &p, games, jobs, e)
        #expect(p.answer?.assessment?.grade == .sound && p.answer?.puzzle?.moves == ["e2e8"])
        let quiet = ["e2e4","e7e5","g1f3","b8c6","f3e5"]
        let witness = SearchWitness(discovery:quiet[0], best:quiet, played:["g2g4"])
        let a = Assessment(best:quiet[0], bestLine:quiet, playedLine:["g2g4"], verdict:"", detail:"",
                           stable:true, grade:.miss, witness:witness)
        #expect(PuzzlePlan(root: Position(), solution:a)?.line == ["e2e4"])
    }

    @Test func combinationsOnlyExcludesUnconfirmedReplies() throws {
        let (_, games, jobs, _) = try setup(first: ["e2e8"])
        let singles = PersonalPuzzles(games: games, analyses: jobs, practice: Practice(), now: now, combinationsOnly: true)
        #expect(singles.items.isEmpty && singles.ready == 0)
        let (_, all, evidence, key) = try setup()
        let multi = PersonalPuzzles(games: all, analyses: evidence, practice: Practice(), now: now, combinationsOnly: true)
        #expect(multi.items == [key])
        var p = Practice()
        p.startPuzzles(multi, count: 5)
        #expect(p.active?.combinationsOnly == true)
    }

    @Test func blackCombinationAndCorruptCheckpoint() throws {
        let root = try Position(fen: "4r1k1/4r3/1Q6/8/8/8/5PPP/R5K1 b - - 0 1")
        let winning = ["e7e1","a1e1","e8e1"]
        let proof = SearchWitness(discovery: winning[0], best: winning, played: ["e7a7"])
        let a = Assessment(best: winning[0], bestLine: winning, playedLine: ["e7a7","b6a7"],
                           verdict: "", detail: "", stable: true, grade: .miss, witness: proof)
        let plan = try #require(PuzzlePlan(root: root, solution: a))
        #expect(plan.line == winning && plan.explanation.contains("checkmate"))
        var run = PuzzleRun(plan: plan)
        run.ply = 2
        #expect(run.position(from: root)?.turn == .black)
        run.ply = 1
        #expect(run.position(from: root) == nil)
        run.ply = 4
        #expect(run.position(from: root) == nil)
    }

    @Test func interruptedAndUncertainChecksCannotGrade() throws {
        var (p, games, jobs, e) = try setup()
        try play("Re8+", 0, &p, games, jobs, e)
        try play("Rf1", 2, &p, games, jobs, e)
        let token = try #require(p.active?.run?.requestID)
        var removed = p
        removed.removeGame(games[0].id)
        let late = removed.resolvePuzzle(token, check: alternative(.miss), library: games, analyses: jobs)
        #expect(!late && removed.active == nil && removed.attempts.isEmpty)
        let accepted = p.resolvePuzzle(token, check: alternative(nil), library: games, analyses: jobs)
        #expect(accepted && PuzzleStats(p.attempts).ungraded == 1 && p.dueDate(e) == nil)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realMateAndLaterCheckAcrossDiskRestart() async throws {
        let file = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath:file).resolvingSymlinksInPath())
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Library.sqlite")
        let lib = Library()
        await lib.open(file: url)
        let item = try game()
        lib.confirmImport([item], analyze: false)
        try await lib.checkMove(0, in: item, using: engine)
        let before = await lib.personalPuzzles(now: now)
        #expect(before.ready == 0)
        let ticket = try #require(lib.nextPuzzle(engine: engine))
        await lib.preparePuzzle(ticket, using: engine)
        #expect(lib.analyses[item.id]?.puzzleChecks?[0]?.accepted == true)
        let started = await lib.beginPuzzles(count: 1, now: now)
        #expect(started)
        let e = try #require(lib.practice.active?.current)
        let decision = try #require(Decision(e, library: lib.games))
        let first = try #require(decision.position.parse("Re8+"))
        lib.displayExercise(e, rate: 100)
        lib.edit { $0.playPuzzle(first, exercise:e, expectedPly:0, seconds:1, library:lib.games, analyses:lib.analyses) }
        let prompt = try #require(lib.practice.confidencePrompt)
        #expect(prompt.preview(from: decision.position)?.position == decision.position.playing(first))
        #expect(lib.practice.active?.run == nil && lib.practice.attempts.isEmpty)
        #expect(lib.respondToConfidence(prompt.id, probability: nil))
        let reopened = Library()
        await reopened.open(file:url)
        let run = try #require(reopened.practice.active?.run)
        #expect(run.prefix == Array(line.prefix(2)))
        let move = try #require(run.position(from: decision.position)?.parse("Rf1"))
        reopened.edit { $0.playPuzzle(move, exercise:e, expectedPly:2, seconds:2,
                                     library:reopened.games, analyses:reopened.analyses) }
        let pending = try #require(reopened.practice.active?.run)
        let check = try await engine.checkPuzzle(pending, decision: decision)
        #expect(check.grade == .miss)
        let id = try #require(pending.requestID)
        reopened.edit { $0.resolvePuzzle(id, check:check, library:reopened.games, analyses:reopened.analyses) }
        let final = Library()
        await final.open(file:url)
        #expect(final.practice.answer?.assessment?.grade == .miss && final.practice.attempts.count == 1)
        let original = try #require(final.practice.answer)
        let due = final.practice.dueDate(e)
        final.edit {
            $0.retryNow(original.id, library: final.games)
            $0.playRetry(move, attempt: original.id, expectedPly: 2, library: final.games)
        }
        #expect(final.practice.active?.retry?.outcome == .missed)
        #expect(final.practice.active?.retry?.puzzleFeedback == check.puzzleFeedback)
        #expect(final.practice.attempts == [original] && final.practice.dueDate(e) == due)
    }

    @Test func hintRecordsMissBeforeRevealingOnlyTheCurrentSource() throws {
        var (p, games, jobs, e) = try setup()
        let board = games[0].game.positions[0]
        try play("Re8+", 0, &p, games, jobs, e)
        let stale = p.requestHint(for: e, expectedPly: 0, library: games, analyses: jobs, now: now)
        #expect(!stale && p.active?.retry == nil)
        let hinted = p.requestHint(for: e, expectedPly: 2, seconds: 4, library: games, analyses: jobs, now: now)
        #expect(hinted && p.answer?.score == .miss && p.answer?.assessment == nil)
        #expect(p.answer?.uci == nil && p.answer?.moves == ["e2e8", "a8e8"])
        #expect(p.active?.retry?.hintSquare(from: board) == 4)
        #expect(p.dueDate(e) == now.addingTimeInterval(86400))
        let duplicate = p.requestHint(for: e, expectedPly: 2, library: games, analyses: jobs)
        #expect(!duplicate && p.attempts.count == 1)
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        #expect(p.validPuzzleHistory(in: games))
        let retry = try #require(p.active?.retry)
        let id = try #require(p.answer?.id)
        let finish = try #require(retry.run.position(from: board)?.parse("Rxe8#"))
        let ok = p.playRetry(finish, attempt: id, expectedPly: 2, library: games)
        #expect(ok && p.active?.retry?.outcome == .matched && p.active?.retry?.hintSquare(from: board) == nil)
        #expect(p.attempts.count == 1 && p.answer?.score == .miss)
        #expect(PuzzleStats(p.attempts).accuracy == 0 && PuzzleStats(p.attempts).averageSeconds == 7)
        #expect(p.dueDate(e) == now.addingTimeInterval(86400))
        p.advance()
        #expect(p.active?.retry == nil)
        p.retryMisses(library: games, analyses: jobs)
        #expect(p.active?.current == e && p.active?.retryOf != nil)
        let again = p.requestHint(for: e, expectedPly: 0, library: games, analyses: jobs, now: now.addingTimeInterval(90000))
        #expect(again && p.dueDate(e) == now.addingTimeInterval(86400) && PuzzleStats(p.attempts).missed == 1)
    }

    @Test func theSameMoveAtAnotherTurnStillNeedsItsOwnCheck() throws {
        var (p, games, jobs, e) = try setup()
        try play("Rf1", 0, &p, games, jobs, e)
        let request = try #require(p.active?.run?.requestID)
        let failed = Assessment(best: line[0], bestLine: line, playedLine: ["e1f1"],
                                verdict: "Miss", detail: "", stable: true, grade: .miss)
        p.resolvePuzzle(request, check: failed, library: games, analyses: jobs, now: now)
        let original = try #require(p.answer)
        let root = games[0].game.positions[0]
        let move = try #require(root.parse("Rf1"))
        p.retryNow(original.id, library: games)
        p.playRetry(move, attempt: original.id, expectedPly: 0, library: games)
        #expect(p.active?.retry?.outcome == .missed)
        p.retryNow(original.id, library: games)
        p.playRetry(try #require(root.parse("Re8+")), attempt: original.id, expectedPly: 0, library: games)
        p.playRetry(move, attempt: original.id, expectedPly: 2, library: games)
        #expect(p.active?.retry?.run.pending == move.uci && p.active?.retry?.outcome == nil)
        #expect(p.attempts == [original] && p.validPuzzleHistory(in: games))
    }

    @Test func immediateRetryAndLateAlternativeNeverChangeTheOriginal() throws {
        var (p, games, jobs, e) = try setup()
        try play("Re8+", 0, &p, games, jobs, e)
        try play("Rf1", 2, &p, games, jobs, e)
        let refused = p.requestHint(for: e, expectedPly: 2, library: games, analyses: jobs)
        #expect(!refused)
        let check = try #require(p.active?.run?.requestID)
        var failed = alternative(.miss)
        failed.puzzleFeedback = .strongerMove
        p.resolvePuzzle(check, check: failed, library: games, analyses: jobs, now: now)
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        let original = try #require(p.answer)
        #expect(original.assessment?.puzzleFeedback == .strongerMove)
        #expect(p.active?.retry?.puzzleFeedback == .strongerMove)
        let started = p.retryNow(original.id, library: games)
        #expect(started && p.active?.retry?.run.ply == 2 && p.active?.retry?.showingHint == false)
        let board = try #require(p.active?.retry?.run.position(from: games[0].game.positions[0]))
        let repeated = try #require(board.parse("Rf1"))
        p.playRetry(repeated, attempt: original.id, expectedPly: 2, library: games)
        #expect(p.active?.retry?.outcome == .missed && p.active?.retry?.puzzleFeedback == .strongerMove)
        #expect(p.attempts == [original] && p.validPuzzleHistory(in: games))

        p.retryNow(original.id, library: games)
        let move = try #require(board.parse("Rd1"))
        p.playRetry(move, attempt: original.id, expectedPly: 2, library: games)
        #expect(p.active?.retry?.outcome == nil)
        let oldID = try #require(p.active?.retry?.run.requestID)
        p.endRetry()
        p.retryNow(original.id, library: games)
        p.playRetry(move, attempt: original.id, expectedPly: 2, library: games)
        var sound = Assessment(best: "e1e8", bestLine: ["e1e8"], playedLine: [move.uci],
                               verdict: "Fixture", detail: "", stable: true, grade: .sound)
        sound.puzzleFeedback = .goodAlternative
        let stale = p.resolveRetry(oldID, check: sound, library: games)
        #expect(!stale && p.active?.retry?.puzzleFeedback == nil)
        let id = try #require(p.active?.retry?.run.requestID)
        let accepted = p.resolveRetry(id, check: sound, library: games)
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        #expect(accepted && p.active?.retry?.outcome == .alternative)
        #expect(p.active?.retry?.puzzleFeedback == .goodAlternative)
        #expect(p.attempts.count == 1 && p.answer?.assessment == original.assessment && p.answer?.score == .miss)
        #expect(p.dueDate(e) == now.addingTimeInterval(86400))
    }

    @Test func firstHintSurvivesEndingAndBlackSampleKeepsItsOrientation() throws {
        var (p, games, jobs, e) = try setup()
        let missing = p.requestHint(for: e, expectedPly: 0, library: games, analyses: [:])
        #expect(!missing && p.attempts.isEmpty)
        p.requestHint(for: e, expectedPly: 0, library: games, analyses: jobs, now: now)
        let root = games[0].game.positions[0]
        #expect(p.active?.retry?.hintSquare(from: root) == 12 && p.answer?.moves == [])
        let id = try #require(p.answer?.id)
        let move = try #require(root.parse("Re8+"))
        p.playRetry(move, attempt: id, expectedPly: 0, library: games)
        #expect(p.active?.retry?.run.ply == 2 && p.active?.retry?.showingHint == false)
        p.showRetryHint()
        #expect(p.active?.retry?.hintSquare(from: root) == 4)
        p.finish()
        #expect(p.attempts.count == 1 && p.dueDate(e) != nil && p.validPuzzleHistory(in: games))
        let sample = Exercise.sample("sample-02")
        p.start(items: [sample], minutes: 10)
        let decision = try #require(Decision(sample, library: []))
        p.requestHint(for: sample, expectedPly: 0, library: [], analyses: [:], now: now)
        #expect(decision.position.turn == .black && p.active?.retry?.hintSquare(from: decision.position) == decision.example.from)
        #expect(p.answer?.score == .miss && p.validPuzzleHistory(in: games))
    }
}
