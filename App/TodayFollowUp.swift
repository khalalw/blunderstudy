import SwiftUI
import TrainerCore

extension EnvironmentValues {
    @Entry var openTodayMix: @MainActor ([Exercise]) -> Void = { _ in }
}

extension Library {
    /// A due shortcut must never fall through to a new exercise or a scan.
    func startReviewedEnding(suggestion: LabSuggestion? = nil, after session: PracticeSet? = nil,
                             settings: LabSettings, engineAvailable: () -> Bool) async throws {
        let candidates = suggestion.map { [$0.exercise] } ?? practice.todayEndings(in: gamesByID)
        for seed in candidates {
            try Task.checkCancellation()
            guard validForLab(seed), seed.line.board.smallEnding || engineAvailable(),
                  canPreviewLab(seed.line.board), (try? checkLabSource(seed)) != nil else { continue }
            do { try await seed.checkTables() }
            catch {
                if suggestion != nil { throw error }
                continue
            }
            try Task.checkCancellation()
            guard pending == nil, session != nil || practice.active == nil,
                  canPreviewLab(seed.line.board), seed.line.board.smallEnding || engineAvailable(),
                  (try? checkLabSource(seed)) != nil,
                  startLab(seed, selection: suggestion?.selection ?? .due, settings: settings, after: session)
            else { throw LabError.changed }
            return
        }
        throw LabError.changed
    }
}

struct TodayLabReview: View {
    let library: Library
    let session: PracticeSet
    let suggestion: LabSuggestion
    var options = LabOptions()
    @Environment(\.openLab) private var open
    @Environment(LocalEngine.self) private var engine
    @State private var notice: String?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading) {
            let title = suggestion.selection == .chosen ? "Practice saved ending" : "Review due ending"
            Button(checking ? "Cancel check" : title) { checking.toggle() }
                .buttonStyle(DeskButton())
                .task(id: checking) {
                    guard checking else { return }
                    defer { if !Task.isCancelled { checking = false } }
                    notice = nil
                    do {
                        try await library.startReviewedEnding(suggestion: suggestion, after: session,
                                                               settings: options.settings) { engine.url != nil }
                        open()
                    } catch {
                        if !Task.isCancelled { notice = error.localizedDescription }
                    }
                }
            if let notice { Text(notice).font(.callout).foregroundStyle(Desk.muted) }
        }
    }
}

struct TodayFollowUp: View {
    let library: Library
    let session: PracticeSet
    @Binding var matching: Bool
    let hasReferences: Bool
    @AppStorage("examples.lower") private var low = 1000
    @AppStorage("examples.upper") private var high = 1600
    @AppStorage(TodayOptions.includeEndgamesKey) private var includeEndgames = false
    @Environment(\.openTodayMix) private var openMix
    @Environment(\.openLab) private var openLab
    @Environment(LocalEngine.self) private var engine
    @State private var suggestion: TodayContinuation?

    var body: some View {
        HStack(spacing: 0) {
            if library.lab.current != nil {
                Button("Resume endgame") {
                    if library.finishToday(session) { openLab() }
                }.buttonStyle(DeskButton())
            } else if let suggestion {
                switch suggestion {
                case .ending(let study):
                    TodayLabReview(library: library, session: session, suggestion: study)
                case .mix:
                    Button("Try a blind mix") {
                        if library.finishToday(session) { openMix(session.items) }
                    }.buttonStyle(DeskButton())
                case .similar:
                    if hasReferences {
                        Button("Practice similar positions") { matching = true }.buttonStyle(DeskButton())
                    }
                }
            }
        }
        .task(id: includeEndgames) {
            suggestion = nil
            guard library.lab.current == nil else { return }
            let shelf = ReferenceShelf()
            shelf.load()
            let linked = Set(shelf.sources.filter { (try? $0.checkFile()) != nil }.map(\.id))
            let next = await library.continuation(after: session, linked: linked, engineAvailable: engine.url != nil,
                                                  range: min(low, high)...max(low, high), includeEndgames: includeEndgames)
            if !Task.isCancelled { suggestion = next }
        }
    }
}
