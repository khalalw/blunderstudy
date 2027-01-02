import AppKit
import SwiftUI
import Testing
@testable import TrainerCore
@testable import Blunderstudy

@MainActor
struct InsightPracticeViewTests {
    @Test func aStaleSelectionStaysVisibleAndCannotStartPractice() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 Nc6 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item], analyze: false)
        let move = game.moves[2].uci
        let answer = Assessment(best: move, bestLine: [move], playedLine: [move], verdict: "", detail: "",
            stable: true, grade: .sound, witness: SearchWitness(discovery: move, best: [move], played: [move]),
            scores: MatchedScores(earlyBest: 1100, earlyPlayed: 1100, best: 1100, played: 1100, agreed: true))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: answer, engine: "Fixture", checked: .now), at: 2, in: item)
        library.checkpoint([job])
        let moment = GameMoment(item: item, ply: 2)
        func view(_ revision: Int) -> some View {
            InsightPracticeButton(library: library, moments: [moment])
                .environment(\.reportRevision, revision).environment(\.accessibilityEnabled, true)
        }
        let host = NSHostingView(rootView: view(library.changeNumber))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 260, height: 120),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let start = "Practice 1 position"
        try await host.waitForUI { whyNotControl(start, in: host) != nil }
        let prior = try #require(whyNotControl(start, in: host))
        try #require(library.edit { $0.scheduleReview(moment.id, days: 7) })
        try await host.waitForUI { whyNotControl("Checking eligible positions", in: host) != nil }
        #expect(whyNotControl(start, in: host) == nil)
        _ = prior.accessibilityPerformPress?()
        #expect(library.practice.active == nil)
        host.rootView = view(library.changeNumber)
        try await host.waitForUI { whyNotControl("Why no positions are ready", in: host) != nil }
        #expect(whyNotControl(start, in: host) == nil)
    }

    @Test(arguments: [false, true])
    func compareStartsPracticeOnlyFromTheSelectedSampleOrPeriod(trends: Bool) async throws {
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
        if trends {
            try host.pressSegment("Trends")
            try await host.waitForUI { host.segments(containing: "Weekly") != nil }
            try host.pressSegment("Weekly")
            let date = try #require(item.game.playedAt)
            let start = ReportPeriod.week.interval(containing: date).start
            try await press("Week of " + start.formatted(.dateTime.month().day().year()))
        } else {
            try await press("Sample B")
        }
        try await host.waitForUI { !host.visibleControls { $0.hasPrefix("Review 4. e5 against Beta") }.isEmpty }
        #expect(host.visibleControls { $0.hasPrefix("Review 5. g5 against Gamma") }.isEmpty)
        try await press("Practice 1 position")
        try await host.waitForUI { opened && host.segments(containing: "Compare") == nil }
        #expect(library.practice.active?.items == [.game(item.id, 6)])
        #expect(library.practice.attempts.isEmpty)
        #expect(host.visibleControls(named: "Practice 1 position").isEmpty)
    }

    @Test func practiceUsesOnlyTheSelectedOpeningLosses() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        var games = [LibraryGame]()
        var jobs = [GameAnalysis]()
        for (peer, reply, result) in [("Maple", "c6", "1-0"), ("Oak", "Nc6", "0-1"),
                                      ("Pine", "d6", "1/2-1/2"), ("Cedar", "Na6", "1/2-1/2")] {
            let pgn = """
            [White "Student"]
            [Black "\(peer)"]

            1.e4 b5 2.d3 h5 3.g4 f5 4.e5 \(reply) 5.g5 \(result)
            """
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let item = LibraryGame(game: game, side: .white, imported: .distantPast)
            var job = GameAnalysis(item)
            // The opening closes after 4.e5. Oak missed, Cedar crossed the edge
            // threshold on a sound move, Pine lacks a review and Maple won.
            for ply in [6, 8] where ply == 6 || peer != "Pine" {
                let played = game.moves[ply].uci
                let best = ply == 6 ? played : "g4f5"
                let small = ply == 8 && peer == "Cedar"
                let after = ply == 6 ? 1300 : small ? 1290 : 700
                var assessment = Assessment(best: best, bestLine: [best], playedLine: [played],
                    verdict: "", detail: "", stable: true, grade: ply == 6 || small ? .sound : .miss,
                    witness: SearchWitness(discovery: best, best: [best], played: [played]),
                    scores: MatchedScores(earlyBest: 1300, earlyPlayed: after, best: 1300, played: after, agreed: true))
                if small {
                    let top = try #require(SearchLine("info depth 18 score cp 51 wdl 300 700 0 pv \(best)"))
                    let actual = try #require(SearchLine("info depth 18 score cp 49 wdl 290 710 0 pv \(played)"))
                    let pair = ReviewStanding(Comparison(best: top, played: actual, practiceTolerance: false))
                    assessment.reviewEvidence = ReviewEvidence(early: pair, late: pair, playedWasBest: false)
                }
                try job.record(.init(assessment: assessment, engine: "Fixture", checked: .now), at: ply, in: item)
            }
            games.append(item)
            jobs.append(job)
        }
        library.confirmImport(games, analyze: false)
        library.checkpoint(jobs)
        let scope = ReportScope(pool: MaterialPool(games[0]), days: 0)
        var opened = false
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 960, height: 860),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: GameFlowInsightsView(library: library, scope: scope, side: nil)
            .environment(\.accessibilityEnabled, true).environment(\.openPractice, { opened = true }))
        window.contentView = host
        defer { window.contentView = nil }
        func select(_ label: String) async throws {
            try await host.waitForUI { host.segments(containing: label) != nil }
            try host.pressSegment(label)
        }
        let practice = "Practice 1 position"
        try await select("Better, no win (3)")
        try await select("Unknown 1")
        try await host.waitForUI { !host.visibleControls { $0.contains("Pine") && $0.contains("Unknown") }.isEmpty }
        #expect(host.visibleControls { $0.hasPrefix("Practice ") }.isEmpty)
        try await select("Middlegame 2")
        try await host.waitForUI { !host.visibleControls(named: "Practice 2 positions").isEmpty }
        #expect(!host.visibleControls { $0.contains("against Cedar") && $0.hasSuffix("Sound") }.isEmpty)
        try #require(host.visibleControls(named: "Misses only").first?.accessibilityPerformPress?() == true)
        try await host.waitForUI { !host.visibleControls(named: practice).isEmpty }
        #expect(host.segments(containing: "Middlegame 2") != nil)
        #expect(host.visibleControls { $0.contains("against Cedar") }.isEmpty)
        #expect(!host.visibleControls { $0.hasPrefix("Review before 5. g5 against Oak") && $0.hasSuffix("Miss") }.isEmpty)
        try #require(host.visibleControls(named: practice).first?.accessibilityPerformPress?() == true)
        try await host.waitForUI { opened }
        #expect(library.practice.active?.items == [.game(games[1].id, 8)])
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
