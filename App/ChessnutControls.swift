import SwiftUI
import TrainerCore

/// A capture is an editable suggestion. Game synchronization still requires
/// an exact match and never consults the formation of the pieces.
struct ChessnutDiagram {
    let layout: BoardPerspective
    let placement: ChessnutPlacement
    let explanation: String

    init(_ reading: ChessnutPlacement, draft: [Character], manual: BoardPerspective?, reversed: Bool) {
        if let manual {
            layout = manual
            explanation = "Using your selected layout."
        } else if let exact = reading.diagramOrientation(matching: draft) {
            layout = exact
            explanation = "Detected the \(exact == .white ? "standard" : "rotated") layout."
        } else if let likely = reading.likelyDiagramOrientation {
            layout = likely
            explanation = "The pawns and back ranks suggest the \(likely == .white ? "standard" : "rotated") layout."
        } else {
            layout = reversed ? .black : .white
            explanation = "Direction unclear. Check the \(reversed ? "rotated" : "standard") preview before copying."
        }
        placement = reading.oriented(layout)
    }

    var kings: String? {
        func square(_ king: Character) -> String? {
            let pieces = placement.pieces
            guard let index = pieces.firstIndex(of: king), pieces.lastIndex(of: king) == index else { return nil }
            return BoardPerspective.white.label(at: BoardPerspective.white.cell(for: index))
        }
        guard let white = square("K"), let black = square("k") else { return nil }
        return "White king on \(white)  ·  Black king on \(black)"
    }
}

struct ChessnutCapture: View {
    let draft: [Character]
    @Binding var preview: ChessnutPlacement?
    let onRead: ([Character]) -> Void
    @State private var board = ChessnutConnection()
    @State private var manual: BoardPerspective?
    @AppStorage("chessnutReversed") private var reversed = false

    var body: some View {
        let diagram = board.state == .connected ? board.placement.map {
            ChessnutDiagram($0, draft: draft, manual: manual, reversed: reversed)
        } : nil
        VStack(alignment: .leading, spacing: 12) {
            Text("Arrange your pieces, then check the preview. Copying replaces this draft.").foregroundStyle(Desk.muted)
            ChessnutControls(board: board, orientation: diagram?.layout, showsSound: false, primaryConnect: true)
            if let diagram {
                Picker("Sensor layout", selection: $manual) {
                    Text("Auto").tag(nil as BoardPerspective?)
                    Text("Standard").tag(BoardPerspective.white)
                    Text("Rotated").tag(BoardPerspective.black)
                }.deskSegments()
                .onChange(of: manual) { if let manual { reversed = manual == .black } }
                Text(diagram.explanation)
                    .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                if let kings = diagram.kings { Text(kings).font(.headline) }
                Button("Copy position", systemImage: "square.on.square") {
                    guard board.state == .connected, let reading = board.placement,
                          reading.oriented(diagram.layout) == diagram.placement,
                          preview == diagram.placement else { return }
                    onRead(diagram.placement.pieces)
                }
                .buttonStyle(DeskButton(wide: true))
                .disabled(preview != diagram.placement || diagram.placement.pieces.allSatisfy { $0 == " " })
            }
        }
        .onChange(of: diagram?.placement, initial: true) { preview = diagram?.placement }
        .onDisappear { board.disconnect(); preview = nil }
    }
}

struct ChessnutControls: View {
    let board: ChessnutConnection
    let orientation: BoardPerspective?
    var showsSound = true
    var primaryConnect = false

    var body: some View {
        switch board.state {
        case .idle, .failed:
            if case .failed(let message) = board.state {
                Text(message).foregroundStyle(Desk.warning).fixedSize(horizontal: false, vertical: true)
            }
            Button("Connect Chessnut", systemImage: "square.grid.3x3", action: board.connect)
                .buttonStyle(DeskButton(primary: primaryConnect))
        case .searching, .connecting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text(board.state == .searching ? "Finding Chessnut…" : "Connecting…")
                Spacer()
                Button("Stop", action: board.disconnect).buttonStyle(QuietButton())
                    .accessibilityLabel("Cancel Chessnut connection")
            }
        case .choosing:
            Text("Choose your Chessnut").font(.headline)
            ForEach(board.devices) { device in
                Button(device.name) { board.choose(device.id) }.buttonStyle(DeskButton())
            }
            Button("Cancel connection", action: board.disconnect)
        case .connected:
            HStack {
                Label(orientation == .black ? "Chessnut · Rotated" : "Chessnut", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Desk.mint).font(.headline)
                Spacer()
                Button("Disconnect", action: board.disconnect)
                    .buttonStyle(QuietButton())
                    .accessibilityLabel("Disconnect Chessnut")
            }
            if showsSound { ChessnutSoundControls(board: board) }
        }
    }
}

struct ChessnutSparring: View {
    @Binding var game: LocalGame
    @Environment(\.isEnabled) private var active
    @State private var board = ChessnutConnection(sparring: true)
    @State private var sync = ChessnutSync()
    @State private var status = ""

    private struct Request: Equatable {
        let game: UUID
        let reading: UUID
        let enabled: Bool
    }

    private var request: Request {
        Request(game: game.revision, reading: board.revision,
                enabled: active && !game.finished && board.state == .connected)
    }

    var body: some View {
        let current = request
        VStack(alignment: .leading, spacing: 6) {
            if !game.finished || board.state != .idle {
                ChessnutControls(board: board, orientation: sync.orientation)
                if !game.finished && game.boardLink == .disconnected {
                    if game.timed && !game.preparing {
                        Text("Clock paused · Chessnut disconnected").foregroundStyle(Desk.warning)
                    }
                    Button("Continue on screen") {
                        board.disconnect()
                        game.setBoard(.screen)
                    }.buttonStyle(DeskButton())
                }
                if current.enabled, !status.isEmpty {
                    Text(status).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: board.state) { _, state in
            switch state {
            case .idle, .failed:
                if game.boardLink != .screen {
                    game.setBoard(game.timed || game.preparing ? .disconnected : .screen)
                }
            case .searching, .choosing, .connecting:
                game.setBoard(.waiting)
            case .connected: break
            }
        }
        .onChange(of: game.sessionID, initial: true) {
            if game.preparing && game.boardLink == .waiting && board.state == .idle { board.connect() }
        }
        .onChange(of: active && board.checkAlertsEnabled ? game.sessionID : nil, initial: true) { _, session in
            if session != nil {
                game.onSparringCheck = { [weak board] in board?.alertCheck() }
            } else {
                game.onSparringCheck = nil
            }
        }
        .onChange(of: active, initial: true) { _, enabled in
            guard enabled else {
                board.immediateInput = nil
                return
            }
            let game = $game, sync = $sync
            board.immediateInput = { placement, now in
                sync.wrappedValue.immediateReading(placement, game: &game.wrappedValue, at: now)
            }
        }
        .task(id: current) { await update(current) }
        .onDisappear {
            game.onSparringCheck = nil
            board.immediateInput = nil
            board.disconnect()
        }
    }

    private func update(_ current: Request) async {
        guard !Task.isCancelled, request == current else { return }
        guard current.enabled, let placement = board.placement else {
            sync.disarm()
            status = ""
            board.lights([])
            return
        }
        let action = sync.read(placement, game: game)
        if action == .ready {
            game.setBoard(.linked)
            board.lights([])
            status = game.myTurn ? "Play on your board or on screen." : "Board in sync."
            return
        }
        if game.preparing {
            game.setBoard(.waiting)
            status = ""
        }
        // Only the synchronous sensor callback may commit a timed move.
        if game.timed, case .play = action { return }
        // Don't flash the lights or commit while pieces are being lifted or replaced.
        do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
        guard !Task.isCancelled, current == request else { return }
        switch action {
        case .play(let move):
            board.lights([])
            game.play(move)
        case .adjust(let squares, let reply):
            board.lights(squares)
            status = reply.map { "Play \($0) on your board." } ??
                "Match \(Desk.count(squares.count, "lit square")) to the screen."
        case .rookFirst:
            board.lights([])
            status = "Move the king to castle, or play just the rook on screen."
        case .ready: break
        }
    }
}
