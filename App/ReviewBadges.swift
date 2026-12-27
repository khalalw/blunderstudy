import AppKit
import Combine
import SwiftUI
import TrainerCore

struct ReviewBadge: Equatable {
    var decisions = 0
    var endings = 0
    var puzzles = 0
    var studies = 0
    // The first measurement describes the snapshot already being planned.
    // Later count changes can mean new work became due between minute ticks.
    private(set) var previewRevision = 0

    func replacing(_ previous: Self?) -> Self {
        guard let previous else { return self }
        var next = self
        next.previewRevision = previous.previewRevision + (previous.count == count ? 0 : 1)
        return next
    }

    var count: Int { decisions + endings + puzzles + studies }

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
    @Environment(LocalEngine.self) private var engine
    @AppStorage(TodayOptions.includeStudiesKey) private var includeStudies = true
    @AppStorage(TodayOptions.includeEndgamesKey) private var includeEndgames = false
    @State private var badge: ReviewBadge?
    @State private var refresh = Date.now

    private struct Request: Equatable {
        let ready: Bool
        let revision: Int
        let engineAvailable: Bool
        let includeEndgames: Bool
        let includeStudies: Bool
        let refresh: Date
    }

    func body(content: Content) -> some View {
        let request = Request(ready: library.ready, revision: library.practiceChangeNumber,
                              engineAvailable: engine.url != nil, includeEndgames: includeEndgames, includeStudies: includeStudies, refresh: refresh)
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
                    engineAvailable: request.engineAvailable, includeEndgames: request.includeEndgames, includeStudies: request.includeStudies)
                guard !Task.isCancelled else { return }
                badge = ReviewBadge(decisions: due.decisions.count, endings: due.endings.count,
                                    puzzles: due.puzzles.count, studies: due.studies.count).replacing(badge)
            }
    }
}
