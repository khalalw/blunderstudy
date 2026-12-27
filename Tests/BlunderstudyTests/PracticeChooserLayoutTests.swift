import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor
struct PracticeChooserLayoutTests {
    private struct Chooser: View {
        let library: Library
        @State private var focus = StartView.Focus.saved

        var body: some View {
            StartView(library: library, sync: .constant(SyncRequests()), manual: true, training: .constant(false),
                      page: .constant(.train), focus: $focus, startCoordinates: { _ in })
        }
    }

    @Test(arguments: [CGSize(width: 1268, height: 792), CGSize(width: 780, height: 512)])
    func changingActivitiesKeepsTheChooserInPlace(size: CGSize) async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        try #require(library.edit { $0.scheduleReview(.sample(Sample.all[0].id), days: 1) })
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -3900, y: -3900), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = Chooser(library: library)
            .defaultAppStorage(defaults).environment(LocalEngine(preferences: defaults))
            .environment(library).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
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
            host.layoutSubtreeIfNeeded()
        }

        let header = try frame("Back to Today")
        let navigation = try frame("Saved reviews")
        let detail = try frame("Review saved decisions")
        for (activity, control) in [("Calculation", "Start thinking practice"),
                                    ("Punish my mistakes", "Pause mistake checks"),
                                    ("Saved reviews", "Review saved decisions")] {
            try await choose(activity)
            let action = try frame(control)
            #expect(try frame("Back to Today") == header)
            #expect(try frame("Saved reviews") == navigation)
            #expect(abs(action.maxX - detail.maxX) <= 3)
            if activity == "Calculation" { #expect(abs(action.minX - detail.minX) <= 1) }
        }
        try await choose("Coordinates")
        try host.pressSegment("Squares")
        try await host.waitForUI { defaults.string(forKey: "coordinateMode") == "Squares" }
        #expect(try frame("Back to Today") == header)
    }
}
