import SwiftUI
import TrainerCore

/// Include the entire path. Identical boards can have different repetition histories.
struct AnalysisSearch: Hashable {
    let root: UUID
    let connection: UUID
    let profile: AnalysisProfile
    let moves: [Move]

    @MainActor init?(_ tree: AnalysisBoard, engine: LocalEngine) {
        guard let connection = engine.interactiveSession else { return nil }
        self.connection = connection
        root = tree.id
        profile = engine.interactive
        moves = tree.history.moves
    }
}

struct AnalysisReading: Equatable {
    let search: AnalysisSearch
    let score: WhiteEvaluation

    struct Key: PreferenceKey {
        static let defaultValue: AnalysisReading? = nil
        static func reduce(value: inout AnalysisReading?, nextValue: () -> AnalysisReading?) { value = nextValue() ?? value }
    }
}

/// Review keeps the switch mounted even when the search is off. Standalone
/// analysis has a pause button instead. Both use the same cancellable search.
struct LiveAnalysis: View {
    let tree: AnalysisBoard?
    @Binding var showSettings: Bool
    @Binding var linesHidden: Bool
    var toggle: Binding<Bool>?
    var pause: (() -> Void)?
    let select: ([String]) -> Void
    @Environment(LocalEngine.self) private var engine
    @Environment(\.isEnabled) private var enabled
    @AppStorage("evaluationBar") private var evaluationBar = false
    @State private var result: Result?
    @State private var attempt = 0

    private struct Result {
        let search: AnalysisSearch
        var lines = [CandidateLine]()
        var complete = false
        var error: String?
    }

    var body: some View {
        @Bindable var settings = engine
        let active = enabled && (toggle?.wrappedValue ?? true)
        let search = active && tree?.canPlay == true ? tree.flatMap { AnalysisSearch($0, engine: engine) } : nil
        let current = result?.search == search ? result : nil
        let first = current?.lines.first
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if let toggle {
                    Toggle("Engine", isOn: toggle).toggleStyle(.switch).controlSize(.small)
                        .font(.headline).fixedSize()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Engine")
                        .accessibilityValue(toggle.wrappedValue ? "On" : "Off")
                        .accessibilityAddTraits(.isToggle)
                        .accessibilityAction { toggle.wrappedValue.toggle() }
                        .help("Run the engine on the current position as you step through the game")
                    Spacer(minLength: 0)
                }
                let title = Text("Stockfish").font(toggle == nil ? .headline : .callout)
                    .foregroundStyle(toggle == nil ? Color.primary : Desk.muted)
                if search != nil && current?.error == nil {
                    let action = linesHidden ? "Show engine lines" : "Hide engine lines"
                    Button { linesHidden.toggle() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: linesHidden ? "chevron.right" : "chevron.down")
                                .font(.caption.weight(.semibold)).foregroundStyle(Desk.muted)
                                .frame(width: 10)
                            title
                        }
                        .frame(minHeight: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(action).help(action)
                } else {
                    title
                }
                if let first {
                    Text("Depth \(first.depth)").monospacedDigit().foregroundStyle(Desk.muted)
                        .help("Positive scores favor White. Negative scores favor Black.")
                } else if search != nil && current?.complete != true {
                    ProgressView().controlSize(.small).accessibilityLabel("Analyzing position")
                }
                if let pause {
                    Spacer()
                    Button("Pause", systemImage: "pause.fill", action: pause)
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                        .help("Pause the engine on this board")
                }
                Button("Engine settings", systemImage: "slider.horizontal.3") { showSettings = true }
                    .labelStyle(.iconOnly).buttonStyle(.plain).help("Engine settings")
                    .popover(isPresented: $showSettings) {
                        ProfileEditor(title: "Stockfish", profile: $settings.interactive, interactive: true)
                            .frame(width: 280).padding().onExitCommand { showSettings = false }
                    }
            }.font(.callout).frame(minHeight: 20)
            if active {
                if let error = current?.error {
                    HStack {
                        Text(error).foregroundStyle(Desk.accent).lineLimit(3).help(error)
                        Button("Retry") { attempt += 1 }
                    }
                } else if let search, !linesHidden {
                    Text("White’s score · Stockfish variations").font(Desk.caption).foregroundStyle(Desk.muted)
                    CandidateRows(candidates: current?.lines ?? [], select: select)
                        .frame(minHeight: CGFloat(search.profile.lines) * CandidateRows.rowHeight, alignment: .topLeading)
                        .overlay(alignment: .leading) {
                            if current?.complete == true && first == nil {
                                Text("No lines available.").foregroundStyle(Desk.muted)
                            }
                        }
                } else if tree?.canPlay == false {
                    Text("End of line").foregroundStyle(Desk.muted)
                } else if engine.interactiveSession == nil {
                    AnalysisSettingsLink { Text("Connect Stockfish in Settings") }.buttonStyle(DeskButton())
                }
            }
        }
        .preference(key: AnalysisReading.Key.self, value: evaluationBar ? current.flatMap { result in
            first.map { AnalysisReading(search: result.search, score: $0.evaluation) }
        } : nil)
        .task(id: Request(search: search, attempt: attempt)) {
            guard let search, let tree else { result = nil; return }
            result = Result(search: search)
            do {
                try await Task.sleep(for: .milliseconds(150))
                let lines = try await engine.explore(line: tree.history) { update in
                    if !Task.isCancelled && result?.search == search { result?.lines = update }
                }
                try Task.checkCancellation()
                result = Result(search: search, lines: lines, complete: true)
            } catch {
                guard !Task.isCancelled else { return }
                result = Result(search: search, complete: true, error: error.localizedDescription)
            }
        }
    }

    private struct Request: Equatable {
        let search: AnalysisSearch?
        let attempt: Int
    }
}

private struct CandidateRows: View {
    static let rowHeight: CGFloat = 24
    let candidates: [CandidateLine]
    let select: ([String]) -> Void
    @State private var hovered: String?

    var body: some View {
        VStack(spacing: 0) {
            // Keep each button attached to its root move as deeper replies arrive.
            ForEach(candidates, id: \.moves.first) { candidate in
                let root = candidate.moves.first
                let hoverFill = hovered == root ? Desk.accent.opacity(0.09) : .clear
                let line = candidate.san.joined(separator: " ")
                Button { select(candidate.moves) } label: {
                    HStack(spacing: 8) {
                        Text(candidate.score).font(.callout.monospaced().weight(.semibold))
                            .foregroundStyle(Desk.accent).minimumScaleFactor(0.8)
                            .frame(width: 50, alignment: .trailing)
                        Text(candidate.san.first ?? "").fontWeight(.semibold).fixedSize()
                        Text(candidate.san.dropFirst().joined(separator: "  ")).foregroundStyle(Desk.muted)
                    }
                    .lineLimit(1)
                    .padding(.trailing, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: Self.rowHeight)
                    .background(hoverFill, in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = root }
                    else if hovered == root { hovered = nil }
                }
                .help("\(candidate.score)  \(line)")
                .accessibilityLabel("White evaluation \(candidate.score), \(line)")
            }
        }
    }
}
