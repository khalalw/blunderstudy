import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct DetectorMigrationTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("Library.sqlite") }
    private let fixture = MaterialTests()

    private func open() async throws -> Library {
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && !library.temporary && library.problem == nil)
        return library
    }

    private func assessment(_ item: LibraryGame, ply: Int, detector: Int) -> Assessment {
        if ply == 4 {
            var result = fixture.search(fixture.neglected, loss: true).assessment
            result.grade = .miss
            let example = MaterialExample(neglect: fixture.neglected, defense: fixture.defended)
            result.material = MaterialReview([39], .exposed, "Fixture", example: example, detector: detector)
            return result
        }
        let move = item.game.moves[ply].uci
        return Assessment(best: move, bestLine: [move], playedLine: [move], verdict: "Fixture",
                          detail: "", stable: true, material: .init([], .clear, "Fixture", detector: detector))
    }

    private func legacy(_ item: LibraryGame, plies: [Int], state: GameAnalysis.State,
                        v2: Set<Int> = []) throws -> GameAnalysis {
        var job = GameAnalysis(item)
        for ply in plies {
            let review = ReviewedMove(assessment: assessment(item, ply: ply, detector: v2.contains(ply) ? 2 : 12),
                                      engine: "Fixture", checked: fixture.time)
            try job.record(review, at: ply, in: item)
        }
        job.set(state)
        // Reproduce the old writer's queue stamp independently of the new default.
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        object["requestedDetector"] = 12
        return try JSONDecoder().decode(GameAnalysis.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func schema18PreservesDisputeCorrectionsAndRollbackThroughRefresh() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let item = try fixture.item("Nc3")
        let exercise = Exercise.game(item.id, 4)
        var old = try legacy(item, plies: item.playerPlies, state: .idle)
        old.toggleDispute(4)
        let prior = try #require(old.results[4]?.assessment)
        try #require(old.disputed(4) && prior.material?.example != nil)
        var practice = Practice()
        practice.start(items: [exercise], minutes: 5)
        try #require(practice.submit(item.game.moves[4], library: [item], now: fixture.time) == true)
        practice.finish()
        practice.toggleFinding(.material, at: exercise, now: fixture.time)
        practice.explain(exercise, reason: nil, note: "Synthetic correction", now: fixture.time)
        practice.scheduleReview(exercise, days: 3, now: fixture.time)
        let due = try #require(practice.dueDate(exercise))
        let store = try LocalStore(file: file)
        try store.save(adding: [item.record], practice: JSONEncoder().encode(practice), revision: 0, analyses: [old])
        try Connection.transaction(path: file.path) { try $0.run("PRAGMA user_version = 18") }

        let first = try await open()
        #expect(first.analyses[item.id]?.pending(in: item) == [0, 2])
        let history = MaterialHistory(items: first.games, analyses: first.analyses)
        #expect(history.screened == 0 && history.rows.count == 1 && history.rows.first?.disputed == true)
        for ply in [0, 2] {
            let ticket = try #require(first.nextAnalysis(session: UUID()))
            try #require(ticket.ply == ply)
            await first.analyze(ticket, engineName: "Fixture") { _ in
                assessment(item, ply: ply, detector: MaterialReview.version)
            }
        }
        let restored = try await open()
        let job = try #require(restored.analyses[item.id])
        #expect(!restored.hasQueuedAnalysis && job.disputed(4) && job.results[4]?.assessment == prior)
        #expect(job.results[0]?.assessment.material?.detector == MaterialReview.version)
        #expect(job.earlier?[0]?.first?.assessment.material?.detector == 12)
        #expect(restored.games.first?.game.raw == item.game.raw && restored.practice.attempts == practice.attempts)
        #expect(restored.practice.dueDate(exercise) == due && restored.practice.contested(.material, at: exercise))
        #expect(restored.practice.accounts(for: exercise).last?.note == "Synthetic correction")

        let copies = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-v19-") }
        try #require(copies.count == 1)
        // Inspect the original snapshot without opening it through the new migrator.
        let backup = try Connection.transaction(path: copies[0].path) { db in
            #expect(try db.number("PRAGMA user_version") == 18)
            return try LocalStore.snapshot(db, recover: false)
        }
        #expect(backup.revision == 1 && backup.games == [item.record])
        #expect(backup.practice?.attempts == practice.attempts && backup.practice?.dueDate(exercise) == due)
        let original = try #require(backup.analyses.first)
        #expect(original.state == .idle && original.disputed(4) && original.results[4]?.assessment == prior)
        #expect(original.results[0]?.assessment.material?.detector == 12 && original.earlier == nil)
    }

    @Test(arguments: [GameAnalysis.State.paused, .idle])
    func interruptedLegacyJobsStayStoppedUntilResumed(state: GameAnalysis.State) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let item = try fixture.item("Nc3")
        let old = try legacy(item, plies: [0], state: state)
        let store = try LocalStore(file: file)
        try store.save(adding: [item.record], practice: JSONEncoder().encode(Practice()), revision: 0, analyses: [old])
        try Connection.transaction(path: file.path) { try $0.run("PRAGMA user_version = 18") }
        let restored = try await open()
        #expect(restored.analyses[item.id]?.state == state && !restored.hasQueuedAnalysis)
        #expect(restored.changeNumber == 2)
        #expect(throws: StorageError.self) { try store.checkpoint([old], revision: 1) }
        restored.setAnalysis(.queued, for: [item])
        let resumed = try await open()
        let ticket = try #require(resumed.nextAnalysis(session: UUID()))
        #expect(ticket.ply == 2)
        resumed.setAnalysis(.idle, for: [item])
        let stopped = try await open()
        #expect(!stopped.hasQueuedAnalysis && stopped.analyses[item.id]?.results.count == 1)
    }

    @Test(arguments: [0, 1, 2])
    func stoppedV12UpgradeWithCompleteOlderReportsStaysStopped(refreshed: Int) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let item = try fixture.item("Nc3")
        let remaining = Set(item.playerPlies.dropFirst(refreshed))
        let old = try legacy(item, plies: item.playerPlies, state: .idle, v2: remaining)
        try LocalStore(file: file).save(adding: [item.record], practice: JSONEncoder().encode(Practice()),
                                        revision: 0, analyses: [old])
        try Connection.transaction(path: file.path) { try $0.run("PRAGMA user_version = 18") }
        let restored = try await open()
        let saved = try #require(restored.analyses[item.id])
        #expect(saved.state == .idle && !restored.hasQueuedAnalysis)
        #expect(saved.results.mapValues(\.assessment) == old.results.mapValues(\.assessment))
        #expect(saved.pending(in: item) == item.playerPlies)
        restored.setAnalysis(.queued, for: [item])
        let resumed = try await open()
        #expect(resumed.nextAnalysis(session: UUID())?.ply == 0)
    }

    @Test(arguments: [false, true])
    func activeRoleKeepsItsSourceAcrossSelectionCommitAndRestart(punish: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let item = try fixture.item("Nc3")
        var old = try legacy(item, plies: item.playerPlies, state: .idle)
        func role(_ move: String, runner: String) -> EpisodeLine {
            EpisodeLine(moves: [move], earlier: [move], proof: .unique([.engine(gap: 400, runner: [runner])]))
        }
        let pair = MistakeEpisode(id: UUID(), gameID: item.id, ply: 4, prevention: role("h5e5", runner: "b1c3"),
                                  punishment: role("f6h5", runner: "b8c6"), effect: .absent, consequence: "Fixture",
                                  exact: false, checked: fixture.time, engine: "Fixture", sourceDate: fixture.time)
        try old.recordEpisode(EpisodeCheck(episode: pair), at: 4, in: item)
        try LocalStore(file: file).save(adding: [item.record], practice: JSONEncoder().encode(Practice()),
                                        revision: 0, analyses: [old])
        try Connection.transaction(path: file.path) { try $0.run("PRAGMA user_version = 18") }
        let library = try await open()
        let session = UUID()
        let exercise = punish ? pair.punish : pair.prevent
        let others: Set<Exercise> = [.game(item.id, 0), .game(item.id, 2)]
        let started = try #require(library.nextAnalysis(session: session, excluding: others))
        try #require(started.ply == 4)
        // Issue a real paired turn while the old source is being rechecked.
        await library.analyze(started, engineName: "Fixture") { _ in
            try #require(library.edit {
                $0.start(items: [exercise], minutes: 5, games: [item], analyses: library.analyses, now: item.imported)
            })
            return assessment(item, ply: 4, detector: MaterialReview.version)
        }
        try #require(library.practice.active?.current == exercise && library.analysisProblem == nil)
        #expect(!library.validScreen(started, nil))
        #expect(library.nextAnalysis(session: session, excluding: others) == nil)
        let resumed = try await open()
        try #require(resumed.practice.active?.pair?.episode == pair)
        for ply in [0, 2] {
            let next = try #require(resumed.nextAnalysis(session: session))
            try #require(next.ply == ply)
            await resumed.analyze(next, engineName: "Fixture") { _ in
                assessment(item, ply: ply, detector: MaterialReview.version)
            }
        }
        #expect(resumed.hasQueuedAnalysis && resumed.nextAnalysis(session: session) == nil)
        let held = try #require(resumed.analyses[item.id])
        #expect(held.results[4]?.assessment == old.results[4]?.assessment && held.episode(at: 4) == pair)
        #expect(held.earlier?[4] == nil && held.pending(in: item) == [4])
        let other = try fixture.item("Nc3", name: "Another", opening: "1.e3 e5 2.Qh5 Nf6")
        resumed.confirmImport([other], analyze: true)
        #expect(resumed.nextAnalysis(session: session)?.gameID == other.id)
        resumed.setAnalysis(.paused, for: [other])
        try #require(resumed.edit { $0.finish() })
        let released = try #require(resumed.nextAnalysis(session: session))
        #expect(released.gameID == item.id && released.ply == 4)
        await resumed.analyze(released, engineName: "Fixture") { _ in
            assessment(item, ply: 4, detector: MaterialReview.version)
        }
        let final = try await open()
        let updated = try #require(final.analyses[item.id])
        #expect(updated.results[4]?.assessment.material?.current == true && updated.episode(at: 4) == nil)
        #expect(updated.earlier?[4]?.count == 1 && updated.earlier?[4]?.first?.assessment == old.results[4]?.assessment)
    }
}
