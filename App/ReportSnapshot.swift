import SwiftUI
import TrainerCore

extension View {
    /// Attach to the library window so changing tabs keeps the reports.
    func insightReportLifetime(_ library: Library) -> some View {
        onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in
            library.insightReports.invalidate()
        }
        .onDisappear { library.insightReports.invalidate() }
    }
}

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
    var insights: Library? = nil
    let compute: @Sendable () async -> Output
    @ViewBuilder let content: (Output) -> Content

    private struct Request: Equatable {
        let revision: Int
        let filter: Filter
        let context: InsightReportCache.Context?

        func sameScope(as other: Self) -> Bool {
            filter == other.filter && context == other.context
        }
    }

    private struct CacheKey: Equatable {
        let request: Request
        let files: EndgameTables.InsightState
    }

    @State private var running: Request?
    @State private var cached: (Request, Output)?

    var body: some View {
        let cache = insights?.insightReports
        let request = Request(revision: revision, filter: filter, context: cache?.context)
        // Pin the task ID during a same-filter refresh. When it finishes,
        // SwiftUI starts just the latest revision if more saves arrived.
        let active = running.flatMap { $0.sameScope(as: request) ? $0 : nil } ?? request
        Group {
            if let cached, cached.0.sameScope(as: request) || keepPreviousWhileLoading {
                // Screening saves each move separately. Keep the current report interactive
                // until its replacement is ready so every save doesn't dim the whole page.
                content(cached.1)
                    .environment(\.reportRevision, cached.0.revision)
                    .disabled(!cached.0.sameScope(as: request))
            } else {
                ProgressView { if let loading { Text(loading) } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: active) {
            guard !Task.isCancelled, cached?.0 != request else { return }
            running = request
            defer { if running == request { running = nil } }
            var key: CacheKey?
            if let cache {
                let lookup = CacheKey(request: request, files: await EndgameTables.shared.insightState())
                guard !Task.isCancelled else { return }
                if let hit = cache.value(for: lookup, as: Output.self) {
                    cached = (request, hit)
                    return
                }
                key = lookup
            }
            let task = Task.detached(priority: .userInitiated, operation: compute)
            let value = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled, !task.isCancelled else { return }
            if let cache, let key, insights?.changeNumber == revision {
                let files = await EndgameTables.shared.insightState()
                guard !Task.isCancelled, insights?.ready == true, cache.context == request.context else { return }
                // A replacement during calculation invalidates the visible result too.
                guard key.files == files else {
                    cache.invalidate()
                    return
                }
                if insights?.changeNumber == revision { cache.insert(value, for: key) }
            }
            guard !Task.isCancelled else { return }
            cached = (request, value)
        }
    }
}
