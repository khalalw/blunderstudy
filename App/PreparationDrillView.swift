import SwiftUI
import TrainerCore

struct PreparationLink: View {
    let library: Library
    let target: PreparationTarget
    let side: BoardPerspective
    let pool: MaterialPool?
    @Environment(LocalEngine.self) private var engine
    @Environment(OnlinePlay.self) private var online: OnlinePlay?
    @State private var drill: PreparationDrill?

    var body: some View {
        if online?.locked == false, library.showsOpeningNames {
            // An unlinked chapter has no implied account or time control.
            let pools = pool.map { [$0] } ?? Set(library.games.lazy.filter { $0.side == side }
                .map(MaterialPool.init)).sorted { $0.label < $1.label }
            Group {
                if pools.count > 1 {
                    Menu("Beyond preparation", systemImage: "arrow.right.to.line") {
                        Section("Include personal games from") {
                            ForEach(pools, id: \.self) { choice in
                                Button(choice.label) { start(choice) }
                            }
                        }
                        Button("Local reference games only") { start(nil) }
                    }
                } else {
                    Button("Beyond preparation", systemImage: "arrow.right.to.line") { start(pools.first) }
                        .buttonStyle(DeskButton(wide: true))
                }
            }
            .help("Play the next decision after a real reply. This leaves your recall schedule unchanged.")
            .workspaceDestination(isPresented: Binding(get: { drill != nil }, set: { if !$0 { drill = nil } })) {
                if let drill { PreparationDrillView(drill: drill) }
            }
            Text("Practice the next decision after a real reply. Recall dates stay the same.")
                .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func start(_ selected: MaterialPool?) {
        guard online?.locked == false, library.showsOpeningNames else { return }
        drill = PreparationDrill(target: target, side: side, pool: selected, library: library, engine: engine)
    }
}

struct PreparationDrillView: View {
    let drill: PreparationDrill
    @Environment(OnlinePlay.self) private var online
    @Environment(\.closeWorkspace) private var dismiss
    @Environment(\.isEnabled) private var enabled
    @State private var shelf = ReferenceShelf()
    @State private var busy: Task<Void, Never>?
    @State private var request = UUID()
    @AppStorage("replaySpeed") private var speed = ReplaySpeed.normal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var intro = PuzzleLeadIn()
    @State private var problem: String?
    @State private var confirming = false

    var body: some View {
        Group {
            if online.locked || !drill.available {
                EmptyPane("Position unavailable", systemImage: "chessboard",
                          description: Text("The library or local engine changed. Start again when ready.")) {
                    WorkspaceBackButton(action: close)
                }
            } else if let turn = drill.current {
                board(turn)
            } else {
                waiting
            }
        }
        .onAppear {
            if drill.current == nil && problem == nil && busy == nil {
                shelf.load()
                next()
            }
        }
        .onChange(of: enabled) {
            if !enabled && busy != nil { stop(); problem = "Check paused." }
        }
        .onChange(of: online.locked) { if online.locked { stop() } }
        .onDisappear { stop() }
    }

    private var waiting: some View {
        VStack(spacing: 18) {
            if busy != nil {
                ProgressView("Checking positions on this Mac…")
                Button("Cancel check") { stop(); problem = "Check canceled." }.buttonStyle(DeskButton())
            } else {
                Text(problem ?? "Too few suitable positions").font(.trainingTitle)
                if problem == nil {
                    Text("No new decision passed the local checks in this batch. Try another line or index more completed reference games.")
                        .foregroundStyle(Desk.muted)
                }
                coverage
                if drill.hasMore || problem != nil {
                    Button(drill.hasMore ? "Check more positions" : "Try again", action: next)
                        .buttonStyle(DeskButton(primary: true))
                }
            }
            WorkspaceBackButton(action: close)
        }
        .multilineTextAlignment(.center).frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var coverage: some View {
        if drill.missingTables {
            Text("Some positions needed unavailable endgame tables.").font(.callout).foregroundStyle(Desk.muted)
        }
        if drill.partial || shelf.catalogUnavailable {
            Text("Search covered only part of the available games. Check indexes in Library → Reference games.")
                .font(.callout).foregroundStyle(Desk.muted)
        }
    }

    private func board(_ turn: PreparationTurn) -> some View {
        let leading = intro.active && turn.feedback == nil
        let before = intro.showsPrevious(enabled: leading, speed: speed, reduceMotion: reduceMotion)
        let position = before ? turn.before : turn.position
        let canPlay = !leading && turn.submitted == nil && enabled && busy == nil
        let action: ((Move) -> Void)? = canPlay ? { move in
            guard enabled, !online.locked, busy == nil else { return }
            do {
                try drill.commit(move, turnID: turn.id)
                run { try await drill.checkAnswer(turnID: turn.id) }
            } catch { problem = "This position is no longer available." }
        } : nil
        let physical = TrainingTurn(id: turn.id.uuidString, position: position,
                                    phase: leading ? .leadIn : turn.feedback != nil ? .feedback : canPlay ? .answer : .checking,
                                    previous: canPlay ? turn.before : nil, lastMove: canPlay ? turn.reply : nil, play: action)
        return TrainingLayout(inspectorWidth: TrainingInspector.practice, practice: true, physical: physical) {
            ChessBoard(position: position, side: drill.side, highlight: before ? nil : (turn.played ?? turn.reply),
                       replayPly: before ? 0 : turn.feedback == nil ? 1 : 2, play: action)
        } inspector: {
            if turn.feedback == nil || drill.hasMore {
                FinishSessionButton { confirming = true }.keyboardShortcut(.cancelAction)
            }
            if let feedback = turn.feedback {
                VerifiedFeedback(feedback: feedback.decision, source: feedback.verifier)
                ThreatControls()
                Divider()
                Text("Game example · " + feedback.example).font(.headline)
                Text(feedback.source).font(.callout).foregroundStyle(Desk.muted)
                Text("The game move is an example. Your grade comes from the local check. Recall is unchanged.")
                    .font(.callout).foregroundStyle(Desk.muted)
                coverage
                if drill.hasMore {
                    Button("Another reply", action: next)
                        .buttonStyle(DeskButton(primary: true, wide: true)).keyboardShortcut(.defaultAction)
                } else {
                    Button("Done", action: close)
                        .buttonStyle(DeskButton(primary: true, wide: true)).keyboardShortcut(.defaultAction)
                        .practiceKey(.escape, action: close)
                }
            } else if leading {
                Text("Opponent’s move").font(.headline)
            } else if busy != nil {
                MoveCheckProgress()
                Button("Cancel check") { stop() }.buttonStyle(DeskButton())
            } else if let move = turn.submitted {
                Text("You played " + turn.position.san(move)).font(.headline)
                if let problem { Text(problem).foregroundStyle(Desk.muted) }
                Button("Check this move") { run { try await drill.checkAnswer(turnID: turn.id) } }
                    .buttonStyle(DeskButton(primary: true, wide: true))
            } else {
                TurnHeading(turn: drill.side)
                if let problem { Text(problem).foregroundStyle(Desk.muted) }
            }
        }
        .threatReview(position, previous: turn.feedback == nil ? nil : turn.before.playing(turn.reply),
                      access: turn.feedback == nil ? .hidden : .review)
        .confirmSessionEnd(isPresented: $confirming, finish: close)
        .task(id: enabled ? turn.id : nil) {
            guard enabled, leading else { return }
            await intro.start(from: turn.before, move: turn.reply, to: turn.position, enabled: true,
                              speed: speed, reduceMotion: reduceMotion)
        }
    }

    private func next() {
        run {
            intro = PuzzleLeadIn()
            try await drill.next(sources: shelf.collections, directory: AppPaths.references)
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard enabled, !online.locked, busy == nil else { return }
        problem = nil
        let id = UUID()
        request = id
        busy = Task {
            defer { if id == request { busy = nil } }
            do { try await operation() }
            catch {
                guard id == request, !Task.isCancelled else { return }
                switch error {
                case LabError.changed:
                    problem = "This line or its source is no longer available. Choose another prepared line."
                case is StorageError:
                    problem = error.localizedDescription
                default:
                    problem = "Couldn’t verify this position locally. Check Stockfish and any required endgame tables."
                }
            }
        }
    }

    private func stop() {
        request = UUID()
        busy?.cancel()
        busy = nil
    }

    private func close() { stop(); dismiss() }
}
