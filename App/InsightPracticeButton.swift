import SwiftUI
import TrainerCore

extension EnvironmentValues {
    @Entry var reportRevision: Int? = nil
}

/// The displayed report can remain interactive while a new revision loads.
/// Only offer practice for the exact sample and revision that supplied its moves.
struct InsightPracticeButton: View {
    let library: Library
    let moments: [GameMoment]
    @Environment(\.openPractice) private var openPractice
    @Environment(\.reportRevision) private var revision
    @State private var prepared: (Request, [Exercise])?

    private struct Request: Equatable {
        let revision: Int
        let positions: [Exercise]
    }

    var body: some View {
        if let revision, revision == library.changeNumber, !moments.isEmpty,
           !library.practice.hasSavedSession, !library.labBlocksOtherPractice {
            let request = Request(revision: revision, positions: moments.map(\.id))
            let items = prepared?.0 == request ? prepared?.1 : nil
            HStack(spacing: 0) {
                if let items, !items.isEmpty {
                    Button("Practice \(items.count)", systemImage: "play.fill") {
                        library.finishPendingWrite()
                        guard revision == library.changeNumber, !library.labBlocksOtherPractice,
                              !library.practice.hasSavedSession,
                              library.beginDecisions(items.shuffled(), minutes: 0, fromInsights: true) else { return }
                        openPractice()
                    }
                    .buttonStyle(DeskButton(primary: true))
                    .accessibilityLabel("Practice \(Desk.count(items.count, "position"))")
                    .help("Start a shuffled set of up to five eligible decisions from this selection.")
                } else if items != nil {
                    Text("No positions ready").font(.callout).foregroundStyle(Desk.muted)
                        .help("Practice needs verified answers. Disputes, reserved positions and reviews due later are skipped.")
                }
            }.frame(minHeight: 32)
            .task(id: request) {
                let practice = library.practice, games = library.games, analyses = library.analyses
                while !Task.isCancelled {
                    let task = Task.detached(priority: .userInitiated) { [moments] in
                        let now = Date.now
                        let items = practice.insightItems(moments, games: games, analyses: analyses, now: now)
                        return (items, practice.nextReviewChange(after: now))
                    }
                    let (queue, next) = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                    guard !Task.isCancelled else { return }
                    prepared = (request, queue)
                    // A hold can expire without a library write.
                    guard next < .distantFuture else { return }
                    do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) }
                    catch { return }
                }
            }
        }
    }
}
