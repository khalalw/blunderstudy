import SwiftUI
import TrainerCore

/// Today and Choose practice choose the preference. Only a mounted exercise connects.
struct TrainingInputMenu: View {
    @Environment(\.trainingBoard) private var trainingBoard
    @Environment(\.chessnutEnabled) private var chessnutEnabled

    var body: some View {
        if chessnutEnabled, let board = trainingBoard {
            Menu {
                Picker("Practice input", selection: Binding(get: { board.enabled }, set: { board.select($0) })) {
                    Text("Screen").tag(false)
                    Text("Chessnut").tag(true)
                }
            } label: {
                Label(board.enabled ? "Chessnut" : "Screen",
                      systemImage: board.enabled ? "square.grid.3x3" : "display")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Practice input")
            .accessibilityValue(board.enabled ? "Chessnut" : "Screen")
            .help("Choose the input for compatible exercises. Chessnut connects when you start practicing.")
        }
    }
}

struct TrainingInputControls: View {
    @Bindable var board: TrainingBoard
    let phase: TrainingTurn.Phase

    var body: some View {
        if board.enabled {
            VStack(alignment: .leading, spacing: 8) {
                ChessnutControls(board: board.connection, orientation: board.orientation, showsSound: false)
                if board.connection.state == .connected {
                    instruction
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Use screen", systemImage: "display") { board.select(false) }
                        .buttonStyle(.plain).foregroundStyle(Desk.accent)
                        .help("Disconnect Chessnut and continue this exercise on screen.")
                    Spacer(minLength: 6)
                    if board.connection.state == .connected {
                        Menu("Board options") {
                            Toggle("Hide board while solving", isOn: Binding(get: { board.reduced }, set: { board.focus($0) }))
                            Divider()
                            Picker("Sensor layout", selection: $board.manual) {
                                Text("Auto").tag(nil as BoardPerspective?)
                                Text("Standard").tag(BoardPerspective.white)
                                Text("Rotated").tag(BoardPerspective.black)
                            }
                        }
                        .menuStyle(.borderlessButton).fixedSize()
                    }
                }
                Divider()
            }
        } else {
            Button("Use Chessnut", systemImage: "square.grid.3x3") { board.select(true) }
                .buttonStyle(.plain).font(.callout).foregroundStyle(Desk.muted)
                .help("Connect a Chessnut for this and future practice sessions.")
        }
    }

    @ViewBuilder private var instruction: some View {
        switch phase {
        case .leadIn: Text("Watch the replay before moving.").foregroundStyle(Desk.muted)
        case .checking: Text("Checking your move…").foregroundStyle(Desk.muted)
        case .reply: Text("Wait for the reply.").foregroundStyle(Desk.muted)
        case .feedback: Text("Review on screen. Board input paused.").foregroundStyle(Desk.muted)
        case .answer:
            switch board.status {
            case .idle: Text("Waiting for the board…").foregroundStyle(Desk.muted)
            case .setup(let details):
                VStack(alignment: .leading, spacing: 3) {
                    Text("Match the position on screen.").fontWeight(.semibold)
                    Text(details).foregroundStyle(Desk.muted)
                }
            case .copying(let move): Text("Play \(move) on your board.").foregroundStyle(Desk.cyan)
            case .ready: Text("Your move on Chessnut.").foregroundStyle(Desk.mint)
            case .handling: Text("Finish placing the pieces.").foregroundStyle(Desk.muted)
            case .correction(let message): Text(message).foregroundStyle(Desk.warning)
            }
        }
    }
}
