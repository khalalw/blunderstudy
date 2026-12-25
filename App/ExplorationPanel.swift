import SwiftUI
import TrainerCore

/// Game exploration never writes engine results into the report.
struct ExplorationPanel: View {
    let item: LibraryGame
    let library: Library
    let ply: Int
    @Binding var line: [String]?
    @Binding var step: Int
    private var game: Game { item.game }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                AnalysisLink(title: "Analyze from here", side: item.side, library: library, gameID: item.id) {
                    let replay = Replay(position: game.positions[ply], line: line ?? [], step: step)
                    return try AnalysisBoard(game: game, ply: ply, continuation: Array((line ?? []).prefix(replay.current)))
                }
                ThreatControls()
                Divider()
                ExplorationControls(board: game.positions[ply], selected: line, search: { engine in
                    try await engine.explore(game: game, ply: ply)
                }, select: { moves in
                    line = moves
                    step = 1
                })
                if line != nil { Button("Back to position") { line = nil } }
                Text("Exploring a line leaves your report and puzzle grades unchanged.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
        }
    }
}

/// A search belongs to one position. The host resets the view identity on navigation.
struct ExplorationControls: View {
    let board: Position
    var selected: [String]?
    let search: (LocalEngine) async throws -> [CandidateLine]
    let select: ([String]?) -> Void
    @Environment(LocalEngine.self) private var engine
    @State private var request: UUID?
    @State private var candidates = [CandidateLine]()
    @State private var error: String?

    var body: some View {
        @Bindable var settings = engine
        VStack(alignment: .leading, spacing: 14) {
            ProfileEditor(title: "Explore", profile: $settings.interactive, interactive: true)
            if engine.url == nil {
                AnalysisSettingsLink { Text("Connect Stockfish in Settings") }
            } else if board.legalMoves.isEmpty {
                Text("No legal moves here.").foregroundStyle(Desk.muted)
            } else if request != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Analyzing position…")
                    Spacer()
                    Button("Stop") { reset() }
                }
            } else {
                Button("Analyze position") { reset(); request = UUID() }
                    .buttonStyle(DeskButton(primary: true, wide: true))
            }
            if let error { Text(error).foregroundStyle(Desk.accent) }
            if let first = candidates.first {
                Divider()
                CandidateDepth(depth: first.depth)
                CandidateRows(candidates: candidates, selected: selected) { select($0) }
            }
        }
        .onChange(of: engine.interactive) { reset() }
        .onChange(of: engine.url) { reset() }
        .task(id: request) {
            guard let id = request else { return }
            defer { if request == id { request = nil } }
            do {
                let result = try await search(engine)
                guard request == id, !Task.isCancelled else { return }
                candidates = result
            } catch is CancellationError {
            } catch {
                if request == id, !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func reset() {
        request = nil
        candidates = []
        error = nil
        if selected != nil { select(nil) }
    }
}

struct CandidateDepth: View {
    let depth: Int

    var body: some View {
        Text("Depth \(depth) · Scores for White")
            .font(.callout.monospacedDigit()).foregroundStyle(Desk.muted)
            .help("Positive scores favor White. Negative scores favor Black.")
    }
}

struct CandidateRows: View {
    let candidates: [CandidateLine]
    var selected: [String]?
    let select: ([String]) -> Void

    var body: some View {
        // Keep each button attached to its root move as deeper replies arrive.
        ForEach(candidates, id: \.moves.first) { candidate in
            Button {
                select(candidate.moves)
            } label: {
                HStack(alignment: .top) {
                    Text(candidate.score).monospacedDigit().bold().foregroundStyle(Desk.accent)
                    Text(candidate.san.prefix(10).joined(separator: "  "))
                        .multilineTextAlignment(.leading)
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(selected == candidate.moves ? Desk.accent.opacity(0.14) : Desk.inset,
                                in: RoundedRectangle(cornerRadius: 5))
            }.buttonStyle(.plain)
        }
    }
}
