import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct ReviewBadgeTests {
    @Test func compactCountsStillDescribeTheExactTotal() {
        #expect(ReviewBadge(decisions: 0).label == nil)
        #expect(ReviewBadge(decisions: 1).label == "1")
        #expect(ReviewBadge(decisions: 1).description == "1 review due")
        #expect(ReviewBadge(decisions: 99).label == "99")
        #expect(ReviewBadge(decisions: 142).label == "99+")
        #expect(ReviewBadge(decisions: 139, endings: 2, puzzles: 1).description == "142 reviews due")
    }

    @Test func onlyChangesAfterTheInitialCountRefreshThePreview() {
        for count in [0, 7] {
            let initial = ReviewBadge(decisions: count).replacing(nil)
            #expect(initial.previewRevision == ReviewBadge().previewRevision)
            let unchanged = ReviewBadge(decisions: count).replacing(initial)
            #expect(unchanged.previewRevision == initial.previewRevision)
            let added = ReviewBadge(decisions: count, studies: 1).replacing(unchanged)
            #expect(added.previewRevision != unchanged.previewRevision)
            let removed = ReviewBadge(decisions: count).replacing(added)
            #expect(removed.previewRevision != added.previewRevision)
        }
    }

    private struct BadgeReader: View {
        @Environment(\.reviewBadge) private var badge
        let report: (Int) -> Void
        var body: some View {
            Color.clear.onChange(of: badge.count, initial: true) { report(badge.count) }
        }
    }

    @Test func dockAndTodayFollowSavesAndClearWhenTheLastReviewMoves() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dock = NSApplication.shared.dockTile
        let previous = dock.badgeLabel
        let library = Library()
        library.useTemporaryLibrary()
        var total = -1
        let view = BadgeReader { total = $0 }
            .modifier(ReviewBadges(library: library))
            .environment(LocalEngine(preferences: defaults))
            .defaultAppStorage(defaults)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 80, height: 80),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        defer {
            window.contentView = nil
            dock.badgeLabel = previous
        }
        window.contentView?.layoutSubtreeIfNeeded()
        func waitForBadge(_ count: Int, _ label: String?) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while total != count || dock.badgeLabel != label {
                if ContinuousClock.now >= deadline { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(total == count)
            #expect(dock.badgeLabel == label)
        }
        let past = Date.now.addingTimeInterval(-172800)
        let position = try Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1")
        let seed = LabExercise(source: .study("Fixture"), line: try LabLine(start: position),
                               goal: .win, evidence: EndgameTables.catalog)
        try #require(library.edit {
            $0.scheduleReview(.sample("sample-01"), days: 1, now: past)
            $0.scheduleReview(.sample("sample-02"), days: 1, now: past)
            $0.editLab {
                $0.schedule(seed, success: false, at: past, in: LabRun(seed: seed, selection: .fresh, now: past))
            }
        })
        try await waitForBadge(2, "2")
        if ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1" {
            // Verify the fixture and load the table catalog outside the UI refresh deadline.
            try await seed.checkTables()
            defaults.set(true, forKey: TodayOptions.includeEndgamesKey)
            try await waitForBadge(3, "3")
            defaults.set(false, forKey: TodayOptions.includeEndgamesKey)
            try await waitForBadge(2, "2")
        }
        try #require(library.edit { $0.scheduleReview(.sample("sample-01"), days: nil) })
        try await waitForBadge(1, "1")
        try #require(library.edit { $0.scheduleReview(.sample("sample-02"), days: 7) })
        try await waitForBadge(0, nil)
        #expect(library.lab.due().map(\.key) == [seed.key])
        #expect(library.practice.active == nil && library.practice.attempts.isEmpty)
    }
}
