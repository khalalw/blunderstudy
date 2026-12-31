import SwiftUI
import TrainerCore

/// Give short reports the full viewport while keeping long results scrollable.
struct ReportScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                content()
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Recompute only when the library or the report's filters change. Keep the
/// current navigation state while a newer revision of the same scope loads.
struct ReportSnapshot<Filter: Equatable, Output: Sendable, Content: View>: View {
    let revision: Int
    let filter: Filter
    var loading: LocalizedStringKey? = nil
    var keepPreviousWhileLoading = false
    let compute: @Sendable () async -> Output
    @ViewBuilder let content: (Output) -> Content

    private struct Request: Equatable {
        let revision: Int
        let filter: Filter
    }

    @State private var running: Request?
    @State private var cached: (Request, Output)?

    var body: some View {
        let request = Request(revision: revision, filter: filter)
        // Pin the task ID during a same-filter refresh. When it finishes,
        // SwiftUI starts just the latest revision if more saves arrived.
        let active = running.flatMap { $0.filter == filter ? $0 : nil } ?? request
        Group {
            if let cached, cached.0.filter == filter || keepPreviousWhileLoading {
                // Screening saves each move separately. Keep the current report interactive
                // until its replacement is ready so every save doesn't dim the whole page.
                content(cached.1)
                    .environment(\.reportRevision, cached.0.revision)
                    .disabled(cached.0.filter != filter)
            } else {
                ProgressView { if let loading { Text(loading) } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: active) {
            guard !Task.isCancelled, cached?.0 != request else { return }
            running = request
            defer { if running == request { running = nil } }
            let task = Task.detached(priority: .userInitiated, operation: compute)
            let value = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            cached = (request, value)
        }
    }
}
