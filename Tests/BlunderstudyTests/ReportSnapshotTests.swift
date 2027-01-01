import AppKit
import SwiftUI
import Testing
import Synchronization
import TrainerCore
@testable import Blunderstudy

struct ReportSnapshotTests {
    @MainActor @Test func eightRecentInsightsAreIsolatedByLibraryAndReportType() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let cache = library.insightReports
        // Conversion and Tactics use the same filter but return different types.
        cache.insert("opening", for: 0)
        for i in 0..<7 { cache.insert(i, for: i) }
        #expect(cache.value(for: 0, as: String.self) == "opening")
        cache.insert(7, for: 7)
        #expect(cache.value(for: 0, as: Int.self) == nil)
        #expect(cache.value(for: 0, as: String.self) == "opening")
        for i in 1...7 { #expect(cache.value(for: i, as: Int.self) == i) }
        #expect(Library().insightReports.value(for: 7, as: Int.self) == nil)
        try #require(library.edit { $0.finish() })
        #expect(cache.value(for: 7, as: Int.self) == nil)
    }

    @MainActor @Test func insightsReuseCompletedReportsAcrossTabsUntilInputsChange() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let starts = Mutex<[String]>([])
        var displayed = ""
        func report(_ filter: String) -> some View {
            ReportSnapshot(revision: library.changeNumber, filter: filter, insights: library) {
                starts.withLock { calls in
                    calls.append(filter)
                    return "\(filter) \(calls.count)"
                }
            } content: { value in
                Text(value).onChange(of: value, initial: true) { displayed = value }
            }
            .id(filter) // Switching tabs removes the old snapshot and its local state.
            .insightReportLifetime(library)
        }
        let host = NSHostingView(rootView: report("A"))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 140),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func wait(_ value: String, calls: Int) async throws {
            try await host.waitForUI { displayed == value && starts.withLock { $0.count == calls } }
        }

        try await wait("A 1", calls: 1)
        host.rootView = report("B")
        try await wait("B 2", calls: 2)
        host.rootView = report("A")
        try await wait("A 1", calls: 2)

        // A table change invalidates both the mounted result and the off-screen tab.
        library.insightReports.invalidate()
        try await wait("A 3", calls: 3)
        host.rootView = report("B")
        try await wait("B 4", calls: 4)
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        try await wait("B 5", calls: 5)
        host.rootView = report("A")
        try await wait("A 6", calls: 6)
        try #require(library.edit { $0.finish() })
        host.rootView = report("A")
        try await wait("A 7", calls: 7)
        #expect(starts.withLock { $0 } == ["A", "B", "A", "B", "B", "A", "A"])
    }

    @MainActor @Test func backgroundDayChangeRebuildsOpenInsightOnce() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let builds = Mutex(0)
        var displayed = [Int]()
        let report = ReportSnapshot(revision: library.changeNumber, filter: "rapid", insights: library) {
            builds.withLock { $0 += 1; return $0 }
        } content: { value in
            Text("Report \(value)").onChange(of: value, initial: true) { displayed.append(value) }
        }
        let host = NSHostingView(rootView: report.insightReportLifetime(library))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 140),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }

        try await host.waitForUI { displayed == [1] }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                #expect(!Thread.isMainThread)
                NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
                continuation.resume()
            }
        }
        try await host.waitForUI { displayed.count >= 2 }
        #expect(displayed == [1, 2])
        #expect(builds.withLock { $0 } == 2)
    }

    @MainActor @Test func cancelledInsightCannotSupplyItsPartialResultOnReturn() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let attempts = Mutex(0)
        let cancelled = Mutex(false)
        var displayed = [String]()
        func report(_ filter: String) -> some View {
            ReportSnapshot(revision: library.changeNumber, filter: filter, insights: library) {
                guard filter == "A" else { return "B" }
                let attempt = attempts.withLock { $0 += 1; return $0 }
                guard attempt == 1 else { return "complete" }
                try? await Task.sleep(for: .seconds(5))
                cancelled.withLock { $0 = Task.isCancelled }
                return "partial"
            } content: { value in
                Text(value).onChange(of: value, initial: true) { displayed.append(value) }
            }
        }
        let host = NSHostingView(rootView: report("A"))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 140),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }

        try await host.waitForUI { attempts.withLock { $0 == 1 } }
        host.rootView = report("B")
        try await host.waitForUI { displayed.last == "B" && cancelled.withLock { $0 } }
        host.rootView = report("A")
        try await host.waitForUI { displayed.last == "complete" && attempts.withLock { $0 == 2 } }
        #expect(!displayed.contains("partial"))
    }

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

    @MainActor @Test(arguments: [false, true])
    func savesCoalesceUntilCompletionButFilterSwitchCancels(insights: Bool) async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let starts = Mutex<[Int]>([])
        let release = Mutex(false)
        let cancelled = Mutex<[Int]>([])
        var displayed = [Int]()
        func report(_ revision: Int, filter: String = "rapid") -> some View {
            ReportSnapshot(revision: revision, filter: filter, insights: insights ? library : nil) {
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
