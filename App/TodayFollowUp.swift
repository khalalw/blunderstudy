import SwiftUI
import TrainerCore

extension EnvironmentValues {
    @Entry var openTodayMix: @MainActor ([Exercise]) -> Void = { _ in }
}

struct TodayFollowUp: View {
    let library: Library
    let session: PracticeSet
    @Binding var matching: Bool
    let hasReferences: Bool
    @AppStorage("examples.lower") private var low = 1000
    @AppStorage("examples.upper") private var high = 1600
    @Environment(\.openTodayMix) private var openMix
    @State private var suggestion: TodayContinuation?

    var body: some View {
        HStack(spacing: 0) {
            switch suggestion {
            case .mix:
                Button("Try a blind mix") {
                    if library.finishToday(session) { openMix(session.items) }
                }.buttonStyle(DeskButton())
            case .similar:
                if hasReferences {
                    Button("Practice similar positions") { matching = true }.buttonStyle(DeskButton())
                }
            case nil: EmptyView()
            }
        }
        .task {
            let next = await library.continuation(after: session, range: min(low, high)...max(low, high))
            if !Task.isCancelled { suggestion = next }
        }
    }
}
