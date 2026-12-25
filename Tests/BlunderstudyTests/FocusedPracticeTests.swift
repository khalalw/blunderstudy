import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor @Suite(.serialized)
struct FocusedPracticeTests {
    private func mount(_ view: some View, run: @MainActor (NSWindow, UserDefaults) async throws -> Void) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 780, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view.defaultAppStorage(defaults)
            .environment(LocalEngine(preferences: defaults)).environment(\.accessibilityEnabled, true))
        defer { window.contentView = nil }
        window.contentView?.layoutSubtreeIfNeeded()
        try await run(window, defaults)
    }

    private func control(_ window: NSWindow, _ label: String) -> AnyObject? {
        (window.contentView?.accessibilityChildren() ?? []).first { child in
            guard let title = (child as AnyObject).accessibilityLabel?() else { return false }
            return title.hasPrefix(label)
        } as AnyObject?
    }

    private func select(_ label: String, in window: NSWindow) async throws {
        func find(_ view: NSView) -> NSSegmentedControl? {
            if let picker = view as? NSSegmentedControl,
               (0..<picker.segmentCount).contains(where: { picker.label(forSegment: $0) == label }) {
                return picker
            }
            for child in view.subviews {
                if let found = find(child) { return found }
            }
            return nil
        }
        let host = try #require(window.contentView)
        let picker = try #require(find(host), "Missing \(label)")
        picker.selectedSegment = try #require((0..<picker.segmentCount).first { picker.label(forSegment: $0) == label })
        try #require(picker.sendAction(picker.action, to: picker.target))
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        host.layoutSubtreeIfNeeded()
    }

    @Test func beyondPreparationIsUnavailableDuringPlayAndUnfinishedPractice() async throws {
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(true, forKey: "play.browserHandoff")
        let play = OnlinePlay(defaults: preferences)
        let library = Library()
        library.useTemporaryLibrary()
        let link = PreparationLink(library: library, target: .chapter(UUID()), side: .white, pool: nil)
        try await mount(link.workspaceHost(WorkspaceNavigation()).environment(play)) { window, _ in
            @MainActor func visible() async -> Bool {
                await Task.yield()
                window.contentView?.layoutSubtreeIfNeeded()
                return control(window, "Beyond preparation") != nil
            }
            #expect(play.locked)
            #expect(await !visible())
            play.confirmPreviousGameEnded()
            #expect(await visible())
            try #require(library.edit { $0.start(items: [.sample(Sample.all[0].id)], minutes: 0) })
            #expect(await !visible())
        }
    }

    @Test func todayLinksToPracticeAndPracticeLinksToPuzzles() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        var page: Page? = .today
        let home = StartView(library: library, sync: .constant(SyncRequests()), manual: false, training: .constant(false),
                             page: Binding(get: { page }, set: { page = $0 }), focus: .constant(.games), startCoordinates: { _ in })
        try await mount(VStack { home.practiceLink; home.puzzleLink }) { window, _ in
            for (label, target) in [("Practice something else", Page.train), ("Puzzles", Page.puzzles)] {
                let link = try #require(control(window, label))
                try #require(link.accessibilityPerformPress?() == true)
                #expect(page == target)
            }
        }
    }

    @Test func focusDoesNotRedirectReturnOrReplacePausedPractice() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        var mixes = 0
        let setup = PuzzleSetup(library: library, busy: false, startMix: { mixes += 1 },
                                startPersonal: { Issue.record("Unexpected set") },
                                startSet: { _, _ in Issue.record("Unexpected set") }) {
            Button("Start puzzles") { Issue.record("Unexpected skill practice") }
        }
        try await mount(setup) { window, defaults in
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
            #expect(control(window, "Start puzzles") != nil)
            #expect(window.performKeyEquivalent(with: event))
            try await select("Mixed decisions", in: window)
            try await select("Precision", in: window)
            #expect(defaults.string(forKey: "mixed.mode") == "Precision")
            try await select("Practical", in: window)
            #expect(defaults.string(forKey: "mixed.mode") == "Practical")
            #expect(window.performKeyEquivalent(with: event))
            try await select("Personal puzzles", in: window)
            let multi = try #require(control(window, "Multi-move puzzles only"))
            try #require(multi.accessibilityPerformPress?() == true)
            await Task.yield()
            #expect(defaults.bool(forKey: "combinationsOnly"))
            #expect(window.performKeyEquivalent(with: event))
            #expect(mixes == 3)
            try #require(library.edit { $0.start(items: [.sample("sample-01")], minutes: 5) })
            window.contentView?.layoutSubtreeIfNeeded()
            await Task.yield()
            window.contentView?.layoutSubtreeIfNeeded()
            _ = window.performKeyEquivalent(with: event)
            #expect(mixes == 3)
            #expect(library.practice.active?.current == .sample("sample-01"))
        }
    }
}
