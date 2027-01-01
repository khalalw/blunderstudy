import AppKit
import SwiftUI
import Testing
@testable import TrainerCore
@testable import Blunderstudy

@MainActor
struct SimilarPracticeTests {
    private func examples() throws -> (Library, [LibraryGame]) {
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
        return (library, games)
    }

    enum Change { case unrelated, dispute, lostProof }

    @Test(arguments: [Change.unrelated, .dispute, .lostProof])
    func checkpointsKeepSimilarPositionsAvailableAndStartsCheckTheExamples(_ change: Change) async throws {
        let (library, games) = try examples()
        let original = Exercise.game(games[0].id, 0)
        let other = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 Nc6 1-0".utf8)).games.first)
        let background = LibraryGame(game: other, side: .white, imported: .distantPast)
        library.confirmImport([background])
        var job = GameAnalysis(background)
        let analysis = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["e2e4"],
                                  verdict: "", detail: "", stable: true, grade: .sound)
        try job.record(.init(assessment: analysis, engine: "Fixture", checked: .now), at: 0, in: background)

        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let navigation = WorkspaceNavigation()
        var playback: UUID? = UUID()
        let link = SimilarPracticeLink(library: library, exercise: original,
                                       playback: Binding(get: { playback }, set: { playback = $0 }))
        let host = NSHostingView(rootView: link.workspaceHost(navigation).environment(library)
            .defaultAppStorage(defaults).environment(LocalEngine(preferences: defaults))
            .environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1070, height: 790),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }

        // Publish before every check, including while the initial search runs.
        func saving() -> AnyObject? {
            library.checkpoint([job])
            host.refreshHost()
            return whyNotControl("Practice similar positions", in: host)
        }
        try await host.waitForUI { saving() != nil }
        for _ in 0..<5 {
            try #require(saving() != nil)
            await Task.yield()
        }
        let button = try #require(saving())
        switch change {
        case .unrelated: break
        case .dispute:
            try #require(library.edit { $0.toggleFinding(.skill(.mate), at: original) })
        case .lostProof:
            // The move and its grade stay the same but a selected example loses its proof.
            let item = games[2]
            var updated = try #require(library.analyses[item.id])
            var result = try #require(updated.results[0]?.assessment)
            result.witness = nil
            try updated.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 0, in: item)
            library.checkpoint([updated])
        }
        // Press the rendered button before yielding to the replacement search.
        try #require(button.accessibilityPerformPress?() == true)
        switch change {
        case .unrelated:
            try await host.waitForUI { !navigation.isEmpty && whyNotControl("Back to feedback", in: host) != nil }
            #expect(playback == nil)
        case .dispute, .lostProof:
            try await host.waitForUI {
                if change == .dispute { return whyNotControl("Practice similar positions", in: host) == nil }
                return accessiblePracticeText(host).contains("Checkmate · 2 games")
            }
            #expect(navigation.isEmpty && playback != nil)
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func blindReviewPreservesTheFirstAnswer(_ scheme: ColorScheme) async throws {
        let (library, games) = try examples()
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
