#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct MurphyWatchTests {
    private func game(black: Int = 1600, move: String = "Nxd5", side: BoardPerspective = .white,
                      start: String = "1.d4 d5 2.c4 e6", extra: String = "") throws -> LibraryGame {
        let pgn = """
        [White "Alpha"]
        [Black "Beta"]
        [WhiteElo "1500"]
        [BlackElo "\(black)"]
        [Result "0-1"]
        \(extra)
        \(start) 3.Nc3 Nf6 4.Bg5 Nbd7 5.cxd5 exd5 6.\(move) 0-1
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
        #expect(throws: Murphy1.PredictionError.invalidScore) {
            try cache.save(.init(date: .now, before: 90.01, forecast: 0.3), for: "score")
        }
        #expect(throws: Murphy1.PredictionError.invalidScore) {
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
        #expect(throws: Murphy1.PredictionError.unsupportedFormat) { try MurphyCache(file: file) }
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
        let stats = try await MurphyWatch.run(games: [item], engine: engine, model: file, file: file)
        #expect(stats.skipped == 1 && stats.scored == 0)
        let warm = try await MurphyWatch.run(games: [item], engine: engine, model: file, file: file)
        #expect(warm.reused == 1 && warm.skipped == 0)
    }

    @MainActor @Test func postMoveObservationIsSeparateAndNeverRetroactive() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let executable = try MurphyEngineTests().fixture(go: """
            [ "$line" = "go nodes 5000" ] || exit 1
            case "$position" in
                *" b KQkq "*) ;;
                *) exit 1 ;;
            esac
            echo "info depth 8 score cp 0 pv f8b4"
            echo "bestmove f8b4"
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
        try cache.save(.init(date: .distantPast, before: 60, forecast: 0.6), for: key)
        await library.refreshMurphy(using: engine)
        let pending = try #require(cache.answers().values.first)
        #expect(pending.forecast == 0.6 && pending.first && pending.miss)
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
        let worker = try await engine.murphyEngine()
        let after = try LabLine(start: Position(), moves: item.game.moves)
        #expect(try await !MurphyAnswer.missed(before: 59.999, after: after, engine: worker))

        let solution = try #require(item.game.positions[10].parse("e2e3"))
        #expect(library.edit { _ = $0.retryNow(id, library: [item]) })
        #expect(library.edit { _ = $0.playRetry(solution, attempt: id, expectedPly: 0, library: [item]) })
        await library.refreshMurphy(using: engine)
        let retried = try cache.answers()
        #expect(retried.count == 2)
        #expect(retried.values.filter(\.first).count == 1)
        #expect(retried.values.first { !$0.first }?.appGrade == .sound)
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

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MURPHY"] != nil &&
                              ProcessInfo.processInfo.environment["VERIFY_MAIA"] == "1"))
    func completedGameThroughConnectedEngine() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = LocalEngine()
        let executable = try #require(ProcessInfo.processInfo.environment["VERIFY_STOCKFISH"])
        try await engine.connect(URL(fileURLWithPath: executable))
        let library = Library()
        let file = folder.appendingPathComponent("Library.sqlite")
        await library.open(file: file)
        let item = try game(black: 1500)
        library.confirmImport([item])
        let original = try Data(contentsOf: file)
        await library.refreshMurphy(using: engine)
        let cache = try MurphyCache(file: MurphyCache.location(for: file))
        let risk = try #require(cache.scores.values.first?.forecast)
        #expect(cache.scores.count == 1 && abs(risk - 0.6065184541505064) < 0.00005)
        #expect(try Data(contentsOf: file) == original)
        #expect(library.analyses.isEmpty && library.practice == Practice())
        #expect(library.maiaScores.isEmpty && library.problem == nil)
        let exercise = Exercise.game(item.id, 10)
        #expect(library.edit { $0.start(items: [exercise], minutes: 0) })
        library.displayExercise(exercise, rate: 0)
        #expect(library.edit { _ = $0.submit(item.game.moves[10], library: [item]) })
        let unchanged = library.practice
        await library.refreshMurphy(using: engine)
        let answer = try #require(cache.answers().values.first)
        #expect(answer.forecast == risk && answer.miss && answer.first)
        #expect(library.practice == unchanged && library.problem == nil)
    }
}
#endif
