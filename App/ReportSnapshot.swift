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
    let compute: @Sendable () -> Output
    @ViewBuilder let content: (Output) -> Content

    private struct Request: Equatable {
        let revision: Int
        let filter: Filter
    }

    @State private var cached: (Request, Output)?

    var body: some View {
        let request = Request(revision: revision, filter: filter)
        Group {
            if let cached, cached.0.filter == filter {
                // Screening saves each move separately. Keep the current report interactive
                // until its replacement is ready so every save doesn't dim the whole page.
                content(cached.1)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: request) {
            guard cached?.0 != request else { return }
            let task = Task.detached(priority: .userInitiated, operation: compute)
            let value = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            cached = (request, value)
        }
    }
}
