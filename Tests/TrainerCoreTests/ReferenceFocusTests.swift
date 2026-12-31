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
            let moves = "1.e4 d5 2.Nf3 \(reply) 3.h3 Qd6 4.a3 Qd8 5.b3 Qd6 6.Bb2 Qd8 7.Nc3 Qd6 8.Ra2 Qd8" +
                " 9.d3 Qd6 10.Qd2 Qd8 11.g3 Qd6 12.Bg2 Qd8 13.O-O"
            let item = try InsightsTests().game(moves, id: i,
                clock: split && i == 12 ? "180" : "600+5", end: date.addingTimeInterval(Double(i)))
            let missed = [0,1,2,12].contains(i)
            let move = GameReportTests().move(played: "h2h3", best: missed ? "f1b5" : "h2h3",
                before: 1500, after: missed ? 900 : 1500, agreed: !unstable || i != 12)
            var job = GameAnalysis(item)
            try job.record(move, at: 4, in: item)
            try job.recordSoundMiddlegame(in: item)
            jobs[item.id] = job
            games.append(item)
        }
        return (games, jobs)
    }

    @Test(arguments: [0, 9, 10, 12])
    func progressAndTodayAgreeOnFrequentOpeningMisses(otherMisses: Int) async throws {
        let (games, _) = try sample()
        var jobs = [String: GameAnalysis]()
        for (i, item) in games.enumerated() {
            // Both phases have misses in the newest fifth when their rate is high.
            let missed = i >= 4
            var move = GameReportTests().move(played: "h2h3", best: missed ? "f1b5" : "h2h3",
                                              before: 1500, after: missed ? 900 : 1500).assessment
            move.material = MaterialReview([], .clear, "")
            var job = GameAnalysis(item)
            try job.record(.init(assessment: move, engine: "Fixture", checked: date), at: 4, in: item)
            try job.record(InsightsTests.middlegameMove(missed: i >= games.count - otherMisses), at: 20, in: item)
            jobs[item.id] = job
        }
        let practice = Practice()
        let report = SkillReport(items: games, analyses: jobs, practice: practice)
        let opening = try #require(report.patterns.first { $0.id == .skill(.opening) })
        try #require(opening.misses == 10 && opening.laterMisses > 0)
        // A one-miss gap between two groups of fourteen can easily occur by chance.
        let qualifies = otherMisses == 0
        #expect(opening.recurring == qualifies && opening.eligibleForFocus == qualifies)
        #expect(report.recurring.contains { $0.id == .opening } == qualifies)
        let focus = try await ReferenceFocus(games: games, analyses: jobs, practice: practice)
        #expect(focus.targets.contains { $0.context == .opening } == qualifies)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let resources = DailyResources(linked: [], range: 1000...1600, store: ReferencePuzzleStore(file: file))
        let planner = DailyPlanner(practice: practice, games: games, analyses: jobs, resources: resources, now: ready,
                                   session: .init(minutes: 20, count: 10, samples: false, seed: 7))
        let choices = await planner.choices()
        let firstMiss = try #require(choices.first { $0.original == .miss })
        #expect((firstMiss.slot.use.focus == .skill(.opening)) == qualifies)
        #expect(choices.contains { $0.slot.use.focus == .skill(.opening) } == qualifies)
        if !qualifies {
            #expect(choices.allSatisfy { $0.slot.use.focus == nil })
            #expect(report.recommendation == nil)
            let habit = await practice.suggestedHabit(games: games, analyses: jobs, now: ready)
            #expect(habit == nil)
        }
        if otherMisses == opening.misses {
            for (count, message) in [
                (9, "Not enough analyzed games yet."),
                (14, "Nothing stands out from your usual mistakes.")
            ] {
                let sample = Array(games.prefix(count))
                #expect(SkillReport(items: sample, analyses: jobs).emptyMessage == message)
                #if os(macOS)
                let puzzles = try await resources.store.personalized(games: sample, analyses: jobs, practice: practice,
                    sources: [], engine: LocalEngine()) { _ in Issue.record("Unexpected puzzle scan") }
                #expect(puzzles.puzzles.isEmpty && puzzles.message == message)
                #endif
            }
        }
    }

    @Test func needsRecentIndependentMissesInOnePool() async throws {
        let (games, analyses) = try sample()
        var practice = Practice()
        func focus() async throws -> ReferenceFocus {
            try await ReferenceFocus(games: games + games, analyses: analyses, practice: practice)
        }
        let matches = try await focus()
        try #require(matches.targets.count == 1)
        let target = matches.targets[0]
        #expect(target.context == .opening && target.action == .check)
        #expect(target.earlierGames == 3 && target.laterGames == 1)
        #expect(!matches.possible(Position(), phase: .opening))
        let game = games[0].game
        #expect(matches.possible(game.positions[4], phase: game.phases.at(4)))
        #expect(!matches.possible(game.positions[4], phase: .middle))
        let line = try MixedDecisionTests().line("Na3 h6 Nb1", fen: "rnbqkbnr/pppp1ppp/4p3/8/8/4B3/PPP1PPPP/RN2K2R w KQkq - 0 1")
        let origin = ReferenceOrigin(digest: String(repeating: "a", count: 64), row: 1, ply: 3, label: "Synthetic")
        let returned = ReferencePuzzle(published: "f8b4", line: line, origin: origin)
        #expect(GamePhases([line.board]).at(0) == .opening)
        #expect(matches.possible(line.board, phase: .opening))
        #expect(matches.match(returned) == nil)
        let heldOut = Exercise.game(games[12].id, 4)
        practice.toggleFinding(.skill(.opening), at: heldOut)
        #expect(try await focus().targets.isEmpty)
        practice.toggleFinding(.skill(.opening), at: heldOut)
        #expect(try await focus().targets.count == 1)
        for (items, jobs) in [try sample(split: true), try sample(unstable: true)] {
            #expect(try await ReferenceFocus(games: items, analyses: jobs, practice: practice).targets.isEmpty)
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
    @MainActor @Test(arguments: [false, true])
    func interruptedScanRestartsOnlyItsUnfinishedSearch(rapid: Bool) async throws {
        let engine = LocalEngine()
        let library = Library()
        library.useTemporaryLibrary()
        let item = try sample().0[0]
        let priority = ReferenceScanPriority { library.gameAnalysisActive || engine.workerHold != nil }
        var attempts = 0
        let work = Task {
            try await priority.check {
                attempts += 1
                if attempts == 1 {
                    library.confirmImport([item], analyze: true)
                    priority.interrupt()
                    // A short recheck may finish before the canceled process drains.
                    if rapid { library.setAnalysis(.idle, for: [item]) }
                    try Task.checkCancellation()
                }
                #expect(!library.gameAnalysisActive && engine.workerHold == nil)
                return nil
            }
        }
        defer { work.cancel() }
        if !rapid {
            while attempts == 0 { await Task.yield() }
            engine.updatePool(hold: .lowPower, reduced: false)
            library.setAnalysis(.idle, for: [item])
            await Task.yield()
            #expect(attempts == 1)
            engine.updatePool(hold: nil, reduced: false)
        }
        _ = try await work.value
        #expect(attempts == 2)
    }

    @MainActor @Test func workerPreemptionBeforeViewUpdateIsRetriedOnce() async throws {
        let priority = ReferenceScanPriority { false }
        var attempts = 0
        await #expect(throws: CancellationError.self) {
            try await priority.check(publicScan: true) {
                attempts += 1
                throw CancellationError()
            }
        }
        #expect(attempts == 2)
    }

    @MainActor @Test func manualPauseStopsWaitingReferenceScan() async throws {
        let engine = LocalEngine()
        engine.updatePool(hold: .lowPower, reduced: false)
        let priority = ReferenceScanPriority { engine.workerHold != nil }
        let work = Task {
            try await priority.check(publicScan: true) {
                Issue.record("Manually paused scan restarted")
                return nil
            }
        }
        await Task.yield()
        work.cancel()
        await #expect(throws: CancellationError.self) { try await work.value }
        engine.updatePool(hold: nil, reduced: false)
    }

    @MainActor @Test func gameAnalysisLeavesReferenceScansPending() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("games.pgn")
        try Data("[Event \"Synthetic\"]\n\n1.f3 e5 2.g4 Qh4# 0-1".utf8).write(to: file)
        let source = try await ReferenceSource.importPGN(file, directory: root)
        let rows = try await source.browse(ReferenceFilter())
        let store = ReferencePuzzleStore(file: root.appendingPathComponent("puzzles.sqlite"))
        let engine = LocalEngine()
        let (games, jobs) = try sample()
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([games[0]], analyze: true)
        let allowed: @MainActor @Sendable () -> Bool = { !library.gameAnalysisActive }
        try #require(!allowed())
        for remote in [false, true] {
            await #expect(throws: CancellationError.self) {
                try await store.generate(source: source, rows: rows, engine: engine, publicScan: remote,
                                         canScan: allowed) { _ in Issue.record("Unexpected scan") }
            }
        }
        let choice = try await store.personalized(games: games, analyses: jobs, practice: Practice(),
            sources: [source], engine: engine, canScan: allowed) { _ in Issue.record("Unexpected scan") }
        #expect(choice.puzzles.isEmpty && choice.message?.contains("game analysis") == true)
        let snapshot = try await store.load()
        #expect(snapshot.checked.isEmpty && snapshot.cursors.isEmpty)
        library.setAnalysis(.paused, for: [games[0]])
        #expect(allowed())
    }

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
        let saved = try await store.personalized(games: games, analyses: jobs, practice: practice,
            sources: [source], engine: engine, canScan: { false }) { _ in Issue.record("Unexpected scan") }
        #expect(saved.puzzles.map(\.id) == [puzzle.id])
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
