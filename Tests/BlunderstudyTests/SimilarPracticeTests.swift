import AppKit
import SwiftUI
import Testing
@testable import TrainerCore
@testable import Blunderstudy

@MainActor
struct SimilarPracticeTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func blindReviewPreservesTheFirstAnswer(_ scheme: ColorScheme) async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        var games = [LibraryGame]()
        var jobs = [GameAnalysis]()
        for (name, rook, file, played) in [("Maple", "3R2K1", "d", "h3"), ("Ash", "R5K1", "a", "Ra8#"),
                                           ("Cedar", "2R3K1", "c", "Rc3")] {
            let pgn = """
            [White "Student"]
            [Black "\(name)"]
            [SetUp "1"]
            [FEN "6k1/5ppp/8/8/8/8/5PPP/\(rook) w - - 0 1"]

            1.\(played) 1-0
            """
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let item = LibraryGame(game: game, side: .white, imported: .distantPast)
            let best = file + "1" + file + "8", actual = game.moves[0].uci
            let score = actual == best ? 2000 : 1000
            let result = Assessment(best: best, bestLine: [best], playedLine: [actual],
                verdict: "", detail: "", stable: true, grade: actual == best ? .sound : .miss,
                witness: SearchWitness(discovery: best, best: [best], played: [actual]),
                scores: MatchedScores(earlyBest: 2000, earlyPlayed: score, best: 2000, played: score, agreed: true))
            var job = GameAnalysis(item)
            try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 0, in: item)
            games.append(item)
            jobs.append(job)
        }
        library.confirmImport(games, analyze: false)
        library.checkpoint(jobs)
        let original = Exercise.game(games[0].id, 0)
        try #require(library.beginDecisions([original], minutes: 0))
        library.displayExercise(original, rate: 0)
        let move = try #require(games[0].game.positions[0].parse("Rd8"))
        try #require(library.edit { $0.submit(move, library: games, analyses: library.analyses) })
        let answer = try #require(library.practice.answer)
        try #require(answer.score == .sound)
        let session = try #require(library.practice.active)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1070, height: 790),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        var host: NSView = NSHostingView(rootView: SessionView(library: library, session: session, close: {})
            .workspaceHost(WorkspaceNavigation()).environment(library)
            .defaultAppStorage(defaults).environment(LocalEngine(preferences: defaults))
            .environment(\.accessibilityEnabled, true).environment(\.colorScheme, scheme))
        window.contentView = host
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        try await host.waitForUI { whyNotControl("Details", in: host) != nil }
        func press(_ label: String, at line: SourceLocation = #_sourceLocation) async throws {
            try await host.waitForUI({ whyNotControl(label, in: host) != nil }, sourceLocation: line)
            let button = try #require(whyNotControl(label, in: host), "Missing \(label)")
            try #require(button.accessibilityPerformPress?() == true)
            await Task.yield()
            host.refreshHost()
        }
        func enter(_ square: String) async throws {
            let cell = try #require(whyNotControl(square, in: host))
            let actions = try #require(cell.accessibilityCustomActions?())
            let select = try #require(actions.first { $0.name == "Select \(square)" })
            try #require(select.handler?() == true)
            await Task.yield()
            host.refreshHost()
        }
        let due = library.practice.dueDate(original)
        try await press("Practice similar positions")
        try await press("Back to feedback")
        try await host.waitForUI { whyNotControl("Practice similar positions", in: host) != nil }

        // Native hit testing can stop at the covered inspector in an offscreen
        // host. Present just the new page to exercise its scroll controls.
        let set = try #require(library.practice.similarDecisions(to: original, games: games, analyses: library.analyses))
        host = NSHostingView(rootView: SimilarPractice(library: library, set: set)
            .workspaceHost(WorkspaceNavigation()).environment(library)
            .defaultAppStorage(defaults).environment(LocalEngine(preferences: defaults))
            .environment(\.accessibilityEnabled, true).environment(\.colorScheme, scheme))
        window.contentView = host
        for index in 0..<2 {
            try await host.waitForUI { whyNotControl("Back to feedback", in: host) != nil }
            let blind = accessiblePracticeText(host)
            for hidden in ["Maple", "Ash", "Cedar", "Checkmate", "Compare positions", "Ra8#", "Rc8#"] {
                #expect(!blind.contains(hidden))
            }
            let file = whyNotControl("a1, White Rook", in: host) == nil ? "c" : "a"
            try await enter(file + "1")
            try await enter(file + "8")
            try await press("Compare positions")
            try await host.waitForUI { whyNotControl("Back to practice", in: host) != nil }
            try await press("Back to practice")
            if index == 0 {
                try await press("Try again")
                try await host.waitForUI { !accessiblePracticeText(host).contains("Compare positions") }
                try await enter(file + "1")
                try await enter(file + "8")
                try await press("Next position")
            } else {
                try await host.waitForUI { whyNotControl("Try an unfamiliar position", in: host) != nil }
            }
        }
        #expect(library.practice.answer == answer)
        #expect(library.practice.attempts.count == 1 && library.practice.active == session)
        #expect(library.practice.dueDate(original) == due)
    }
}
