import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct LabHintTests {
    private func session(_ library: Library, engine: LocalEngine, dailyNext: (() -> Void)? = nil) throws -> NSWindow {
        _ = NSApplication.shared
        let run = try #require(library.lab.current)
        let view = LabSession(library: library, run: run, dailyNext: dailyNext, close: {})
            .environment(library).environment(engine).environment(\.accessibilityEnabled, true)
            .environment(\.scenePhase, .active)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1050, height: 720),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        return window
    }

    private func press(_ key: String, code: UInt16, in window: NSWindow) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
            isARepeat: false, keyCode: code))
        return window.performKeyEquivalent(with: event)
    }

    @Test func unavailableHintKeepsLegacyDailySkip() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let line = try LabLine(start: Position(fen: "6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1"))
        let seed = LabExercise(source: .study("Fixture"), line: line, goal: .win, evidence: "Fixture")
        try #require(library.startLab(seed))
        var skipped = false
        let window = try session(library, engine: LocalEngine(), dailyNext: { skipped = true })
        defer { window.contentView = nil }
        let host = try #require(window.contentView)
        try await host.waitForUI { whyNotControl("Skip position", in: host)?.isAccessibilityEnabled?() == true }
        #expect(!accessiblePracticeText(host).contains("Hint"))
        #expect(try !press("h", code: 4, in: window))
        #expect(try press("s", code: 1, in: window))
        #expect(skipped && library.lab.current?.assisted == false && library.lab.cards.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func preparationDoesNotRevealOrScheduleUntilTheShortcut() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let engine = LocalEngine()
        defer { engine.disconnect() }
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: path))
        let line = try LabLine(start: Position(fen: "6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1"))
        let seed = try await engine.labSeed(line, source: .study("Fixture"))
        try #require(library.startLab(seed))
        let window = try session(library, engine: engine)
        defer { window.contentView = nil }
        let host = try #require(window.contentView)
        try await host.waitForUI { accessiblePracticeText(host).contains("Hint") }
        engine.disconnect()
        try await host.waitForUI { !accessiblePracticeText(host).contains("Hint") }
        #expect(try !press("h", code: 4, in: window))
        try await engine.connect(URL(fileURLWithPath: path))
        try await host.waitForUI { accessiblePracticeText(host).contains("Hint") }
        #expect(library.lab.current?.hintSquare == nil && library.lab.cards.isEmpty)
        let mate = try #require(line.board.parse("a1a8"))
        try #require(try press("h", code: 4, in: window))
        #expect(library.lab.current?.hintSquare == mate.from && library.lab.cards.count == 1)
        // This host still holds the original run, whose token is now stale.
        try await host.waitForUI { !accessiblePracticeText(host).contains("Hint") }
        #expect(try !press("h", code: 4, in: window))
        #expect(library.lab.current?.hints?.count == 1)
    }
}
