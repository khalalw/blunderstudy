import AppKit
import SwiftUI
import Testing
import Synchronization
import TrainerCore
@testable import Blunderstudy

struct ReportSnapshotTests {
    @MainActor @Test func screeningRefreshKeepsReportControlsEnabled() async throws {
        _ = NSApplication.shared
        var selected: Int?
        // A detached calculation can finish even before the main actor awaits
        // its value. Hold each refresh until we've exercised the pending UI.
        let released = Mutex<Set<String>>([])
        func report(_ revision: Int, filter: String = "rapid") -> some View {
            ReportSnapshot(revision: revision, filter: filter) {
                if revision > 1 {
                    while !released.withLock({ $0.contains(filter) }) && !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(10))
                    }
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
        host.rootView = report(2)
        #expect(press() == 1)
        host.rootView = report(3)
        #expect(press() == 1)
        _ = released.withLock { $0.insert("rapid") }
        try await waitForReport(3)
        host.rootView = report(4, filter: "blitz")
        #expect(press() == nil)
        _ = released.withLock { $0.insert("blitz") }
        try await waitForReport(4)
    }

    @MainActor @Test func savesCoalesceUntilCompletionButFilterSwitchCancels() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let starts = Mutex<[Int]>([])
        let release = Mutex(false)
        let cancelled = Mutex<[Int]>([])
        var displayed = [Int]()
        func report(_ revision: Int, filter: String = "rapid") -> some View {
            ReportSnapshot(revision: revision, filter: filter) {
                starts.withLock { $0.append(revision) }
                if filter == "rapid" {
                    while !release.withLock({ $0 }) && !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                }
                if Task.isCancelled { cancelled.withLock { $0.append(revision) } }
                return revision
            } content: { value in
                Text("Analyzed \(value)").onChange(of: value, initial: true) { displayed.append(value) }
            }
        }

        let host = NSHostingView(rootView: report(library.changeNumber))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 140),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer {
            release.withLock { $0 = true }
            window.contentView = nil
        }
        func wait(until condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while !condition(), ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(condition())
        }

        try await wait { starts.withLock { $0 == [0] } }
        for _ in 1...3 {
            try await Task.sleep(for: .milliseconds(500))
            try #require(library.edit { $0.finish() })
            host.rootView = report(library.changeNumber)
            host.layoutSubtreeIfNeeded()
        }
        release.withLock { $0 = true }
        try await wait { displayed.last == 3 }
        #expect(displayed == [0, 3])
        #expect(starts.withLock { $0 } == [0, 3])

        release.withLock { $0 = false }
        host.rootView = report(4)
        try await wait { starts.withLock { $0.last == 4 } }
        host.rootView = report(5, filter: "blitz")
        try await wait { displayed.last == 5 && cancelled.withLock { $0 == [4] } }
        #expect(!displayed.contains(4))
    }
}
