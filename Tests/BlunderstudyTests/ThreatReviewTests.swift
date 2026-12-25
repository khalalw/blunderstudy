import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor @Suite(.serialized)
struct ThreatReviewTests {
    @Test func onlyTheThreeLargestGainsGetArrows() throws {
        let board = try Position(fen: "4k3/7q/1p1p1p2/8/1R1R1R1R/8/8/K7 w - - 0 1")
        let display = ThreatDisplay(position: board, map: ThreatMap(board), selected: nil) { _ in }
        #expect(display.map.threats.count == 4)
        #expect(display.arrows.map(\.gain) == [9, 1, 1])
        #expect(display.arrows.first?.move.uci == "h4h7")
    }

    @Test func playAndPausedPracticeHideTheWholeInspector() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = Library()
        library.useTemporaryLibrary()
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 980, height: 680),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil }
        let engine = LocalEngine(preferences: defaults)
        let game = try LocalGame(line: LabLine(start: Position()), side: .white, opponent: .stockfish(skill: 3))
        let sparring = NSHostingView(rootView: LocalGameView(game: game, close: {})
            .environment(library).environment(engine).defaultAppStorage(defaults).environment(\.accessibilityEnabled, true))
        window.contentView = sparring
        #expect(whyNotControl("Show threats", in: sparring) == nil)
        let analyze = try #require(whyNotControl("Analyze from here", in: sparring))
        try #require(analyze.accessibilityPerformPress?() == true)
        await Task.yield()
        try #require(whyNotControl("Back to game", in: sparring) != nil)
        #expect(whyNotControl("Show threats", in: sparring) == nil)

        defaults.set(true, forKey: "play.browserHandoff")
        let online = OnlinePlay(defaults: defaults)
        let session = try AnalysisSession(AnalysisBoard())
        let host = NSHostingView(rootView: AnalysisBoardView(session: session, library: library)
            .environment(library).environment(engine).environment(online)
            .defaultAppStorage(defaults).environment(\.accessibilityEnabled, true))
        window.contentView = host
        #expect(online.locked)
        #expect(whyNotControl("Show threats", in: host) == nil)
        online.confirmPreviousGameEnded()
        await Task.yield()
        let toggle = try #require(whyNotControl("Show threats", in: host))
        try #require(toggle.accessibilityPerformPress?() == true)
        await Task.yield()
        try #require(library.edit { $0.start(items: [.sample(Sample.all[0].id)], minutes: 0) })
        await Task.yield()
        #expect(whyNotControl("Show threats", in: host) == nil)
        #expect(whyNotControl("Inspect a piece", in: host) == nil)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func analyzeInspectsAPinnedDefenderWithoutMovingIt(_ scheme: ColorScheme) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = Library()
        library.useTemporaryLibrary()
        let start = try Position(fen: "k3r3/8/8/3p4/8/2R5/4N3/4K3 b - - 0 1")
        let session = try AnalysisSession(AnalysisBoard(start: start))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1050, height: 732),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defaults.set(BoardTheme.slate.rawValue, forKey: "boardTheme")
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let host = BoardEventHost(rootView: AnalysisBoardView(session: session, library: library)
            .environment(library).environment(LocalEngine(preferences: defaults)).defaultAppStorage(defaults)
            .environment(\.accessibilityEnabled, true).environment(\.colorScheme, scheme))
        window.contentView = host
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }

        func refresh() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            host.layoutSubtreeIfNeeded()
        }
        func press(_ label: String) async throws {
            let control = try #require(whyNotControl(label, in: host), "Missing \(label)")
            try #require(control.accessibilityPerformPress?() == true)
            try await refresh()
        }
        func mouse(_ type: NSEvent.EventType, at label: String) async throws {
            let cell = try #require(whyNotControl(label, in: host))
            let rect = try #require(cell.accessibilityFrame?())
            let point = window.convertPoint(fromScreen: CGPoint(x: rect.midX, y: rect.midY))
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.sendEvent(event)
            try await refresh()
        }
        func snapshot(_ name: String) async throws {
            guard let dir = ProcessInfo.processInfo.environment["THREAT_SCREENSHOTS"] else { return }
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: URL(filePath: dir).appending(path: "\(name)-\(scheme == .dark ? "dark" : "light").png"))
        }

        try await refresh()
        #expect(whyNotControl("Inspect a piece", in: host) == nil)
        try await press("Show threats")
        try await mouse(.leftMouseDown, at: "d5, Black Pawn")
        try await mouse(.leftMouseDragged, at: "d4, Empty")
        try await mouse(.leftMouseUp, at: "d4, Empty")
        try #require(session.tree.ply == 1)
        try await snapshot("easy-threat")
        #expect(whyNotControl("c3, White Rook, new threat from Pawn d4 if it were their turn", in: host) != nil)
        try await mouse(.leftMouseDown, at: "c3, White Rook")
        try await mouse(.leftMouseUp, at: "c3, White Rook")
        try await snapshot("pinned-defender")
        #expect(whyNotControl("e2, White Knight, pinned", in: host) != nil)
        #expect(whyNotControl("d4, Black Pawn, attacker", in: host) != nil)
        #expect(session.tree.ply == 1)
        try await press("Done inspecting")
        let back = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{f702}", charactersIgnoringModifiers: "\u{f702}",
            isARepeat: false, keyCode: 123))
        try #require(window.performKeyEquivalent(with: back))
        try await refresh()
        #expect(session.tree.position == start)
        #expect(whyNotControl("c3, White Rook, new threat from Pawn d4 if it were their turn", in: host) == nil)
        try session.reset(to: Position(), side: .white)
        try await refresh()
        try await press("Show threats")
        try await snapshot("no-threats")
        #expect(whyNotControl("e2, White Pawn", in: host) != nil)
    }
}
