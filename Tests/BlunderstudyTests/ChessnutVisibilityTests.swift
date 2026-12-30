import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

/// Exercise the same mounted views that sit behind Settings. No Bluetooth
/// connection, saved account or engine process is needed.
@Suite(.serialized) @MainActor
struct ChessnutVisibilityTests {
    private func mounted(_ view: some View, run: (NSWindow, (Bool, Bool) -> Void) throws -> Void) throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = Library()
        library.useTemporaryLibrary()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1140, height: 760),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let content = view.defaultAppStorage(defaults)
            .environment(LocalEngine(preferences: defaults)).environment(library)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: content.workspaceCovered(false).environment(\.chessnutEnabled, true))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try run(window) { enabled, covered in
            host.rootView = content.workspaceCovered(covered).environment(\.chessnutEnabled, enabled)
            host.layoutSubtreeIfNeeded()
        }
    }

    private func labels(_ window: NSWindow) -> Set<String> {
        Set((window.contentView?.accessibilityChildren() ?? []).compactMap { child in
            let element = child as AnyObject
            if element.accessibilityRole?() == .staticText { return element.accessibilityValue?() }
            return element.accessibilityLabel?()
        })
    }

    // The lobby's scroll view exposes the native switch separately from its text.
    private func hasSwitch(_ view: NSView?) -> Bool {
        guard let view else { return false }
        return view is NSSwitch || view.subviews.contains { hasSwitch($0) }
    }

    @Test func lobbyReturnsToScreenAndRequiresFreshSelection() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let play = OnlinePlay(defaults: defaults)
        let library = Library()
        library.useTemporaryLibrary()
        let lobby = PlayView(library: library, page: .constant(.play), destination: .constant(.lichess)).environment(play)
        try mounted(lobby) { window, update in
            #expect(hasSwitch(window.contentView))
            play.setChessnut(true)
            play.hideBoard = true
            let report = try #require(play.sensor.connection.immediateInput)
            let start = try #require(ChessnutPlacement(pieces: Array(Position().pieces)))
            report(start, .zero)
            try #require(play.sensor.ready)
            update(true, true)
            update(false, true)
            #expect(!play.chessnut && !play.hideBoard && !play.sensor.ready)
            #expect(play.sensor.orientation == nil && play.sensor.instruction.isEmpty)
            update(false, false)
            #expect(!hasSwitch(window.contentView))
            update(true, false)
            #expect(hasSwitch(window.contentView))
            report(start, .zero)
            #expect(!play.chessnut && !play.sensor.ready)
        }
    }

    @Test func sparringAndAnalysisHideHardwareActions() throws {
        try mounted(SparringSetup()) { window, update in
            #expect(labels(window).contains("Use Chessnut"))
            update(false, false)
            #expect(!labels(window).contains("Use Chessnut"))
            #expect(labels(window).contains("Start game"))
        }
        let session = try AnalysisSession(AnalysisBoard())
        session.paused = true
        try mounted(AnalysisBoardView(session: session, library: nil)) { window, update in
            #expect(labels(window).contains("From board…"))
            update(false, false)
            #expect(!labels(window).contains("From board…"))
            #expect(labels(window).contains("Set position…"))
        }
    }

    @Test func timedSparringReleasesOnlyThePhysicalHold() throws {
        let control = try #require(SparringTimeControl(base: 600, increment: 0))
        let opponent = SparringOpponent.maia(elo: 1500)
        var game = try LocalGame(line: LabLine(start: Position()), side: .white, opponent: opponent,
                                 control: control, instant: true, chessnut: true)
        game.setBoard(.linked)
        game.startGame()
        game.setBoard(.disconnected)
        game.setSleeping(true)
        let revision = game.revision
        let remaining = game.clock?.remaining(.white, at: SparringClock.now)
        let panel = SparringPanel(game: Binding(get: { game }, set: { game = $0 }), opponent: opponent, close: {}, failure: .constant(nil))
        try mounted(panel) { _, update in
            update(true, true)
            update(false, true)
            #expect(game.boardLink == .screen)
            #expect(game.clock?.paused == true && game.revision == revision)
            #expect(game.clock?.remaining(.white, at: SparringClock.now) == remaining)
            update(true, false)
            game.setSleeping(false)
            #expect(game.myTurn && game.boardLink == .screen && game.tree.ply == 0)
        }
    }

    @Test func captureReturnsToTheSameManualDraft() throws {
        let initial = try Position(fen: "4k2r/8/8/8/8/8/8/R3K3 w Qk - 17 31")
        var submitted: Position?
        let editor = PositionEditor(initial: initial, source: .chessnut) { position, _ in submitted = position }
        try mounted(editor) { window, update in
            let enter = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
            #expect(!window.performKeyEquivalent(with: enter))
            update(false, true)
            update(false, false)
            #expect(window.performKeyEquivalent(with: enter))
            #expect(submitted == initial)
            update(true, false)
            #expect(window.performKeyEquivalent(with: enter))
        }
    }
}
