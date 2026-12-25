import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy

struct ReportSnapshotTests {
    @MainActor @Test func screeningRefreshKeepsReportControlsEnabled() async throws {
        _ = NSApplication.shared
        var selected: Int?
        // A detached calculation can finish even before the main actor awaits
        // its value. Hold each refresh until we've exercised the pending UI.
        let sameFilter = DispatchGroup()
        let newFilter = DispatchGroup()
        func report(_ revision: Int, filter: String = "rapid") -> some View {
            ReportSnapshot(revision: revision, filter: filter) {
                if revision > 1 {
                    let gate = filter == "rapid" ? sameFilter : newFilter
                    _ = gate.wait(timeout: .now() + 3)
                }
                return revision
            } content: { count in
                Button("Analyzed \(count)") { selected = count }
                    .buttonStyle(DeskButton())
                    .keyboardShortcut("k")
            }
        }

        let host = NSHostingView(rootView: report(1))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 140),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))

        func press() -> Int? {
            host.layoutSubtreeIfNeeded()
            selected = nil
            _ = window.performKeyEquivalent(with: key)
            return selected
        }
        func waitForReport(_ count: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while press() != count && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(selected == count)
        }

        try await waitForReport(1)
        sameFilter.enter()
        host.rootView = report(2)
        #expect(press() == 1)
        host.rootView = report(3)
        #expect(press() == 1)
        sameFilter.leave()
        try await waitForReport(3)
        newFilter.enter()
        host.rootView = report(4, filter: "blitz")
        #expect(press() == nil)
        newFilter.leave()
        try await waitForReport(4)
    }
}
