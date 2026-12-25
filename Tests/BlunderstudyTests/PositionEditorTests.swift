import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor
struct PositionEditorTests {
    private func window(_ view: some View) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        return window
    }

    private func pressReturn(in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
        window.contentView?.layoutSubtreeIfNeeded()
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        return window.performKeyEquivalent(with: event)
    }

    @Test func resizedBoardUsesTheEditedPositionForAnalysisAndSave() throws {
        let initial = try Position(fen: "4k2r/8/8/8/8/8/8/R3K3 w Qk - 17 31")
        var analysis: LinkedAnalysis?
        let library = Library()
        library.useTemporaryLibrary()
        var submitted: Position?
        let editor = PositionEditor(initial: initial, flipped: true, studyCapture: .constant(false)) { position, _ in
            submitted = position
        }.environment(\.linkedAnalysis, Binding(get: { analysis }, set: { analysis = $0 }))
            .environment(library)
        let window = window(editor)
        defer { window.contentView = nil }
        let host = try #require(window.contentView)

        func board() throws -> NSView {
            host.layoutSubtreeIfNeeded()
            let point = NSPoint(x: host.bounds.width / 3, y: host.bounds.midY)
            let surface = try #require(host.hitTest(point))
            let frame = surface.convert(surface.bounds, to: host)
            try #require(frame.width == frame.height)
            #expect(host.bounds.contains(frame))
            return surface
        }

        let compact = try board().bounds.width
        window.setContentSize(NSSize(width: 1670, height: 1080))
        let expanded = try board()
        #expect(expanded.bounds.width > 1.5 * compact)

        // With Black at the bottom, h8 is the lower left square.
        let unit = expanded.bounds.width / 8
        let h8 = expanded.convert(NSPoint(x: 0.5 * unit, y: 7.5 * unit), to: nil)
        let erase = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: h8, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        expanded.rightMouseDown(with: erase)
        let edited = try Position(fen: "4k3/8/8/8/8/8/8/R3K3 w Q - 0 31")
        #expect(try pressReturn(in: window, modifiers: .command))
        #expect(analysis?.session.tree.position == edited)
        #expect(analysis?.side == .black)
        #expect(analysis?.library === library)
        #expect(submitted == nil)

        analysis = nil
        #expect(try pressReturn(in: window))
        #expect(submitted == edited)
    }

    @Test(arguments: [PositionEditor.Source.manual, .chessnut])
    func shortcutsIgnoreIncompleteDraftsAndUncopiedPreviews(_ source: PositionEditor.Source) throws {
        let initial = source == .manual ? nil : Position()
        var analysis: LinkedAnalysis?
        var submitted = false
        let editor = PositionEditor(initial: initial, source: source, studyCapture: .constant(false)) { _, _ in
            submitted = true
        }.environment(\.linkedAnalysis, Binding(get: { analysis }, set: { analysis = $0 }))
        let window = window(editor.environment(Library()).environment(\.chessnutEnabled, true))
        defer { window.contentView = nil }
        #expect(try !pressReturn(in: window, modifiers: .command))
        #expect(try !pressReturn(in: window))
        #expect(analysis == nil && !submitted)
    }
}
