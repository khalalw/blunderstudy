import AppKit
import Combine
import SwiftUI
import TrainerCore

struct ReviewBadge: Equatable {
    var decisions = 0
    var puzzles = 0
    var studies = 0
    var newStudies = 0
    // The first measurement describes the snapshot already being planned.
    // Later count changes can mean new work became due between minute ticks.
    private(set) var previewRevision = 0

    func replacing(_ previous: Self?) -> Self {
        guard let previous else { return self }
        var next = self
        let changed = previous.count != count || previous.newStudies != newStudies
        next.previewRevision = previous.previewRevision + (changed ? 1 : 0)
        return next
    }

    var count: Int { decisions + puzzles + studies }
    var hasChoices: Bool { count > 0 || newStudies > 0 }

    var label: String? {
        guard count > 0 else { return nil }
        return count > 99 ? "99+" : String(count)
    }

    var description: String { "\(Desk.count(count, "review")) due" }
}

extension EnvironmentValues {
    @Entry var reviewBadge = ReviewBadge()
}

extension Notification.Name {
    // The reference database and collection list have their own save paths.
    static let referenceReviewsChanged = Notification.Name("Blunderstudy.referenceReviewsChanged")
}

/// One read-only snapshot for both surfaces, independent of the current page,
/// session duration and background analysis checkpoints.
struct ReviewBadges: ViewModifier {
    let library: Library
    @AppStorage(TodayOptions.includeStudiesKey) private var includeStudies = true
    @State private var badge: ReviewBadge?
    @State private var refresh = Date.now

    private struct Request: Equatable {
        let ready: Bool
        let revision: Int
        let includeStudies: Bool
        let refresh: Date
    }

    func body(content: Content) -> some View {
        let request = Request(ready: library.ready, revision: library.practiceChangeNumber,
                              includeStudies: includeStudies, refresh: refresh)
        content
            .environment(\.reviewBadge, badge ?? ReviewBadge())
            .onChange(of: badge?.label, initial: true) { NSApp.dockTile.badgeLabel = badge?.label }
            .onDisappear { NSApp.dockTile.badgeLabel = nil }
            .onReceive(NotificationCenter.default.publisher(for: .referenceReviewsChanged)) { _ in refresh = .now }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh = .now }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in refresh = .now }
            .task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    refresh = .now
                }
            }
            .task(id: request, priority: .utility) {
                guard request.ready else { return }
                // A submission can commit the move, grade and next turn in quick succession.
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                let linked: Set<String> = library.temporary ? [] : await ReferenceShelf.linkedCollections()
                let due = await library.practice.dueReviews(
                    games: library.games, analyses: library.analyses, linked: linked,
                    includeStudies: request.includeStudies)
                guard !Task.isCancelled else { return }
                badge = ReviewBadge(decisions: due.decisions.count, puzzles: due.puzzles.count,
                                    studies: due.studies.count, newStudies: due.newStudies.count).replacing(badge)
            }
    }
}
