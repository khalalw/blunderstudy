import SwiftUI
import TrainerCore

private extension LibraryGame {
    var practiceDetails: String {
        let clock = game.tags["TimeControl"] != nil || isSparring ? timeControl : nil
        return [date, sourceCategory, clock].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Review the game at the original decision, even when feedback is showing
/// a later turn or a variation that never occurred in the game.
struct PracticeGameLink: View {
    let library: Library
    let gameID: String?
    let ply: Int
    @Binding var playback: UUID?
    var backTitle = "Back to practice"
    @State private var showing = false

    var body: some View {
        if let gameID, let item = library.gamesByID[gameID], item.game.positions.indices.contains(ply) {
            let position = item.game.positions[ply]
            let details = item.practiceDetails
            Divider()
            Button {
                playback = nil
                showing = true
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text("From your game")
                        Spacer()
                        Text("Move \(position.fullmoveNumber) · \(position.turn.rawValue.capitalized)")
                        Image(systemName: "chevron.right")
                    }
                    .font(.callout.weight(.semibold)).foregroundStyle(Desk.segmentText)
                    Text(item.title).lineLimit(2).truncationMode(.middle)
                    Text(details).font(.callout).foregroundStyle(Desk.muted)
                }
                .multilineTextAlignment(.leading)
                .padding(.vertical, 4)
            }
            .buttonStyle(BoardControlStyle())
            .accessibilityLabel("Open game at move \(position.fullmoveNumber), \(position.turn.rawValue) to move, \(item.title), \(details)")
            .help("Replay the game from this position")
            .workspaceDestination(isPresented: $showing) {
                PracticeGameReplay(item: item, startPly: ply, backTitle: backTitle)
            }
        }
    }
}

/// The source game stays replay-only even when opened from history with no
/// active practice session. Only the recorded moves and clocks are available.
struct PracticeGameReplay: View {
    let item: LibraryGame
    let startPly: Int
    let backTitle: String
    @Environment(Library.self) private var library
    @Environment(\.closeWorkspace) private var close
    @State private var selection: Int?

    private var ply: Int { selection ?? startPly }

    var body: some View {
        let game = item.game
        let frame = ReplayFrame(game: game, ply: ply)
        let clocks = game.replayClocks
        TrainingLayout(inspectorWidth: TrainingInspector.practice, fillsHeight: true) {
            ChessBoard(position: frame.position, side: item.side, highlight: frame.lastMove,
                       replayPly: frame.ply, sound: .replay)
        } inspector: {
            MoveList(root: game.positions[0], count: game.moves.count, ply: ply, tree: nil, select: { _ in }) { index in
                GameMoveCell(item: item, index: index, clock: clocks[index], selected: ply == index + 1,
                             showAnalysis: false, version: nil, job: nil, go: go)
                    .equatable()
            }
        } header: {
            VStack(alignment: .leading, spacing: 14) {
                WorkspaceBackButton(backTitle, wide: true, action: close)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(item.title).font(.trainingTitle).lineLimit(2).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Text(item.result).font(.headline).fixedSize()
                    }
                    Text(item.practiceDetails).foregroundStyle(Desk.muted)
                }
                Button("Puzzle position · Move \(game.positions[startPly].fullmoveNumber)", systemImage: "scope") {
                    go(startPly)
                }
                .buttonStyle(DeskButton(wide: true)).disabled(ply == startPly)
                MoveNavigation(label: "\(ply) / \(game.moves.count)", ply: ply, count: game.moves.count,
                               tree: nil, canAdvance: ply < game.moves.count, go: go,
                               back: { go(ply - 1) }, forward: { go(ply + 1) })
                Divider()
            }
            .padding(.top, 24)
        }
        .onChange(of: item.reviewedDecision(at: ply), initial: true) { _, index in
            if let index { library.sawDecision(.game(item.id, index)) }
        }
    }

    private func go(_ target: Int) {
        if item.game.positions.indices.contains(target) { selection = target }
    }
}
