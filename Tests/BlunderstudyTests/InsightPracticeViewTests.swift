import AppKit
import SwiftUI
import Testing
@testable import TrainerCore
@testable import Blunderstudy

@MainActor
struct InsightPracticeViewTests {
    @Test func compareStartsOnlyTheSelectedSamplesPlayerTurnAndHidesInsights() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let pgn = "[White \"Alpha\"]\n[Black \"Beta\"]\n\n1.e4 b5 2.d3 h5 3.g4 f5 4.e5 Nc6 5.g5 1-0"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item], analyze: false)
        var job = GameAnalysis(item)
        // White's 4.e5 ends the opening. Black's reply and White's 5.g5 are in the middlegame.
        for (ply, best) in [(6, "g4f5"), (7, "e7e6"), (8, "g4f5")] {
            let played = game.moves[ply].uci
            let result = Assessment(best: best, bestLine: [best], playedLine: [played],
                                    verdict: "", detail: "", stable: true, grade: .miss,
                                    witness: SearchWitness(discovery: best, best: [best], played: [played]),
                                    scores: MatchedScores(earlyBest: 1300, earlyPlayed: 700, best: 1300, played: 700, agreed: true))
            let review = ReviewedMove(assessment: result, engine: "Fixture", checked: .now)
            if ply == 7 { try job.recordReply(review, at: ply, in: item) }
            else { try job.record(review, at: ply, in: item) }
        }
        library.checkpoint([job])

        var opened = false
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 960, height: 800),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ProgressPage(library: library).workspaceHost(WorkspaceNavigation())
            .defaultAppStorage(defaults).environment(LocalEngine(preferences: defaults)).environment(library)
            .environment(\.accessibilityEnabled, true).environment(\.openPractice, { opened = true }))
        window.contentView = host
        defer { window.contentView = nil }

        func press(_ label: String) async throws {
            func control() -> AnyObject? {
                host.visibleControls { $0 == label || $0.hasPrefix(label + ",") }.first
            }
            try await host.waitForUI { control() != nil }
            try #require(control()?.accessibilityPerformPress?() == true)
        }
        try await press("Insights")
        try await host.waitForUI { host.segments(containing: "Compare") != nil }
        try host.pressSegment("Compare")
        try await press("Sample B")
        try await host.waitForUI { !host.visibleControls { $0.hasPrefix("Review 5. g5 against Beta") }.isEmpty }
        try await press("Practice 1 position")
        try await host.waitForUI { opened && host.segments(containing: "Compare") == nil }
        #expect(library.practice.active?.items == [.game(item.id, 8)])
        #expect(library.practice.attempts.isEmpty)
        #expect(host.visibleControls(named: "Practice 1 position").isEmpty)
    }
}
