import Foundation
import Testing
@testable import TrainerCore

struct GameReportTests {
    func example(side: BoardPerspective) throws -> LibraryGame {
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        return LibraryGame(game: game, side: side, imported: Date(timeIntervalSince1970: 1_700_000_000))
    }

    func move(played: String, best: String, before: Int, after: Int, agreed: Bool = true) -> ReviewedMove {
        let result = Assessment(best: best, bestLine: [best], playedLine: [played], verdict: "", detail: "",
                                stable: true, grade: before - after > 200 ? .miss : .sound,
                                witness: SearchWitness(discovery: best, best: [best], played: [played]),
                                scores: MatchedScores(earlyBest: before, earlyPlayed: after, best: before,
                                                      played: after, agreed: agreed))
        return ReviewedMove(assessment: result, engine: "Fixture", checked: .now)
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func referenceGamesKeepPlayerGradesAndListBothSides(side: BoardPerspective) throws {
        let url = try #require(Bundle.module.url(forResource: "reference", withExtension: "pgn", subdirectory: "Fixtures"))
        let games = PGN.parse(try Data(contentsOf: url)).games
        try #require(games.count == 100)
        for game in games {
            let item = LibraryGame(game: game, side: side, imported: .distantPast)
            var job = GameAnalysis(item)
            var expected = [Int]()
            for (ply, played) in game.moves.enumerated() {
                let alternative = game.positions[ply].legalMoves.first { $0 != played }
                let best = ply.isMultiple(of: 3) ? alternative ?? played : played
                let review = move(played: played.uci, best: best.uci, before: 1100,
                                  after: best == played ? 1100 : 800, agreed: !ply.isMultiple(of: 5))
                if best != played { expected.append(ply) }
                if game.positions[ply].turn == side {
                    try job.record(review, at: ply, in: item)
                } else {
                    try job.recordReply(review, at: ply, in: item)
                }
            }
            // Without disputes or exact overrides, the previous player rule used trainingGrade.
            let analyses = [item.id: job]
            let previous = item.playerPlies.map { job.results[$0]?.assessment.trainingGrade }
            let grades = item.playerPlies.map { GameMoment(item: item, ply: $0).grade(in: analyses) }
            #expect(grades == previous)
            let counted = game.moves.indices.filter { job.grade(at: $0) == .miss }
            #expect(counted == expected)
            #expect(GameReport(item: item, analysis: job).turningPoints == counted)
            #expect(job.keyMomentCount(in: item) == counted.count)
        }
    }

    @Test func blackPerspectiveGapsAndImmediatePractice() throws {
        let item = try example(side: .black)
        var job = GameAnalysis(item)
        try job.recordReply(move(played: "f2f3", best: "e2e4", before: 1100, after: 800), at: 0, in: item)
        try job.record(move(played: "e7e5", best: "e7e5", before: 1200, after: 1200), at: 1, in: item)
        try job.record(move(played: "d8h4", best: "d8h4", before: 2000, after: 2000, agreed: false), at: 3, in: item)
        let report = GameReport(item: item, analysis: job)
        #expect(report.points == [45, 60, 60, nil, nil])
        #expect(report.turningPoints == [0] && report.missing == [2])
        #expect(job.results[0] == nil && job.validate(in: item))
        #expect(!report.canPractice(0, item: item))
        #expect(report.canPractice(1, item: item))
    }

    @Test func learnFromMistakesSkipsLostPositionsButKeepsManualRetries() throws {
        let item = try example(side: .white)
        var job = GameAnalysis(item)
        try job.record(move(played: "f2f3", best: "e2e4", before: 1100, after: 800), at: 0, in: item)

        // The win chance drops by over ten points even though both expected scores round to zero.
        let best = try #require(SearchLine("info depth 20 score cp -500 wdl 0 0 1000 pv e2e4"))
        let played = try #require(SearchLine("info depth 20 score cp -1000 wdl 0 0 1000 pv g2g4"))
        let pair = Comparison(best: best, played: played, practiceTolerance: false)
        var result = pair.assessment(earlier: pair)
        result.scores = .init(earlyBest: 0, earlyPlayed: 0, best: 0, played: 0, agreed: true)
        result.reviewEvidence = .init(early: ReviewStanding(pair), late: ReviewStanding(pair), playedWasBest: false)
        result.witness = .init(discovery: best.root, best: best.moves, played: played.moves)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .distantPast), at: 2, in: item)

        let report = GameReport(item: item, analysis: job)
        #expect(report.moves[2]?.assessment.scores?.loss == 0)
        #expect(report.turningPoints == [0, 2])
        #expect(report.canPractice(2, item: item))
        #expect(report.mistakes(in: item) == [0])
    }

    @MainActor @Test func reviewDoesNotDependOnSingleSolutionEvidence() async throws {
        let item = try example(side: .white)
        var job = GameAnalysis(item)
        let miss = move(played: "f2f3", best: "e2e4", before: 1100, after: 800)
        let sound = move(played: "g2g4", best: "e2e4", before: 1040, after: 1000)
        try job.record(miss, at: 0, in: item)
        try job.record(sound, at: 2, in: item)
        let report = GameReport(item: item, analysis: job)
        let engine = LocalEngine()
        #expect(engine.url == nil)
        #expect(report.mistakes(in: item) == [0])
        let jobs = [item.id: job]
        for ply in [0, 2] {
            let exercise = Exercise.game(item.id, ply)
            let decision = try #require(Decision(exercise, library: [item]))
            let saved = try #require(decision.savedReview(in: jobs))
            #expect(!PersonalPuzzles.verified(exercise, item: item, job: job))
            let best = try #require(decision.position.parse(saved.best))
            let match = try await engine.checkReview(saved, decision: decision, move: best)
            #expect(match.verdict == "Best move" && match.grade == .sound && match.witness == nil)
            #expect(match.playedLine == saved.bestLine)
            #expect(saved.matchingSolution(decision.example) == nil)
            var practice = Practice()
            practice.start(items: [exercise], minutes: 5)
            let accepted = practice.submit(best, library: [item], analyses: jobs)
            #expect(accepted && practice.answer?.assessment == match)
            #expect(practice.attempts.count == 1 && practice.reviewList.isEmpty)
        }
        #expect(job.results[0]?.assessment.grade == .miss)
        let decision = try #require(Decision(.game(item.id, 0), library: [item]))
        let bad = move(played: "g2g4", best: "e2e4", before: 1000, after: 400)
        #expect(!decision.acceptsReview(bad.assessment))
        let cancelled = Task { try await engine.checkReview(miss.assessment, decision: decision, move: decision.example) }
        cancelled.cancel()
        do { _ = try await cancelled.value; Issue.record("Ignored cancellation") } catch is CancellationError {}
    }

    @Test func reviewToleranceDoesNotChangeHistoricalGrades() throws {
        func pair(_ best: String, _ played: String, _ before: Int, _ after: Int) throws -> Comparison {
            let top = try #require(SearchLine("info depth 20 score \(best) wdl \(before) 0 \(1000-before) pv e2e4"))
            let actual = try #require(SearchLine("info depth 20 score \(played) wdl \(after) 0 \(1000-after) pv d2d4"))
            return Comparison(best: top, played: actual, practiceTolerance: true)
        }
        let sound = try pair("cp 50", "cp 20", 600, 500)
        let historical = Comparison(best: sound.best, played: sound.played, practiceTolerance: false)
        #expect(historical.assessment(earlier: historical).grade == nil)
        #expect(historical.assessment(earlier: historical).firstMove == Soundness(.matched, .sound))
        #expect(historical.assessment(earlier: historical).firstMove == sound.reviewAnswer(earlier: sound, saved: nil).firstMove)
        let good = sound.reviewAnswer(earlier: sound, saved: "e2e4")
        #expect(good.grade == .sound && good.verdict == "Good alternative")
        let lost = try pair("cp 50", "cp -70", 600, 499)
        #expect(lost.reviewAnswer(earlier: lost, saved: "e2e4").grade == .miss)
        #expect(lost.reviewAnswer(earlier: sound, saved: "e2e4").grade == nil)
        let winning = try pair("cp 750", "cp 350", 1000, 990)
        #expect(winning.reviewAnswer(earlier: winning, saved: "e2e4").grade == .sound)
        let saturated = try pair("cp -220", "cp -290", 30, 20)
        #expect(saturated.reviewAnswer(earlier: saturated, saved: "e2e4").grade == nil)
        let mate = try pair("cp 0", "mate -2", 500, 0)
        #expect(mate.reviewAnswer(earlier: mate, saved: "e2e4").grade == .miss)
        #expect(Soundness.compare(mate, mate).grade == .miss)
        #expect(Soundness.compare(winning, winning).grade == .sound)
        #expect(Soundness.compare(lost, sound).source == .uncertain)
        #expect(Soundness.compare(saturated, saturated) == Soundness(.estimatedLoss))
        #expect(Soundness.exact(.loss, .loss) == Soundness(.exactLoss))
        #expect(Soundness.exact(.win, .draw) == Soundness(.table, .miss))
        #expect(Soundness.exact(.draw, .draw) == Soundness(.table, .sound))
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func tableAlternativesHoldTheWinWithoutStockfish() async throws {
        let game = try #require(PGN.parse(Data("""
        [SetUp "1"]
        [FEN "8/k1P5/2K5/8/8/8/8/8 w - - 0 1"]

        1.c8=Q 1/2-1/2
        """.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let decision = try #require(Decision(.game(item.id, 0), library: [item]))
        let saved = move(played: "c7c8q", best: "c7c8r", before: 2000, after: 1000).assessment
        let engine = LocalEngine()
        for san in ["Kd6", "Kd7"] {
            let alternative = try #require(decision.position.parse(san))
            let answer = try await engine.checkReview(saved, decision: decision, move: alternative)
            #expect(answer.grade == .sound && answer.verdict == "Good alternative" && answer.exactReview == true)
            #expect(decision.validate(answer, for: alternative))
        }
        let loss = try await engine.checkReview(saved, decision: decision, move: decision.example)
        #expect(loss.grade == .miss && loss.exactReview == true)
        #expect(loss.puzzleFeedback == .winToDraw)
    }

    @Test func draftIncludesTheFirstSwingAndPrioritizesNeighborsWithoutSkippingQuietMoves() throws {
        let item = try example(side: .white)
        let report = GameReport(item: item, analysis: nil)
        let scores = [0: 50.0, 1: 21, 2: 21, 3: 19, 4: 0]
        let preview = ReportPreview(report: report, boardScores: scores)
        #expect(preview.possibleTurns == [0, 3])
        #expect(preview.provisional == Set(0...4))
        #expect(report.turningPoints.isEmpty && report.moves.isEmpty)
        #expect(DraftPass.boards(for: [0, 1, 3]) == [0, 1, 2, 3, 4])
        #expect(DraftPass.order([0, 1, 2, 3, 4], scores: scores) == [0, 3, 1, 2, 4])
        #expect(DraftPass.order([0, 2], scores: [:]) == [0, 2])
    }

    @Test func draftOnlyFillsPendingPoints() throws {
        let item = try example(side: .white)
        var job = GameAnalysis(item)
        try job.record(move(played: "f2f3", best: "e2e4", before: 1100, after: 800), at: 0, in: item)
        try job.recordReply(move(played: "d8h4", best: "d8h4", before: 1900, after: 1900, agreed: false), at: 3, in: item)
        let report = GameReport(item: item, analysis: job)
        let preview = ReportPreview(report: report, boardScores: [0: 0, 1: 99, 2: 60, 3: 55, 4: 0])
        #expect(preview.points == [55, 40, 60, 55, nil])
        #expect(preview.provisional == [2, 3])
        #expect(preview.possibleTurns == [1])
        #expect(report.points == [55, 40, nil, nil, nil] && report.turningPoints == [0])
        #expect(!report.canPractice(2, item: item))
    }

    @Test func invalidAndUnmatchedRecordsStayOut() throws {
        let item = try example(side: .white)
        var job = GameAnalysis(item)
        let wrong = move(played: "e7e5", best: "e7e5", before: 1000, after: 1000)
        #expect(throws: EngineProbe.Failure.self) { try job.recordReply(wrong, at: 0, in: item) }
        #expect(throws: EngineProbe.Failure.self) { try job.recordReply(wrong, at: 3, in: item) }
        #expect(throws: EngineProbe.Failure.self) {
            try job.recordReply(move(played: "e7e5", best: "e7e5", before: 2100, after: 2100), at: 1, in: item)
        }
        #expect(GameReport(item: item, analysis: job).measured == 0)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realBothSidesAndRestart() async throws {
        let file = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: file).resolvingSymlinksInPath())
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Library.sqlite")
        let item = try example(side: .white)
        let lib = Library()
        await lib.open(file: url)
        lib.confirmImport([item], analyze: false)
        let task = Task { try await lib.buildReport(for: item, using: engine) }
        task.cancel()
        do { try await task.value; Issue.record("Ignored cancellation") } catch is CancellationError {}
        #expect(lib.analyses[item.id]?.reportMove(at: 0) == nil)
        let cancelPreview = Task {
            try await lib.buildReport(for: item, using: engine, onVerifying: {}) { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelPreview.value }
        #expect(lib.analyses[item.id]?.reportMove(at: 0) == nil)
        var draft = [Int: Double]()
        try await lib.buildReport(for: item, using: engine, onVerifying: {}) { ply, score in
            draft[ply] = score
            #expect(lib.analyses[item.id]?.reportMove(at: ply) == nil)
        }
        #expect(draft.count == 5 && draft.values.allSatisfy { (0...100).contains($0) })
        #expect((draft[4] ?? 100) < 10)
        #expect(lib.practice.attempts.isEmpty)
        engine.disconnect()
        let reopened = Library()
        await reopened.open(file: url)
        let job = try #require(reopened.analyses[item.id])
        let report = GameReport(item: item, analysis: job)
        #expect(job.results.count == 2 && report.missing.isEmpty)
        #expect(report.points[4] == 0 && report.turningPoints.contains(2))
        #expect(report.moves[3]?.assessment.playedLine.first == "d8h4")
        #expect(reopened.practice.attempts.isEmpty)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func reportParityAndGameReservation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let engine = LocalEngine(preferences: defaults)
        try await engine.connect(URL(fileURLWithPath: #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])))
        defer { engine.disconnect() }
        let item = try example(side: .black)
        let other = LibraryGame(game: try #require(PGN.parse(Data("1.e4 e5 2.Nf3 1-0".utf8)).games.first),
                                side: .white, imported: item.imported)
        let single = Library()
        await single.open(file: root.appendingPathComponent("single.sqlite"))
        single.confirmImport([item])
        engine.workerCount = 1
        var baseline = [Int: Double]()
        try await single.buildReport(for: item, using: engine, onVerifying: {}) { ply, score in baseline[ply] = score }

        let parallel = Library()
        await parallel.open(file: root.appendingPathComponent("parallel.sqlite"))
        parallel.confirmImport([item], analyze: true)
        engine.workerCount = min(3, LocalEngine.workerLimit)
        let ticket = try #require(parallel.nextAnalysis(engine: engine, hold: nil))
        var draft = [Int: Double]()
        try await parallel.buildReport(for: item, using: engine, onVerifying: {}) { ply, score in
            #expect(parallel.reportingGames == [item.id])
            #expect(!parallel.validScreen(ticket, engine))
            if draft.isEmpty {
                #expect(parallel.nextAnalysis(engine: engine, hold: nil) == nil)
                parallel.confirmImport([other], analyze: true)
                #expect(parallel.nextAnalysis(engine: engine, hold: nil)?.gameID == other.id)
            }
            draft[ply] = score
        }
        #expect(draft == baseline)
        let a = try #require(single.analyses[item.id])
        let b = try #require(parallel.analyses[item.id])
        #expect(parallel.reportingGames.isEmpty && b.earlier == nil && b.state == .idle)
        for ply in item.game.moves.indices {
            #expect(a.reportMove(at: ply)?.assessment == b.reportMove(at: ply)?.assessment)
        }
        let revision = parallel.changeNumber
        try await parallel.buildReport(for: item, using: engine)
        #expect(parallel.changeNumber == revision)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func staleReportCannotCommitAfterEditOrReimport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])))
        defer { engine.disconnect() }
        let library = Library()
        await library.open(file: root.appendingPathComponent("test.sqlite"))
        let item = try example(side: .white)
        library.confirmImport([item], analyze: true)
        await #expect(throws: CancellationError.self) {
            try await library.buildReport(for: item, using: engine, onVerifying: {}) { _, _ in
                library.setAnalysis(.paused, for: [item])
            }
        }
        #expect(library.analyses[item.id]?.state == .paused && library.reportingGames.isEmpty)
        library.remove(item)
        library.confirmImport([item])
        await #expect(throws: CancellationError.self) {
            try await library.buildReport(for: item, using: engine, onVerifying: {}) { _, _ in
                library.remove(item)
                library.confirmImport([item])
            }
        }
        #expect(library.games.count == 1 && library.analyses[item.id] == nil && library.reportingGames.isEmpty)
    }

    @MainActor private func reviewedGame() async throws -> (Library, LibraryGame, GamePractice) {
        let pgn = "1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 4.Ba4 Nf6 5.O-O Be7 6.Re1 b5 7.Bb3 d6 1-0"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        var job = GameAnalysis(item)
        for i in item.playerPlies {
            let played = game.moves[i]
            let missed = i == 5
            let best = missed ? try #require(game.positions[i].legalMoves.first { $0 != played }) : played
            try job.record(move(played: played.uci, best: best.uci, before: 1100, after: missed ? 600 : 1100),
                           at: i, in: item)
        }
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item, try example(side: .white)])
        library.checkpoint([job])
        let review = await GamePractice.prepare(item, practice: library.practice,
                                                games: library.games, analyses: library.analyses)
        return (library, item, try #require(review))
    }

    @Test @MainActor func reviewedGameMixesDecisionsWithoutDrawingFromAnotherGame() async throws {
        let (library, item, plan) = try await reviewedGame()
        #expect(plan.decisions == [5, 1, 9].map { .game(item.id, $0) })
        try #require(library.beginGamePractice(plan))
        #expect(library.practice.active?.skipOnly == true)
        #expect(Set(library.practice.active?.items ?? []) == Set(plan.decisions))
        #expect(!library.beginGamePractice(plan))
        #expect(library.practice.attempts.isEmpty)
    }

    @Test @MainActor func gamePracticeRechecksEveryChoiceWithoutReplacingAny() async throws {
        let (library, item, plan) = try await reviewedGame()
        let last = Exercise.game(item.id, 9)
        try #require(plan.decisions.last == last)
        library.edit { $0.toggleFinding(.material, at: last) }
        #expect(!library.beginGamePractice(plan))
        library.edit { $0.toggleFinding(.material, at: last) }
        library.edit { $0.scheduleReview(last, days: 2) }
        #expect(!library.beginGamePractice(plan))
        library.edit { $0.scheduleReview(last, days: nil) }

        let original = try #require(library.analyses[item.id])
        func recheck(_ ply: Int) throws {
            var job = original
            let played = item.game.moves[ply].uci
            // Same grade and best move, new analysis.
            try job.record(move(played: played, best: played, before: 900, after: 900), at: ply, in: item)
            library.checkpoint([job])
        }
        try recheck(9)
        #expect(!library.beginGamePractice(plan))
        #expect(library.practice.active == nil)
        // Restore the chosen analysis and change only a neighboring move.
        try recheck(11)
        try #require(library.beginGamePractice(plan))
        #expect(Set(library.practice.active?.items ?? []) == Set(plan.decisions))
    }
}
