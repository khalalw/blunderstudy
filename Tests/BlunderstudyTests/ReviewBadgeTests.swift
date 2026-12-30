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
        #expect(ReviewBadge(decisions: 139, puzzles: 1, studies: 2).description == "142 reviews due")
        let mixed = ReviewBadge(decisions: 3, studies: 2, newStudies: 1000)
        #expect(mixed.label == "5" && mixed.description == "5 reviews due")
        let newOnly = ReviewBadge(newStudies: 1000)
        #expect(newOnly.hasChoices && newOnly.count == 0 && newOnly.label == nil)
        #expect(!ReviewBadge().hasChoices)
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
            let fresh = ReviewBadge(decisions: count, newStudies: 1).replacing(removed)
            #expect(fresh.previewRevision != removed.previewRevision)
            let reviewed = ReviewBadge(decisions: count, studies: 1).replacing(fresh)
            #expect(reviewed.previewRevision != fresh.previewRevision)
        }
    }

    private struct BadgeReader: View {
        @Environment(\.reviewBadge) private var badge
        let report: (ReviewBadge) -> Void
        var body: some View {
            Color.clear.onChange(of: badge, initial: true) { report(badge) }
        }
    }

    @Test func dockAndTodayFollowSavesAndClearWhenTheLastReviewMoves() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "todayIncludeEndgames") // Legacy preferences cannot opt back in.
        let dock = NSApplication.shared.dockTile
        let previous = dock.badgeLabel
        let library = Library()
        library.useTemporaryLibrary()
        var badge: ReviewBadge?
        let view = BadgeReader { badge = $0 }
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
        func waitForBadge(_ count: Int, _ label: String?, new: Int = 0) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while badge?.count != count || badge?.newStudies != new || dock.badgeLabel != label {
                if ContinuousClock.now >= deadline { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(badge?.count == count && badge?.newStudies == new)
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
        try #require(library.edit { $0.scheduleReview(.sample("sample-01"), days: nil) })
        try await waitForBadge(1, "1")
        let study = try Study.importing("1. e4 e5 *", metadata: .init(title: "Opening"))
        let drill = try StudyDrill(study: study, item: nil, side: .black, start: [], lines: [study.mainLine])
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill))
        try await waitForBadge(1, "1", new: 1)
        try #require(library.edit { $0.scheduleReview(.sample("sample-02"), days: 7) })
        try await waitForBadge(0, nil, new: 1)
        try #require(library.stopStudyReviews(study.id))
        try await waitForBadge(0, nil)
        #expect(library.lab.due().map(\.key) == [seed.key])
        #expect(library.practice.active == nil && library.practice.attempts.isEmpty)
    }
}
