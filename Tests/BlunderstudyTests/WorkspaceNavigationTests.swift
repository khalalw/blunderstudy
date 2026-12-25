import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy

@MainActor
struct WorkspaceNavigationTests {
    private final class Trace {
        var actions: [String] = []
        var staleBack: (@MainActor () -> Void)?
    }

    private struct Source: View {
        let trace: Trace
        @State private var opened = false

        var body: some View {
            VStack {
                Button("Compare") { opened = true }.keyboardShortcut(.defaultAction)
                Button("Pause") { trace.actions.append("pause") }.keyboardShortcut("p")
                Button("Finish") { trace.actions.append("finish") }.keyboardShortcut(.cancelAction)
            }.workspaceDestination(isPresented: $opened) { Comparison(trace: trace) }
        }
    }

    private struct Game: Identifiable {
        let id: Int
    }

    private struct Comparison: View {
        let trace: Trace
        @State private var visits = 0
        @State private var game: Game?
        @Environment(\.closeWorkspace) private var back

        var body: some View {
            VStack {
                Button("Game") {
                    visits += 1
                    game = Game(id: visits)
                    trace.staleBack = back
                }.keyboardShortcut(.defaultAction)
                WorkspaceBackButton("Practice") { trace.actions.append("practice"); back() }
            }.workspaceDestination(item: $game) { Review(trace: trace, game: $0) }
        }
    }

    private struct Review: View {
        let trace: Trace
        let game: Game
        @Environment(\.closeWorkspace) private var back

        var body: some View {
            VStack {
                WorkspaceBackButton("Comparison", wide: true) {
                    trace.actions.append("game \(game.id)")
                    back()
                }
                WorkspaceBackButton("All decisions", escape: false) { trace.actions.append("list") }
            }
        }
    }

    @Test func onlyTopBoardHandlesShortcutsAndBackRestoresTheSource() async throws {
        _ = NSApplication.shared
        let trace = Trace()
        let workspace = WorkspaceNavigation()
        let host = NSHostingView(rootView: Source(trace: trace).workspaceHost(workspace))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()

        func press(_ text: String, _ code: UInt16, modifiers: NSEvent.ModifierFlags = []) async throws -> Bool {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            let handled = window.performKeyEquivalent(with: event)
            // Flush both the binding change and the resulting workspace update.
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            return handled
        }

        #expect(try await press("\r", 36))
        #expect(!workspace.isEmpty)
        #expect(try await !press("p", 35, modifiers: .command))
        for visit in 1...2 {
            #expect(try await press("\r", 36))
            trace.staleBack?()
            #expect(window.attachedSheet == nil)
            #expect(try await press("\u{1b}", 53))
            #expect(trace.actions.last == "game \(visit)")
            #expect(!workspace.isEmpty)
        }
        #expect(try await press("\u{1b}", 53))
        #expect(workspace.isEmpty)
        #expect(try await press("p", 35, modifiers: .command))
        #expect(trace.actions == ["game 1", "game 2", "practice", "pause"])

        // Resume from a report can dismiss multiple nested destinations at once.
        #expect(try await press("\r", 36))
        #expect(try await press("\r", 36))
        workspace.returnToRoot()
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        #expect(workspace.isEmpty)
        #expect(try await press("p", 35, modifiers: .command))
        #expect(trace.actions.suffix(2) == ["pause", "pause"])
    }
}
