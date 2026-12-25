import Foundation
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor
struct PuzzleRefillTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var settings: PuzzleReserves {
        var value = PuzzleReserves()
        for skill in ExampleSkill.allCases { value.setTarget(skill == .mate ? 1 : 0, for: skill) }
        return value
    }

    private func waitUntil(_ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(45))
        while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        try #require(done())
    }

    @Test func disabledPausedAndEmptyInventoryNeverReserve() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        let importer = PuzzleImport(file: folder.appendingPathComponent("rows"))
        let refill = PuzzleRefill(store: store, importer: importer)
        let library = Library(), engine = LocalEngine()
        var off = settings
        off.enabled = false
        for config in [
            PuzzleRefill.Configuration(reserves: off, range: 1000...1600, epoch: UUID(), pause: nil),
            .init(reserves: settings, range: 1000...1600, epoch: nil, pause: nil),
            .init(reserves: settings, range: 1000...1600, epoch: UUID(), pause: AnalysisHold.lowPower.rawValue)
        ] {
            refill.configure(config, library: library, engine: engine)
            #expect(!refill.running)
            refill.request(.mate, source: .lichess, combinationsOnly: true)
            #expect(!refill.requested)
        }
        refill.configure(.init(reserves: settings, range: 1000...1600, epoch: UUID(), pause: nil),
                         library: library, engine: engine)
        try await waitUntil { !refill.running }
        #expect(!refill.canRequest(nil, source: .all, combinationsOnly: false))
        #expect(refill.revision == 0)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realRefillDefersToManualWorkAndOnlyConsumesOnInvitation() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])))
        defer { engine.disconnect() }
        let library = Library()
        await library.open(file: folder.appendingPathComponent("Library.sqlite"))
        try #require(library.ready && !library.temporary)
        let before = library.changeNumber
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        let importer = PuzzleImport(file: folder.appendingPathComponent("rows"))
        let file = folder.appendingPathComponent("sample.csv")
        try """
        Themes,Rating,Moves,FEN,PuzzleId,GameUrl
        mate,1100,a4a3 e6g8 f8g8 h6f7,5r1k/6pp/4Q2N/8/q7/8/5PPP/6K1 b - - 0 1,QueenA,
        mate,1200,a5a6 e3g1 f1g1 h3f2,6k1/5ppp/8/Q7/8/4q2n/6PP/5R1K w - - 0 1,QueenB,
        """.write(to: file, atomically: true, encoding: .utf8)
        let report = try await importer.read(file)
        try #require(report.accepted == 2)
        let refill = PuzzleRefill(store: store, importer: importer)
        defer { refill.stop() }
        let config = PuzzleRefill.Configuration(reserves: settings, range: 1000...1600,
                                                epoch: engine.backgroundSession, pause: nil)
        engine.updatePool(hold: .lowPower, reduced: false)
        refill.configure(config, library: library, engine: engine)
        try await waitUntil { refill.canRequest(.mate, source: .lichess, combinationsOnly: true) }
        #expect(!refill.canRequest(.fork, source: .lichess, combinationsOnly: true))
        #expect(!refill.canRequest(nil, source: .collection, combinationsOnly: false))
        refill.request(.mate, source: .lichess, combinationsOnly: true)
        #expect(refill.requested)
        await refill.pauseForManualWork()
        #expect(!refill.running && !refill.requested)
        #expect(try await store.exampleSummary().available.isEmpty)
        engine.updatePool(hold: nil, reduced: false)
        refill.resumeAfterManualWork()
        try await waitUntil { !refill.running }
        let summary = try await store.exampleSummary(combinationsOnly: true)
        try #require(summary.available[.mate] == 1)
        #expect(summary.results.isEmpty)
        // A targeted request while the ordinary target is full must be
        // cancellable without spending the second example or its novelty.
        engine.updatePool(hold: .lowPower, reduced: false)
        refill.request(.mate, source: .lichess, combinationsOnly: true)
        try await waitUntil { refill.status == "Preparing your next puzzle…" }
        refill.cancelRequest()
        try await waitUntil { !refill.running }
        #expect(!refill.requested)
        #expect(try await store.exampleSummary().available[.mate] == 1)
        engine.updatePool(hold: nil, reduced: false)
        let exposure = try await store.exposure(games: library.games, practice: library.practice)
        let focus = ExampleFocus(games: library.games, analyses: library.analyses, practice: library.practice)
        let first = try await store.invite(.mate, focus: focus, excluding: exposure, source: .lichess,
                                           range: config.range, combinationsOnly: true)
        let shown = try #require(first)
        refill.consumed()
        try await waitUntil { !refill.running }
        let after = try await store.exampleSummary()
        #expect(after.available[.mate] == 1)
        let second = try await store.invite(.mate, focus: focus, excluding: exposure, source: .lichess,
                                            range: config.range, combinationsOnly: true)
        let next = try #require(second)
        #expect(shown.example.id != next.example.id)
        refill.consumed()
        try await waitUntil { !refill.running }
        #expect(try await store.exampleSummary().available.isEmpty)
        #expect(try await store.exampleResults().results.isEmpty)
        #expect(!refill.canRequest(.mate, source: .lichess, combinationsOnly: false))
        #expect(library.changeNumber == before)
    }
}
