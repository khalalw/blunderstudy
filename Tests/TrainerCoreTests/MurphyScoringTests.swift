#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct MurphyScoringTests {
    private func game(black: Int = 1600, move: String = "Nxd5", side: BoardPerspective = .white,
                      start: String = "1.d4 d5 2.c4 e6", reply: String = "Nbd7", extra: String = "") throws -> LibraryGame {
        let pgn = """
        [White "Alpha"]
        [Black "Beta"]
        [WhiteElo "1500"]
        [BlackElo "\(black)"]
        [TimeControl "300+0"]
        [Result "0-1"]
        \(extra)
        \(start) 3.Nc3 Nf6 4.Bg5 \(reply) 5.cxd5 exd5 6.\(move) 0-1
        """
        let parsed = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        return LibraryGame(game: parsed, side: side, imported: .distantPast)
    }

    @Test func onlyPersonalChoicesAndIndependentInputs() throws {
        let base = try #require(MurphyPosition(game()))
        #expect(!base.eligible(8))
        #expect(base.eligible(10))
        #expect(!base.eligible(11))
        #expect(try MurphyPosition(game(side: .black))?.eligible(10) == false)
        #expect(try MurphyPosition(game(black: 0)) == nil)
        #expect(try MurphyPosition(game(extra: "[WhiteTitle \"BOT\"]\n")) == nil)
        let transposed = try #require(MurphyPosition(game(start: "1.c4 e6 2.d4 d5")))
        #expect(base.item.game.positions[10].fen == transposed.item.game.positions[10].fen)
        let key = base.key(at: 10, engine: "a")
        #expect(key != transposed.key(at: 10, engine: "a"))
        #expect(key != base.key(at: 10, engine: "b"))
        #expect(try MurphyPosition(game(black: 1620))?.key(at: 10, engine: "a") != key)
        #expect(try MurphyPosition(game(move: "e3"))?.key(at: 10, engine: "a") == key)
    }

    @Test func cacheIntegrityAndInclusiveScreen() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var cache = try MurphyCache(file: file)
        for before in [10.0, 90.0] {
            try cache.save(.init(date: .now, before: before, forecast: 0.4), for: "score")
        }
        #expect(throws: MurphyTrees.PredictionError.invalidScore) {
            try cache.save(.init(date: .now, before: 90.01, forecast: 0.3), for: "score")
        }
        #expect(throws: MurphyTrees.PredictionError.invalidScore) {
            try cache.save(.init(date: .now, before: 10, forecast: nil), for: "skipped")
        }
        try cache.save(.init(date: .now, before: 9.99, forecast: nil), for: "skipped")
        let reopened = try MurphyCache(file: file)
        #expect(reopened.scores.count == 2)
        #expect(reopened.scores["score"]?.before == 90)
        #expect(reopened.scores["skipped"]?.forecast == nil)
        #expect(throws: (any Error).self) { try LocalStore(file: file) }
    }

    @Test func rejectsLibraryAsCache() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = try LocalStore(file: file)
        let original = try Data(contentsOf: file)
        #expect(throws: MurphyTrees.PredictionError.unsupportedFormat) { try MurphyCache(file: file) }
        #expect(try store.read().revision == 0)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func outOfRangeNeverLoadsMaiaOrScoresTheAnswer() async throws {
        let executable = try MurphyEngineTests().fixture(go: """
            [ "$line" = "go nodes 5000" ] || exit 1
            echo "info depth 8 score mate 5 pv e2e3"
            echo "bestmove e2e3"
            """)
        let file = executable.appendingPathExtension("sqlite")
        defer { for url in [file, executable] { try? FileManager.default.removeItem(at: url) } }
        let engine = try await MurphyEngine(executable: executable)
        let item = try game()
        let stats = try await MurphyScoring.run(games: [item], engine: engine, model: file, file: file)
        #expect(stats.skipped == 1 && stats.scored == 0)
        let warm = try await MurphyScoring.run(games: [item], engine: engine, model: file, file: file)
        #expect(warm.reused == 1 && warm.skipped == 0)
    }

    @Test func failedPositionsWaitForNextPassAndOnlyFreshSuccessResetsTheStreak() async throws {
        // Persist the search count across process restarts. Fail twice,
        // successfully screen a position, then fail three times running.
        let executable = try MurphyEngineTests().fixture(go: """
            [ "$line" = "go nodes 5000" ] || exit 1
            printf x >> "$0.attempts"
            case "$(cat "$0.attempts")" in
                x) echo "bestmove (none)"; continue ;;
                xx|xxxx|xxxxx|xxxxxx) exit 1 ;;
            esac
            echo "info depth 8 score mate 5 pv e2e3"
            echo "bestmove e2e3"
            """)
        let attempts = executable.appendingPathExtension("attempts")
        let file = executable.appendingPathExtension("sqlite")
        defer { for url in [file, executable, attempts] { try? FileManager.default.removeItem(at: url) } }
        let engine = try await MurphyEngine(executable: executable)
        let items = try (1600...1606).map { try game(black: $0) }
        let order = [0, 0, 1, 2, 3, 2, 4, 5, 6].map { items[$0] }
        let first = try await MurphyScoring.run(games: order, engine: engine, file: file)
        #expect(first.stopped && first.failed.count == 5 && first.skipped == 1 && first.reused == 1)
        #expect(try Data(contentsOf: attempts).count == 6)
        let saved = try MurphyCache(file: file)
        let key = try #require(MurphyPosition(items[2])).key(at: 10, engine: engine.digest)
        #expect(saved.scores.count == 1 && saved.scores[key] != nil)

        let second = try await MurphyScoring.run(games: items, engine: engine, file: file)
        #expect(!second.stopped && second.failed.isEmpty && second.skipped == 6 && second.reused == 1)
        #expect(try MurphyCache(file: file).scores.count == 7)
    }

    @Test func failedDeepCheckKeepsTheFirstAnswerAndContinuesToTheNextPosition() async throws {
        let executable = try MurphyEngineTests().fixture(go: """
            [ "$line" = "go nodes 200000" ] || exit 1
            case "$position" in
                *" w KQkq "*) move=e2e3 ;;
                *" b KQkq "*)
                    if [ ! -f "$0.failed" ]; then touch "$0.failed"; exit 1; fi
                    move=f8b4 ;;
                *) exit 1 ;;
            esac
            echo "info depth 8 score cp 0 pv $move"
            echo "bestmove $move"
            """)
        let marker = executable.appendingPathExtension("failed")
        let file = executable.appendingPathExtension("sqlite")
        defer { for url in [file, executable, marker] { try? FileManager.default.removeItem(at: url) } }
        let engine = try await MurphyEngine(executable: executable)
        let items = try [game(), game(start: "1.c4 e6 2.d4 d5")]
        var cache = try MurphyCache(file: file)
        var submissions = [MurphySubmission]()
        for item in items {
            let key = try #require(MurphyPosition(item)).key(at: 10, engine: engine.digest)
            try cache.save(.init(date: .distantPast, before: 75, forecast: 0.6), for: key)
            let first = MurphySubmission(id: UUID(), exercise: .game(item.id, 10), move: "c3d5",
                committed: .now, first: true, appGrade: .miss, firstMoveGrade: .miss)
            submissions.append(first)
        }
        var first = MurphyScoring.Stats()
        try await cache.observe(submissions, games: items.indexed, practice: Practice(), analyses: [:], engine: engine, stats: &first)
        #expect(first.failed.count == 1 && !first.stopped)
        #expect(try cache.answers().count == 1)
        var second = MurphyScoring.Stats()
        try await cache.observe(submissions, games: items.indexed, practice: Practice(), analyses: [:], engine: engine, stats: &second)
        #expect(second.failed.isEmpty)
        let answers = try cache.answers()
        #expect(answers.count == 2)
        #expect(answers.values.allSatisfy { !$0.miss && $0.first && $0.appGrade == .miss })
    }

    @Test func cancellationAndLostEngineTrustStopImmediately() async throws {
        var stats = MurphyScoring.Stats()
        await #expect(throws: CancellationError.self) {
            _ = try await stats.evaluate("one") { throw CancellationError() }
        }
        for failure in [EngineProbe.Failure.invalidFile, .wrongEngine] {
            await #expect(throws: failure) {
                _ = try await stats.evaluate("two") { throw failure }
            }
        }
        #expect(stats.failed.isEmpty)
    }

    @Test func upgradeKeepsTheTrialTablesAndNeverReusesTheirScores() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let legacy = try JSONEncoder().encode(MurphyCache.Score(date: .distantPast, before: 50, forecast: 0.6))
        let tables = ["forecasts", "answers", "retries"]
        try Connection.transaction(path: file.path) { db in
            try db.run("PRAGMA application_id = 0x4D555231")
            for table in tables {
                try db.run("CREATE TABLE \(table) (key TEXT PRIMARY KEY, record BLOB NOT NULL)")
                try db.run("INSERT INTO \(table) VALUES (?,?)", key: "saved", data: legacy)
            }
        }
        var cache = try MurphyCache(file: file)
        #expect(cache.scores.isEmpty)
        #expect(try cache.answers().isEmpty)
        try cache.save(.init(date: .now, before: 70, forecast: 0.3), for: "saved")
        try Connection.transaction(path: file.path) { db in
            for table in tables {
                #expect(try db.number("SELECT count(*) FROM \(table)") == 1)
                try db.records("SELECT key, record FROM \(table)") { key, bytes in
                    #expect(key == "saved" && bytes == legacy)
                }
            }
        }
    }

    @MainActor @Test func dailyDrawSurvivesRelaunchAndOnlyJoinsItsOwnFirstMove() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let executable = try MurphyEngineTests().fixture(go: """
            [ "$line" = "go nodes 200000" ] || exit 1
            case "$position" in
                *" w KQkq "*) move=e2e3 ;;
                *" b KQkq "*) move=h7h6 ;;
                *) exit 1 ;;
            esac
            echo "info depth 8 score cp 0 pv $move"
            echo "bestmove $move"
            """)
        defer { for url in [folder, executable] { try? FileManager.default.removeItem(at: url) } }
        let engine = LocalEngine()
        try await engine.connect(executable)
        let digest = try await engine.murphyEngine().digest
        let library = Library()
        let file = folder.appendingPathComponent("Library.sqlite")
        await library.open(file: file)
        let items = try [game(move: "e3"), game(move: "e3", reply: "Be7")]
        library.confirmImport(items)
        library.checkpoint(try items.map { try confirmedPracticeAnalysis($0, at: 10) })
        var cache = try MurphyCache(file: MurphyCache.location(for: file))
        for (item, probability) in zip(items, [0.1, 0.7]) {
            let key = try #require(MurphyPosition(item)).key(at: 10, engine: digest)
            try cache.save(.init(date: .distantPast, before: 50, forecast: probability), for: key)
        }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"))
        func plan(previous: TodayPlan? = nil) async throws -> TodayPlan {
            try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: false, linked: [],
                range: 1000...1600, store: store, firstOnly: true, previous: previous))
        }
        let fallback = try await plan()
        #expect(fallback.daily?.first.murphyPick == nil)
        await library.refreshMurphy(using: engine)
        try #require(library.murphyScores.count == 2)
        let preview = try await plan(previous: fallback)
        let daily = try #require(preview.daily)
        let pick = try #require(daily.first.murphyPick)
        let exercise = try #require(daily.first.exercise)
        #expect(library.murphyScores[exercise] == pick.forecast)
        if pick.arm == .murphy { #expect(pick.forecast.probability == 0.7) }
        let count = try Connection.transaction(path: cache.file.path) { db in
            try db.number("SELECT count(*) FROM picks2")
        }
        #expect(count == 0)
        // A clock change can trigger a new draw, even for the same exercise.
        try #require(await library.beginMixedToday(preview, preview: daily, now: preview.prepared))
        try #require(library.practice.daily?.seed == daily.seed)
        let observation = try #require(library.practice.measurements?.records.last?.id)
        let encoded = String(decoding: try JSONEncoder().encode(library.practice), as: UTF8.self)
        #expect(!encoded.contains("murphy") && !encoded.contains("forecast"))
        await library.pickWrite?.value
        #expect(try cache.answers().isEmpty)
        let restored = Library()
        await restored.open(file: file)
        #expect(restored.practice.active?.current == exercise)
        restored.displayExercise(exercise, rate: 0)
        let decision = try #require(Decision(exercise, library: restored.gamesByID))
        try #require(restored.edit {
            _ = $0.submit(decision.example, library: restored.gamesByID, analyses: restored.analyses)
        })
        let practice = restored.practice
        await restored.refreshMurphy(using: engine)
        let answers = try cache.answers()
        let answer = try #require(answers[observation.uuidString])
        #expect(answers.count == 1 && answer.first && !answer.miss && answer.original == .sound)
        #expect(answer.arm == pick.arm)
        #expect(answer.forecast == pick.forecast.probability)
        #expect(answer.key == pick.forecast.key)
        #expect(restored.practice == practice)
        restored.remove(items[0])
        #expect(restored.murphyScores.isEmpty)
    }

    @MainActor @Test func deepAnswerChecksAreSeparateAndNeverRetroactive() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let executable = try MurphyEngineTests().fixture(go: """
            [ "$line" = "go nodes 200000" ] || exit 1
            case "$position" in
                *" w KQkq "*) move=e2e3; cp=0 ;;
                *" b KQkq "*) move=f8b4; cp=130 ;;
                *) exit 1 ;;
            esac
            echo "info depth 8 score cp $cp pv $move"
            echo "bestmove $move"
            """)
        defer { for url in [folder, executable] { try? FileManager.default.removeItem(at: url) } }
        let library = Library()
        let file = folder.appendingPathComponent("Library.sqlite")
        let cacheFile = folder.appendingPathComponent("Library.murphy.sqlite")
        await library.open(file: file)
        let item = try game()
        library.confirmImport([item])
        let exercise = Exercise.game(item.id, 10)
        var analysis = GameAnalysis(item)
        let miss = Assessment(best: "e2e3", bestLine: ["e2e3"], playedLine: ["c3d5"],
                              verdict: "Miss", detail: "", stable: true, grade: .miss)
        try analysis.record(.init(assessment: miss, engine: "Fixture", checked: .now), at: 10, in: item)
        library.checkpoint([analysis])
        let engine = LocalEngine()
        try await engine.connect(executable)
        let key = try #require(MurphyPosition(item)).key(at: 10, engine: try await engine.murphyEngine().digest)
        var cache = try MurphyCache(file: cacheFile)
        let now = Date.now
        try cache.save(.init(date: now.addingTimeInterval(10), before: 60, forecast: 0.6), for: key)
        #expect(library.edit { $0.start(items: [exercise], minutes: 0) })
        library.displayExercise(exercise, rate: 0)
        let played = item.game.moves[10]
        #expect(library.edit { _ = $0.submit(played, library: [item], now: now) })
        let id = try #require(library.practice.answer?.id)
        await library.refreshMurphy(using: engine)
        #expect(try cache.answers().isEmpty)

        // This earlier forecast existed before the attempted move. A late
        // app verdict updates this single observation without relabeling it.
        // The 5,000-node screen gives 40%. Only the deeper 50% → 38%
        // comparison crosses the ten-point threshold.
        try cache.save(.init(date: .distantPast, before: 40, forecast: 0.6), for: key)
        let observation = try #require(library.practice.measurements?.records.first { $0.answer == id })
        let old = MurphyAnswer(key: key, nodes: 5000, forecast: 0.6, appGrade: nil, firstMoveGrade: nil,
                               miss: false, first: true, original: .miss)
        try Connection.transaction(path: cacheFile.path) { db in
            try db.run("INSERT INTO answers2 VALUES (?,?)", key: observation.id.uuidString, data: JSONEncoder().encode(old))
        }
        #expect(try cache.answers().isEmpty)
        await library.refreshMurphy(using: engine)
        let pending = try #require(cache.answers().values.first)
        #expect(pending.forecast == 0.6 && pending.first && pending.miss)
        #expect(pending.nodes == 200_000)
        #expect(pending.appGrade == nil && pending.original == .miss)
        #expect(library.edit { $0.record(miss, for: id, library: [item]) })
        let snapshot = library.practice
        let revision = library.changeNumber
        let original = try Data(contentsOf: file)
        await library.refreshMurphy(using: engine)
        let results = try cache.answers()
        #expect(results.count == 1 && results.values.first?.appGrade == .miss)
        #expect(try Data(contentsOf: file) == original)
        #expect(library.practice == snapshot && library.changeNumber == revision && library.problem == nil)
        #expect(library.maiaScores.isEmpty)
        let solution = try #require(item.game.positions[10].parse("e2e3"))
        #expect(library.edit { _ = $0.retryNow(id, library: [item]) })
        #expect(library.edit { _ = $0.playRetry(solution, attempt: id, expectedPly: 0, library: [item]) })
        await library.refreshMurphy(using: engine)
        let retried = try cache.answers()
        #expect(retried == results)
        #expect(retried.values.first?.arm == nil)
        #expect(library.practice.answer?.score == .miss)

        let prior = library.murphyRevision
        var updated = GameAnalysis(item)
        var correction = miss
        correction.grade = .sound
        try updated.record(.init(assessment: correction, engine: "Fixture", checked: .now), at: 10, in: item)
        library.checkpoint([updated])
        #expect(library.murphyRevision > prior)
        await library.refreshMurphy(using: engine)
        #expect(try cache.answers().values.first { $0.first }?.original == .sound)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MURPHY2"] != nil &&
                              ProcessInfo.processInfo.environment["VERIFY_MAIA"] == "1"))
    func completedGameThroughConnectedEngine() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = try #require(ProcessInfo.processInfo.environment["VERIFY_MURPHY2"])
        let fast = URL(fileURLWithPath: root).appendingPathComponent("MurphyFast.mlmodelc")
        try #require(MurphyPredictor.verified(fastModel: fast))
        let engine = LocalEngine()
        let executable = try #require(ProcessInfo.processInfo.environment["VERIFY_STOCKFISH"])
        try await engine.connect(URL(fileURLWithPath: executable))
        let library = Library()
        let file = folder.appendingPathComponent("Library.sqlite")
        await library.open(file: file)
        let item = try game(black: 1500)
        library.confirmImport([item])
        let original = try Data(contentsOf: file)
        await library.refreshMurphy(using: engine, fastModel: fast)
        let cache = try MurphyCache(file: MurphyCache.location(for: file))
        let risk = try #require(cache.scores.values.first?.forecast)
        #expect(cache.scores.count == 1 && abs(risk - 0.5580602530617078) < 0.00005)
        #expect(library.murphyScores[.game(item.id, 10)]?.probability == risk)
        #expect(try Data(contentsOf: file) == original)
        #expect(library.analyses.isEmpty && library.practice == Practice())
        #expect(library.maiaScores.isEmpty && library.problem == nil)
        let exercise = Exercise.game(item.id, 10)
        #expect(library.edit { $0.start(items: [exercise], minutes: 0) })
        library.displayExercise(exercise, rate: 0)
        #expect(library.edit { _ = $0.submit(item.game.moves[10], library: [item]) })
        let unchanged = library.practice
        await library.refreshMurphy(using: engine, fastModel: fast)
        let answer = try #require(cache.answers().values.first)
        #expect(answer.forecast == risk && answer.miss && answer.first && answer.nodes == 200_000)
        #expect(library.practice == unchanged && library.problem == nil)
    }
}
#endif
