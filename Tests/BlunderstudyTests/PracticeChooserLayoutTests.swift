import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor
struct PracticeChooserLayoutTests {
    private struct Chooser: View {
        let library: Library
        let showLabSetup: () -> Void
        @State private var page: Page? = .today
        @State private var focus = StartView.Focus.chooser

        var body: some View {
            StartView(library: library, sync: .constant(SyncRequests()), manual: page == .train, training: .constant(false),
                      page: $page, focus: $focus, showLabSetup: showLabSetup, startCoordinates: { _ in })
        }
    }

    @Test(arguments: [CGSize(width: 1268, height: 792), CGSize(width: 780, height: 512)])
    func changingActivitiesKeepsTheChooserInPlace(size: CGSize) async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        library.confirmImport([LibraryGame(game: game, side: .white, imported: .now)])
        try #require(library.edit { $0.scheduleReview(.sample(Sample.all[0].id), days: 1) })
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(ReplaySpeed.off.rawValue, forKey: "replaySpeed")
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -3900, y: -3900), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        var openedLab = false
        let view = Chooser(library: library) { openedLab = true }
            .defaultAppStorage(defaults).environment(LocalEngine(preferences: defaults))
            .environment(library).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil }

        func frame(_ label: String) throws -> CGRect {
            let element = try #require(whyNotControl(label, in: host), "Missing \(label)")
            return try #require(element.accessibilityFrame?())
        }
        func choose(_ label: String) async throws {
            let button = try #require(whyNotControl(label, in: host), "Missing \(label)")
            try #require(button.accessibilityPerformPress?() == true)
            await Task.yield()
            host.refreshHost()
        }
        func escape() async throws {
            let key = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53))
            try #require(window.performKeyEquivalent(with: key))
            await Task.yield()
            host.refreshHost()
        }
        try #require(try pressReplayArrow(NSRightArrowFunctionKey, in: window))
        let square = "f3, White Pawn"
        try await host.waitForUI { whyNotControl(square, in: host) != nil }
        let board = try frame(square)
        try await choose("Practice something else…")
        let header = try frame("Back to Today")
        let navigation = try frame("Saved reviews")
        #expect(try frame(square) == board)
        #expect(whyNotControl("Calculation", in: host) == nil)
        try await choose("Saved reviews")
        let detail = try frame("Review saved decisions")
        try await choose("Back to Practice")
        try await choose("My mistakes")
        try await host.waitForUI { whyNotControl("Start session", in: host) != nil }
        try await choose("Punish my mistakes")
        let pause = try frame("Pause mistake checks")
        #expect(abs(pause.maxX - detail.maxX) <= 3)
        try await escape()
        try await choose("Back to Practice")
        try await choose("Train a skill")
        #expect(whyNotControl("Puzzles", in: host) != nil)
        try await choose("Calculation")
        let calculation = try frame("Start thinking practice")
        #expect(abs(calculation.maxX - detail.maxX) <= 3)
        #expect(abs(calculation.minX - detail.minX) <= 1)
        try await escape()
        try await choose("Coordinates")
        try host.pressSegment("Squares")
        try await host.waitForUI { defaults.string(forKey: "coordinateMode") == "Squares" }
        try await choose("Back to Train a skill")
        try await escape()
        #expect(try frame("Back to Today") == header)
        #expect(try frame("Saved reviews") == navigation)
        try await choose("Endgame Lab")
        #expect(openedLab && library.lab.current == nil)
        try await escape()
        #expect(try frame(square) == board)
        #expect(whyNotControl("Practice something else…", in: host) != nil)
    }
}
