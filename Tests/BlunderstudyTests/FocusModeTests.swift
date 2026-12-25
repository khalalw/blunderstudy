import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor @Suite(.serialized)
struct FocusModeTests {
    @Test(arguments: [false, true])
    func visibleClocksAndExitPreserveTheOriginalEscapeHandler(locked: Bool) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(locked, forKey: "play.browserHandoff")
        let control = try #require(SparringTimeControl(base: 600, increment: 0))
        let clock = SparringClock(control: control, turn: .white, now: .zero)
        let clocks = SparringClockView(clock: clock, player: .black, opponent: "Guest", finished: true, horizontal: true)
        var backs = 0
        let view = FocusBoard(available: true, clock: AnyView(clocks), content: { focused in
            HStack {
                Button("Board") {}
                WorkspaceBackButton { backs += 1 }.collapseInspector(focused)
            }
        }, requested: true)
        let window = NSWindow(contentRect: CGRect(x: -3400, y: -3600, width: 940, height: 620),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: view.defaultAppStorage(defaults)
            .environment(OnlinePlay(defaults: defaults)).environment(\.accessibilityEnabled, true))
        window.contentView = host
        defer { window.contentView = nil }
        @MainActor func find(_ label: String) -> AnyObject? {
            host.layoutSubtreeIfNeeded()
            return (host.accessibilityChildren() ?? []).first {
                ($0 as AnyObject).accessibilityLabel?() == label
            } as AnyObject?
        }
        #expect(find("Board") != nil)
        #expect((find("Exit Focus") != nil) == !locked)
        #expect((find("Guest · White") != nil) == !locked)
        #expect((find("You · Black") != nil) == !locked)
        #expect((find("Back") != nil) == locked)
        guard !locked else { return }
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(window.performKeyEquivalent(with: escape))
        #expect(backs == 1)
        try #require(find("Exit Focus")?.accessibilityPerformPress?() == true)
        await Task.yield()
        #expect(find("Back") != nil && find("Exit Focus") == nil)
    }
}
