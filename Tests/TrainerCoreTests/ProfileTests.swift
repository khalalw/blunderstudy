import Foundation
import Testing
@testable import TrainerCore

@MainActor struct ProfileTests {
    @Test func separateSettingsAndRecovery() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let engine = LocalEngine(preferences: defaults)
        engine.automatic = AnalysisProfile(.quick)
        engine.interactive = AnalysisProfile(.deep, interactive: true)
        engine.interactive.memory = 256
        engine.interactive.lines = 4
        let restored = LocalEngine(preferences: defaults)
        #expect(restored.automatic == AnalysisProfile(.quick))
        #expect(restored.interactive == engine.interactive)
        var invalid = restored.automatic
        invalid.threads = 100_000
        defaults.set(try JSONEncoder().encode(invalid), forKey: "analysis.automatic")
        let repaired = LocalEngine(preferences: defaults)
        #expect(repaired.automatic == AnalysisProfile(.standard))
        #expect(repaired.interactive == restored.interactive)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func realProfilesAndCancellation() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let engine = LocalEngine(preferences: defaults)
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: path))
        let game = try #require(PGN.parse(Data("1. f3 e5 2. g4 Qh4# 0-1".utf8)).games.first)
        let ticket = engine.backgroundSession
        engine.automatic = AnalysisProfile(.quick)
        #expect(ticket != engine.backgroundSession)
        for preset in AnalysisProfile.Preset.allCases {
            engine.interactive = AnalysisProfile(preset, interactive: true)
            let rows = try await engine.explore(game: game, ply: 1)
            #expect(rows.count == engine.interactive.lines)
            #expect(Set(rows.compactMap { $0.moves.first }).count == rows.count)
            for row in rows {
                #expect(row.depth > 0 && game.positions[1].replay(row.moves)?.map(\.san) == row.san)
            }
        }
        #expect(try await engine.explore(game: game, ply: 4).isEmpty)
        let mate = try await engine.explore(game: game, ply: 3)
        #expect(mate.first?.san.first == "Qh4#")
        #expect(mate.first?.score == "−M1")
        let operation = Task { try await engine.explore(game: game, ply: 1) }
        try await Task.sleep(for: .milliseconds(20))
        operation.cancel()
        do { _ = try await operation.value; Issue.record("Cancelled search produced results") }
        catch is CancellationError {}
        #expect(engine.backgroundSession != nil)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        let decision = try #require(Decision(.game(item.id, 2), library: [item]))
        let check = try await engine.evaluateInBackground(decision)
        #expect(check.grade == .miss)
        #expect(check.witness != nil)
        #expect(engine.automatic.preset == .quick)
    }
}
