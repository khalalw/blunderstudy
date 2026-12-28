import SwiftUI
import TrainerCore

extension EnvironmentValues {
    @Entry var playLocalGame: @MainActor (LocalGame) -> Void = { _ in }
}

struct LocalGameView: View {
    @State var game: LocalGame
    let close: () -> Void
    @Environment(LocalEngine.self) private var engine
    @Environment(Library.self) private var library
    @State private var comparing = false
    @State private var ending = false
    @State private var failure: String?
    @State private var retry = UUID()

    private struct Request: Equatable {
        let revision: UUID
        let connection: UUID?
        let retry: UUID
    }

    private var focusClock: AnyView? {
        guard let clock = game.clock else { return nil }
        return AnyView(SparringClockView(clock: clock, player: game.side, opponent: game.opponentName,
                                         finished: game.finished, horizontal: true).frame(maxWidth: 590))
    }

    private var allowsFocus: Bool {
        guard game.sparring != nil, !game.preparing, !game.finished, game.boardLink == .screen,
              !game.awaitingCoach, failure == nil else { return false }
        if case .stockfish = game.sparring { return engine.interactiveSession != nil }
        return true
    }

    var body: some View {
        let tree = game.tree
        let lesson = game.lesson
        let preview = comparing ? lesson?.alternative : nil
        let heading = preview == nil ? game.status : "Alternative"
        let request = Request(revision: game.revision, connection: engine.interactiveSession, retry: retry)
        TrainingLayout(inspectorWidth: game.sparring == nil ? TrainingInspector.lab : TrainingInspector.practice,
                       practice: game.sparring != nil, allowsFocus: allowsFocus, focusClock: focusClock) {
            ChessBoard(position: preview?.position ?? tree.position, side: game.side, highlight: preview?.move ?? tree.lastMove,
                       replayPly: tree.ply, sound: game.sparring == nil ? nil : .sparring,
                       immediateDrops: true, play: game.myTurn ? { game.play($0) } : nil)
        } inspector: {
            if let opponent = game.sparring {
                SparringPanel(game: $game, opponent: opponent, close: close, failure: $failure)
            } else {
                customPanel(tree: tree, lesson: lesson, heading: heading, showingAlternative: preview != nil)
            }
        }
        .navigationTitle(game.sparring == nil ? "Play Stockfish" : "Sparring")
        .analysisHost("Back to game")
        .environment(\.threatsBlocked, !game.finished)
        .onChange(of: game.revision) { comparing = false }
        .onChange(of: preview?.position ?? tree.position, initial: true) { _, board in
            library.sawAnalysisBoard(board, gameID: nil)
        }
        .task(id: request) {
            guard game.sparring == nil else { return }
            failure = nil
            guard game.needsReply || game.terminalLesson else { return }
            do {
                if !game.checked, let decision = try await engine.customEndgameDecision(in: tree.history, mode: game.settings.mode) {
                    try Task.checkCancellation()
                    guard request.revision == game.revision else { return }
                    game.discuss(decision, revision: request.revision)
                    guard game.needsReply else { return }
                }
                guard game.needsReply, request.connection != nil else { return }
                try Task.checkCancellation()
                let move = try await engine.opponentMove(in: tree.history, settings: game.settings)
                try Task.checkCancellation()
                game.play(move, replyTo: request.revision)
            } catch {
                guard !Task.isCancelled, request.revision == game.revision else { return }
                failure = error.localizedDescription
            }
        }
    }

    private func customPanel(tree: AnalysisBoard, lesson: LabLesson?, heading: String, showingAlternative: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("CUSTOM POSITION · UNSCORED").font(Desk.caption).foregroundStyle(Desk.accent)
                Text(heading).font(.displayTitle).accessibilityAddTraits(.isHeader)
                Text("You play \(game.side.rawValue.capitalized) · \(game.settings.difficulty.rawValue)")
                    .foregroundStyle(Desk.muted)
            }
            if let lesson {
                CoachNote(lesson: lesson, comparing: $comparing, heading: heading)
                if game.teaching {
                    Button(comparing ? "Play on from \(lesson.played.notation)" : "Continue") {
                        comparing = false
                        game.resume()
                    }.keyboardShortcut(.defaultAction).buttonStyle(DeskButton(primary: true, wide: true))
                }
            } else if let miss = game.miss {
                LabCorrection(line: tree.history, miss: miss, start: 0)
            } else if game.needsReply {
                if engine.url == nil {
                    AnalysisSettingsLink { Text("Connect Stockfish in Settings") }
                } else if let failure {
                    Text(failure).foregroundStyle(Desk.muted)
                    Button("Retry") { retry = UUID() }
                } else {
                    ProgressView("Thinking…").controlSize(.small)
                }
            } else if game.myTurn && tree.history.claimable {
                Button("Claim draw") { game.claimDraw() }
            }
            if tree.ply > 0 && !showingAlternative {
                Text(tree.notation.suffix(8).joined(separator: "  ")).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !game.needsReply && !showingAlternative {
                AnalysisLink(title: "Analyze from here", side: game.side, library: library, style: .inline) {
                    try AnalysisBoard(line: tree.history)
                }
            }
            HStack(spacing: 8) {
                Button("Take back") {
                    if let ply = game.previousDecision { game.restart(at: ply) }
                }.disabled(game.previousDecision == nil)
                Button("Restart") { game.restart() }.disabled(tree.ply == 0 && !game.claimed)
            }
            .buttonStyle(DeskButton(wide: true))
            Spacer(minLength: 0)
            Divider()
            Text("This game ends when you leave. Your saved endgame and reviews stay in place.")
                .font(.callout).foregroundStyle(Desk.muted)
            FinishSessionButton(complete: game.finished, endgame: true) {
                if game.finished { close() } else { ending = true }
            }
        }
        .buttonStyle(DeskButton())
        .confirmSessionEnd(isPresented: $ending, endgame: true,
                           message: "This position will close. Your saved endgame and reviews stay in place.", finish: close)
    }
}
