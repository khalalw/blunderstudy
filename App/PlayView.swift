import AppKit
import SwiftUI
import TrainerCore

enum PlayDestination: String, CaseIterable {
    case sparring = "Sparring", lab = "Endgame Lab", lichess = "Lichess"
}

struct PlayView: View {
    let library: Library
    @Binding var page: Page?
    @Environment(OnlinePlay.self) private var play
    @Environment(LocalEngine.self) private var engine: LocalEngine?
    @Environment(\.chessnutEnabled) private var chessnutEnabled
    @Binding var destination: PlayDestination
    @State private var confirmRated = false

    private struct LabRequest: Equatable {
        let practice: Int
        let games: Int
        let engine: URL?
        let tables: Int
    }
    @State private var preview: (request: LabRequest, next: LabSuggestion?, confident: LabSuggestion?)?

    // Original diagrams outside the drill catalog. Keep the lobby useful offline
    // without exposing the next blind position or needing to start Stockfish.
    private static let examples = [
        "8/5pk1/1r4p1/1p6/3P4/2R3P1/5PK1/8 w - - 0 1",
        "8/5p2/3k2p1/p7/7P/2K2P2/P7/8 w - - 0 1"
    ].compactMap { try? Position(fen: $0) }

    var body: some View {
        let game = destination == .lichess ? play.game : nil
        let request = destination == .lab && library.lab.current == nil
            ? LabRequest(practice: library.practiceChangeNumber, games: library.games.count, engine: engine?.url,
                         tables: EndgameTables.shared.installationGeneration) : nil
        let current = preview?.request == request ? preview : nil
        let next = current?.next.flatMap { library.validForLab($0.exercise) ? $0 : nil }
        TrainingLayout(inspectorWidth: 332) {
            if destination == .lab {
                let saved = library.standaloneLab
                let board = saved?.line.board ?? next?.exercise.line.board ?? Self.examples.first(where: library.canPreviewLab)
                if let board {
                    ChessBoard(position: board, side: saved?.side ?? board.turn, showsCheck: false)
                }
            } else {
                ChessBoard(position: game?.position ?? Position(), side: game?.side ?? .white,
                           highlight: game?.moves.last, showsCheck: false)
            }
        } inspector: {
            if play.phase == .finished, let game {
                WorkspaceBackButton("Back to Play", wide: true, action: play.reset)
                    .disabled(play.importingResult)
                finish(game)
            } else {
                Text("Play").font(.displayTitle).accessibilityAddTraits(.isHeader)
                SegmentedChoice(title: "Play mode", selection: $destination,
                                options: PlayDestination.allCases.map { ($0.rawValue, $0) })
                Divider()
                switch destination {
                case .lichess: lobby
                case .lab:
                    LabLaunch(library: library, preview: next, confident: current?.confident) { preview = nil }
                        .task(id: request) {
                            guard let request else { preview = nil; return }
                            let linked = await ReferenceShelf.linkedCollections()
                            let ready = try? await library.labPreview(linked: linked, engineAvailable: request.engine != nil)
                            guard !Task.isCancelled else { return }
                            preview = (request, ready, nil)
                            let miss = try? await library.confidentLabReview(linked: linked, engineAvailable: request.engine != nil)
                            if !Task.isCancelled { preview?.confident = miss }
                        }
                        .onDisappear { preview = nil }
                case .sparring:
                    SparringSetup(openGames: library.games.isEmpty ? nil : { page = .games })
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear { if destination == .lichess { play.restoreIfNeeded() } }
        .onChange(of: chessnutEnabled, initial: true) {
            if !chessnutEnabled && play.chessnut { play.setChessnut(false) }
        }
        .onChange(of: destination) {
            play.setChessnut(false)
            if destination == .lichess { play.restoreIfNeeded() }
        }
        .onDisappear { if !play.locked { play.setChessnut(false) } }
        .alert("Find a rated game?", isPresented: $confirmRated) {
            Button("Cancel", role: .cancel) {}
            Button("Find rated game") { play.search() }
        } message: {
            Text("This \(play.clock.label) game counts toward your Lichess rating.")
        }
    }

    @ViewBuilder private var lobby: some View {
        @Bindable var play = play
        Text("Live play on Lichess").font(.trainingTitle).accessibilityAddTraits(.isHeader)
        if let id = play.account {
            HStack {
                Label(id, systemImage: "person.crop.circle").font(.headline)
                Spacer()
                Button("Sign out", action: play.signOut).buttonStyle(QuietButton())
            }
        } else if play.hasSavedLogin {
            Button("Retry saved login", systemImage: "arrow.clockwise", action: play.retryRestore)
                .buttonStyle(DeskButton(primary: true, wide: true))
            Button("Forget saved login", action: play.signOut).buttonStyle(QuietButton())
        } else {
            Text("Play another person on Lichess. Sign in to find a game or resume one in progress.")
                .foregroundStyle(Desk.muted)
            Button("Sign in with Lichess", systemImage: "person.crop.circle", action: play.signIn)
                .buttonStyle(DeskButton(primary: true, wide: true))
            Text("Keychain keeps you signed in on this Mac. Game history sync is separate.")
                .font(.callout).foregroundStyle(Desk.muted)
        }
        if let warning = play.loginWarning { Text(warning).font(.callout).foregroundStyle(Desk.warning) }
        if let message = play.notice { Text(message).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true) }
        Divider()
        RapidPicker(play: play)
        SegmentedChoice(title: "Game", selection: $play.rated, options: [("Casual", false), ("Rated", true)])
            .labeled
        if chessnutEnabled { OnlineBoardInput(play: play) }
        if play.account != nil {
            Button("Find \(play.rated ? "rated" : "casual") game · \(play.clock.label)", systemImage: "magnifyingglass") {
                if play.rated { confirmRated = true } else { play.search() }
            }
            .buttonStyle(DeskButton(primary: true, wide: true))
            .disabled(!play.canSearch)
            Button("Check for a game in progress") { play.recover() }
                .buttonStyle(DeskButton(wide: true))
        }
        Text(play.chessnut
             ? "Lichess assigns colors and runs the clocks, including while you copy moves. Analysis stays off during play."
             : "Lichess assigns colors and runs the clocks. Analysis stays off during play.")
            .font(.callout).foregroundStyle(Desk.muted)
        if library.temporary {
            Text("Temporary library. Completed games won’t save here.").font(.callout).foregroundStyle(Desk.warning)
        } else if let id = play.account, !library.lichessAccounts.isEmpty,
                  !library.lichessAccounts.contains(where: { $0.username == id }) {
            Text("Add this Lichess username in Settings → Accounts to save finished games here.")
                .font(.callout).foregroundStyle(Desk.warning)
        } else {
            Text("Finished games are verified and saved for review.").font(.callout).foregroundStyle(Desk.muted)
        }
        Link(destination: URL(string: "https://lichess.org/account/oauth/token")!) {
            HStack(spacing: 4) {
                Text("Manage Lichess access")
                Image(systemName: "arrow.up.right.square").imageScale(.small).accessibilityHidden(true)
            }
            .foregroundStyle(Desk.accent)
        }
        .font(.callout).buttonStyle(.link).tint(Desk.accent)
        .accessibilityHint("Opens the Lichess website")
    }

    @ViewBuilder private func finish(_ game: OnlineGame) -> some View {
        Text("Lichess  ·  \(game.result ?? "Game ended")").font(.trainingTitle).accessibilityAddTraits(.isHeader)
        if game.result != nil {
            switch play.save {
            case .saving, .waiting: Text("Checking the finished game with Lichess…")
            case .saved:
                Label("Saved for review", systemImage: "checkmark.circle").foregroundStyle(Desk.mint)
                Button("Open Games") { play.reset(); page = .games }.buttonStyle(DeskButton(wide: true))
            case .unavailable:
                Text("The game finished on Lichess but couldn’t be saved here. Check the account and connection, then retry or choose Games → Add games → Sync now.")
                Button("Retry import") { Task { await play.importFinished(into: library) } }
            }
        }
    }
}

private struct RapidPicker: View {
    @Bindable var play: OnlinePlay

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let presets = [LichessRapid.ten, .tenFive, .fifteen].map { ($0.label, Optional($0)) }
            SegmentedChoice(title: "Rapid", selection: $play.preset, options: presets + [("Custom", nil)])
                .labeled
                .help("Starting minutes + seconds added after each move")
            if play.preset == nil {
                let base = play.customBase
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel("Starting time")
                        Picker("Starting time", selection: $play.customBase) {
                            ForEach(LichessRapid.bases, id: \.self) { seconds in
                                Text(baseLabel(seconds)).tag(seconds)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel("Increment")
                        Picker("Increment", selection: $play.customClock) {
                            ForEach(LichessRapid.choices(for: base), id: \.self) { clock in
                                Text("\(clock.increment) sec").tag(clock)
                            }
                        }
                        .help("Seconds added after each move. Choices adjust to keep the game rapid.")
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
        }
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title).font(.callout).foregroundStyle(Desk.muted).accessibilityHidden(true)
    }

    private func baseLabel(_ seconds: Int) -> String {
        if seconds % 60 == 0 { return "\(seconds / 60) min" }
        if seconds < 60 { return "\(seconds) sec" }
        return "\(seconds / 60) min \(seconds % 60) sec"
    }
}

private struct OnlineBoardInput: View {
    @Bindable var play: OnlinePlay

    var body: some View {
        let sensor = play.sensor
        Toggle("Use Chessnut", isOn: Binding(get: { play.chessnut }, set: { play.setChessnut($0) }))
            .toggleStyle(.switch)
        if play.chessnut {
            ChessnutControls(board: sensor.connection, orientation: sensor.orientation, showsSound: false)
            if !sensor.instruction.isEmpty { Text(sensor.instruction).foregroundStyle(Desk.accent) }
            HStack {
                Toggle("Show clocks only", isOn: $play.hideBoard)
                if play.phase == .playing {
                    Spacer()
                    Button("Use screen") { play.setChessnut(false) }.buttonStyle(DeskButton())
                }
            }
        }
    }
}

/// Mounted instead of the training workspace. There is deliberately no
/// reference to Library, LocalEngine, an analysis session or a practice model.
struct OnlineRoom: View {
    let play: OnlinePlay
    @Environment(\.chessnutEnabled) private var chessnutEnabled
    @State private var confirm: OnlineGame.Command?

    var body: some View {
        Group {
            if play.phase == .playing, let game = play.game, let side = game.side {
                gameView(game, side: side)
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    Text(play.phase == .legacyReturn ? "Previous game" : "Lichess").font(.displayTitle)
                    if let message = play.notice { Text(message).foregroundStyle(Desk.muted) }
                    status
                }.frame(width: 360).deskPanel(26).frame(maxWidth: 412)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Desk.base)
        .onAppear { if play.phase == .interrupted { play.restoreIfNeeded() } }
        .onChange(of: chessnutEnabled, initial: true) {
            if !chessnutEnabled && play.chessnut { play.setChessnut(false) }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            play.suspend()
        }
        .onDisappear { if play.locked { play.suspend() } }
    }

    @ViewBuilder private var status: some View {
        switch play.phase {
        case .authorizing:
            Text("Finish signing in through your browser.")
            Button("Cancel", action: play.cancelLogin).keyboardShortcut(.cancelAction)
        case .restoring:
            HStack { ProgressView().controlSize(.small); Text("Restoring your Lichess login…") }
            Button("Cancel", action: play.cancelLogin).keyboardShortcut(.cancelAction)
        case .signingOut:
            HStack { ProgressView().controlSize(.small); Text("Signing out…") }
        case .checking, .connecting:
            HStack { ProgressView().controlSize(.small); Text("Checking game status…") }
        case .searching:
            HStack {
                ProgressView().controlSize(.small)
                Text("Finding a \(play.clock.label) \(play.rated ? "rated" : "casual") game…")
            }
            Button("Cancel search", action: play.cancelSearch).keyboardShortcut(.cancelAction)
                .buttonStyle(DeskButton(wide: true))
        case .interrupted:
            Text("A disconnect doesn’t pause the game. Finish on Lichess or reconnect before returning to training.")
            if play.account == nil {
                if play.hasSavedLogin {
                    Button("Retry saved login", action: play.retryRestore).buttonStyle(DeskButton(wide: true))
                }
                Button("Sign in with Lichess", action: play.signIn).buttonStyle(DeskButton(primary: true, wide: true))
            } else {
                Button("Reconnect") { play.recover() }.buttonStyle(DeskButton(primary: true, wide: true))
            }
            Link("Open Lichess", destination: URL(string: "https://lichess.org/")!)
        case .legacyReturn:
            Text("An earlier version opened a game in your browser. Finish that game before returning to training.")
            Button("I’ve finished playing", action: play.confirmPreviousGameEnded)
                .buttonStyle(DeskButton(primary: true, wide: true))
        default: EmptyView()
        }
    }

    @ViewBuilder private func gameView(_ game: OnlineGame, side: BoardPerspective) -> some View {
        let reduced = play.chessnut && play.hideBoard && play.sensor.connection.state == .connected
        let canMove = game.myTurn && !play.chessnut
        TrainingLayout(inspectorWidth: 294) {
            if reduced {
                GeometryReader { area in
                    OnlineClocks(game: game, side: side, width: area.size.width)
                        .frame(maxHeight: .infinity)
                }
            } else {
                ChessBoard(position: game.position, side: side, highlight: game.moves.last,
                           showsCheck: false, showsTargets: false,
                           play: canMove ? { move in
                               guard play.game?.id == game.id, play.game?.moves.count == game.moves.count else { return }
                               play.send(.move(move, .screen))
                           } : nil)
                    .id(game.moves.count)
            }
        } inspector: {
            VStack(alignment: .leading, spacing: 10) {
                if chessnutEnabled { OnlineBoardInput(play: play) }
                Text(play.chessnut ? "Clocks keep running while you copy moves or reconnect." :
                        "Clocks keep running if you disconnect.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
            HStack {
                Button("Reconnect") { play.recover() }.buttonStyle(DeskButton())
                Spacer()
                let early = game.moves.count < 2
                Button(early ? "Abort…" : "Resign…") { confirm = early ? .abort : .resign }
                    .buttonStyle(DeskButton()).disabled(game.pending != nil)
            }
        } header: {
            VStack(spacing: 14) {
                HStack {
                    Label("Lichess", systemImage: "globe").font(.trainingTitle)
                    Spacer()
                    if let update = game.update {
                        Text(OnlineClockReading.increment(update, for: side)).foregroundStyle(Desk.muted)
                    }
                }
                if !reduced { OnlineClocks(game: game, side: side) }
                HStack {
                    Text(game.pending != nil ? "Waiting for Lichess…" : (game.myTurn ? "Your move" : "Opponent’s move"))
                        .font(.headline)
                    Spacer()
                    if let last = game.lastSAN { Text("Last move   \(last)").foregroundStyle(Desk.muted) }
                }
                if game.update?.expirationMS != nil {
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        let time = game.firstMove(at: OnlinePlay.now) ?? 0
                        Text("First move within \((time + 999) / 1000)s").foregroundStyle(Desk.warning)
                    }
                }
                Divider()
            }
            .padding(.top, 22)
        }
        .alert(confirm == .abort ? "Abort game?" : "Resign game?", isPresented: Binding(
            get: { confirm != nil }, set: { if !$0 { confirm = nil } }
        ), presenting: confirm) { action in
            Button("Keep playing", role: .cancel) {}
            Button(action == .abort ? "Abort" : "Resign", role: .destructive) { play.send(action) }
        }
    }
}
