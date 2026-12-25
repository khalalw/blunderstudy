import Foundation
import Testing
@testable import TrainerCore

struct ReferenceFocusTests {
    private let date = Date(timeIntervalSince1970: 1_795_000_000)
    private var ready: Date { date.addingTimeInterval(3 * 86400) }

    // Hypothetical engine comparisons exercise selection only. All moves are legal.
    private func sample(split: Bool = false, unstable: Bool = false) throws -> ([LibraryGame], [String: GameAnalysis]) {
        var games = [LibraryGame](), jobs = [String: GameAnalysis]()
        for reply in ["a5","a6","b6","b5","g6","c5","e6","e5","f6","h6","h5","g5","Nf6","Nh6"] {
            let i = games.count
            let item = try InsightsTests().game("1.e4 d5 2.Nf3 \(reply) 3.h3", id: i,
                clock: split && i == 12 ? "180" : "600+5", end: date.addingTimeInterval(Double(i)))
            let missed = [0,1,2,12].contains(i)
            let move = GameReportTests().move(played: "h2h3", best: missed ? "f1b5" : "h2h3",
                before: 1500, after: missed ? 900 : 1500, agreed: !unstable || i != 12)
            var job = GameAnalysis(item)
            try job.record(move, at: 4, in: item)
            jobs[item.id] = job
            games.append(item)
        }
        return (games, jobs)
    }

    @Test func needsRecentIndependentMissesInOnePool() throws {
        let (games, analyses) = try sample()
        var practice = Practice()
        func focus() throws -> ReferenceFocus {
            try ReferenceFocus(games: games + games, analyses: analyses, practice: practice)
        }
        let matches = try focus()
        try #require(matches.targets.count == 1)
        let target = matches.targets[0]
        #expect(target.context == .opening && target.action == .check)
        #expect(target.earlierGames == 3 && target.laterGames == 1)
        #expect(!matches.possible(Position(), ply: 0))
        #expect(matches.possible(games[0].game.positions[4], ply: 4))
        #expect(!matches.possible(games[0].game.positions[4], ply: 36))
        let heldOut = Exercise.game(games[12].id, 4)
        practice.toggleFinding(.skill(.opening), at: heldOut)
        #expect(try focus().targets.isEmpty)
        practice.toggleFinding(.skill(.opening), at: heldOut)
        #expect(try focus().targets.count == 1)
        for (items, jobs) in [try sample(split: true), try sample(unstable: true)] {
            #expect(try ReferenceFocus(games: items, analyses: jobs, practice: practice).targets.isEmpty)
        }
    }

    @Test func excludesSeenAndRelatedPositions() throws {
        let (games, _) = try sample()
        let other = try Position(fen: Sample.all[0].fen)
        var practice = Practice()
        var log = ObservationLog()
        log.studyView(games[0].id, board: other, at: ready)
        practice.measurements = log
        let history = try ReferenceExposure(games: games, practice: practice)
        #expect(history.contains(other))
        #expect(games.allSatisfy { $0.game.positions.allSatisfy(history.contains) })
        #expect(ChangedPosition.roots.allSatisfy(history.contains))
    }

    #if os(macOS)
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func localScanThenOfflineMatchAndReviewIsolation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("games.pgn")
        let pgn = """
            [Event "Synthetic"]
            [White "A"]
            [Black "B"]
            [SetUp "1"]
            [FEN "5r1k/6pp/4Q2N/8/8/q7/5PPP/6K1 w - - 0 1"]

            1. Qg8+ Rxg8 2. Nf7# 1-0

            [Event "Illegal"]

            1. e5 0-1

            [Event "Unfinished"]

            1. e4 *

            [Event "Ordinary"]

            1. e4 e5 1/2-1/2
            """
        try Data(pgn.utf8).write(to: url)
        let source = try await ReferenceSource.importPGN(url, directory: root)
        #expect(source.count == 2 && source.skipped == 2)
        let engine = LocalEngine()
        let store = ReferencePuzzleStore(file: root.appendingPathComponent("puzzles.sqlite"))
        let (games, jobs) = try sample()
        var practice = Practice()
        let key = Exercise.game(games[0].id, 4)
        practice.scheduleReview(key, days: 5, now: ready)
        let due = practice.dueDate(key)
        try await engine.connect(URL(fileURLWithPath: #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])))
        var scan: ReferenceBatch?
        let choice = try await store.personalized(games: games, analyses: jobs, practice: practice,
            sources: [source], engine: engine) { scan = $0 }
        #expect(scan?.games == 2 && scan?.skipped == 0 && scan?.added ?? 0 > 0)
        try #require(choice.puzzles.count == 1)
        let puzzle = choice.puzzles[0]
        #expect(choice.reasons[puzzle.id]?.contains("giving check") == true)
        #expect(puzzle.origins.first?.row == 1)
        let origin = try #require(puzzle.origins.first)
        let replay = try await source.replay(origin, matching: puzzle.board)
        #expect(replay.positions[origin.ply] == puzzle.board)
        let after = try await store.load()
        #expect(after.cursors[source.id] == 4)
        engine.disconnect()
        try FileManager.default.removeItem(at: source.file)
        let offline = try await store.personalized(games: games, analyses: jobs, practice: practice,
            sources: [], engine: engine) { _ in Issue.record("Searched despite a saved match") }
        #expect(offline.puzzles.map(\.id) == [puzzle.id])
        try await store.expose(puzzle.board)
        let used = try await store.personalized(games: games, analyses: jobs, practice: practice,
            sources: [], engine: engine) { _ in }
        #expect(used.puzzles.isEmpty)
        let reviewed = try await store.answer(puzzle, move: nil, result: nil, blind: true, now: ready)
        #expect(reviewed.due == ready.addingTimeInterval(86400))
        #expect(practice.dueDate(key) == due && practice.attempts.isEmpty)
    }
    #endif
}
