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
        func add(_ name: String, daysAgo: Int, ply: Int) throws -> LibraryGame {
            let pgn = """
            [White "Alpha"]
            [Black "\(name)"]
            \(insightFinish(daysAgo: daysAgo))

            1.e4 b5 2.d3 h5 3.g4 f5 4.e5 Nc6 5.g5 1-0
            """
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let item = LibraryGame(game: game, side: .white, imported: .distantPast)
            library.confirmImport([item], analyze: false)
            var job = GameAnalysis(item)
            let best = "g4f5", played = game.moves[ply].uci
            let result = Assessment(best: best, bestLine: [best], playedLine: [played],
                                    verdict: "", detail: "", stable: true, grade: .miss,
                                    witness: SearchWitness(discovery: best, best: [best], played: [played]),
                                    scores: MatchedScores(earlyBest: 1300, earlyPlayed: 700, best: 1300, played: 700, agreed: true))
            try job.record(ReviewedMove(assessment: result, engine: "Fixture", checked: .now), at: ply, in: item)
            library.checkpoint([job])
            return item
        }
        // A contains a recent middlegame choice and B an older opening choice.
        _ = try add("Gamma", daysAgo: 10, ply: 8)
        let item = try add("Beta", daysAgo: 45, ply: 6)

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
        try await host.waitForUI { !host.visibleControls { $0.hasPrefix("Review 5. g5 against Gamma") }.isEmpty }
        try await press("Sample B")
        try await host.waitForUI { !host.visibleControls { $0.hasPrefix("Review 4. e5 against Beta") }.isEmpty }
        try await press("Practice 1 position")
        try await host.waitForUI { opened && host.segments(containing: "Compare") == nil }
        #expect(library.practice.active?.items == [.game(item.id, 6)])
        #expect(library.practice.attempts.isEmpty)
        #expect(host.visibleControls(named: "Practice 1 position").isEmpty)
    }
}

func insightFinish(daysAgo: Int) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = .gmt
    format.dateFormat = "yyyy.MM.dd"
    let day = format.string(from: Date.now.addingTimeInterval(-Double(daysAgo) * 86400))
    return """
    [EndDate "\(day)"]
    [EndTime "12:00:00"]
    [Timezone "UTC"]
    """
}
