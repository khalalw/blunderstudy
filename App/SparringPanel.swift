import AppKit
import Combine
import SwiftUI
import TrainerCore

/// Run every live turn locally. Only a completed game enters the analysis queue.
struct SparringPanel: View {
    @Binding var game: LocalGame
    let opponent: SparringOpponent
    let close: () -> Void
    @Environment(LocalEngine.self) private var engine
    @Environment(Library.self) private var library
    @Environment(\.chessnutEnabled) private var chessnutEnabled
    @State private var maia = MaiaOpponent()
    @State private var retry = UUID()
    @State private var feedback: Assessment?
    @Binding var failure: String?
    @State private var saveFailed = false

    @State private var timing: SparringTiming?
    @State private var resumeSignal: AsyncStream<Void>.Continuation?

    private struct Request: Equatable {
        let revision: UUID
        let stockfish: UUID?
        let retry: UUID
    }

    private struct Deadline: Equatable {
        let revision: UUID
        let resumes: Int
    }

    private var usesStockfish: Bool {
        if case .stockfish = opponent { return true }
        return game.awaitingCoach
    }

    var body: some View {
        let tree = game.tree
        let request = Request(revision: game.revision, stockfish: usesStockfish ? engine.interactiveSession : nil, retry: retry)
        let deadline = game.clock.flatMap { clock in
            clock.paused || game.finished ? nil : Deadline(revision: game.revision, resumes: clock.resumes)
        }
        VStack(alignment: .leading, spacing: game.timed ? 12 : 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("SPARRING · LOCAL PLAY").font(Desk.caption).foregroundStyle(Desk.accent)
                HStack(spacing: 10) {
                    Text(game.awaitingCoach ? "Move feedback" : game.status)
                        .font(.displayTitle).accessibilityAddTraits(.isHeader)
                    if game.needsReply && game.clock?.paused != true && failure == nil && (!usesStockfish || request.stockfish != nil) {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                }
                Text("You play \(game.side.rawValue.capitalized) against \(opponent.name)")
                    .foregroundStyle(Desk.muted)
                if game.canSwitchSides {
                    Button("Switch sides", systemImage: "arrow.left.arrow.right") { game.switchSides() }
                        .buttonStyle(QuietButton())
                        .help("Play the other color without rearranging the pieces.")
                }
            }

            if let clock = game.clock {
                SparringClockView(clock: clock, player: game.side, opponent: opponent.name, finished: game.finished)
                if let note = game.flagExplanation { Text(note).foregroundStyle(Desk.muted) }
            }
            if !game.preparing { recentMoves }
            if chessnutEnabled { ChessnutSparring(game: $game) }
            if game.preparing {
                if let control = game.clock?.control {
                    Text("\(ClockReading.format(control.base * 100)) per side · +\(control.increment)s per move")
                        .foregroundStyle(Desk.muted).monospacedDigit()
                }
                let ready = !game.timed || game.instant || timing != nil
                Button(game.timed ? "Start clock" : "Start game", systemImage: "play.fill") {
                    guard ready else { return }
                    game.startGame()
                }
                .keyboardShortcut(.defaultAction).buttonStyle(DeskButton(primary: true, wide: true))
                .disabled(!game.canStart || !ready)
            }
            if game.needsReply || game.awaitingCoach {
                if usesStockfish && request.stockfish == nil {
                    AnalysisSettingsLink { Text("Connect local Stockfish in Settings") }
                } else if let failure {
                    Text(failure).foregroundStyle(Desk.warning)
                    Button("Retry") { retry = UUID() }.buttonStyle(DeskButton())
                } else if game.awaitingCoach {
                    if let feedback { coachNote(feedback) }
                    else { MoveCheckProgress() }
                }
                if game.awaitingCoach {
                    Button(feedback == nil ? "Play on without feedback" : "Continue") { game.resume() }
                        .buttonStyle(DeskButton(primary: feedback != nil, wide: true))
                        .keyboardShortcut(.defaultAction)
                }
            } else if game.myTurn {
                drawOptions
            }

            if !game.preparing && !game.finished && !game.timed {
                HStack(spacing: 8) {
                    Button("Take back", systemImage: "arrow.uturn.backward") {
                        if let ply = game.previousDecision { game.restart(at: ply) }
                    }
                    .disabled(game.previousDecision == nil)
                    .help("Return to your previous turn")
                    Button("Restart", systemImage: "arrow.counterclockwise") { game.newGame() }
                        .disabled(tree.ply == 0)
                }
                .buttonStyle(DeskButton(wide: true))
            }
            if game.canAnalyze {
                // A value copy preserves the moves for stepping through the game.
                AnalysisLink(title: "Analyze from here", side: game.side, library: library, style: .inline) { game.analyze() }
            }
            Divider()
            if game.finished {
                result
            } else if game.canResign || (game.timed && !game.preparing) {
                Menu("End game") {
                    if game.canResign { Button("Resign and save") { game.resign() } }
                    if game.timed { Button("Restart game") { game.newGame() } }
                    Button("Discard game", role: .destructive, action: leave)
                }
                .menuStyle(.borderlessButton)
            } else {
                Button("Leave game", action: leave).buttonStyle(DeskButton(wide: true))
            }
        }
        .onChange(of: chessnutEnabled, initial: true) {
            if !chessnutEnabled { game.setBoard(.screen) }
        }
        .onChange(of: game.hasRecord, initial: true) { saveResult() }
        .onChange(of: game.clock?.resumes) { resumeSignal?.yield(()) }
        .task {
            guard game.timed && !game.instant && timing == nil else { return }
            let build = Task.detached(priority: .userInitiated) { [games = library.games] in
                SparringTiming(games: games)
            }
            let model = await withTaskCancellationHandler { await build.value } onCancel: { build.cancel() }
            if !Task.isCancelled { timing = model }
        }
        .task(id: deadline) { if let deadline { await watchFlag(deadline.revision) } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            game.setSleeping(true)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            game.setSleeping(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            game.discard()
        }
        .task(id: game.sessionID, priority: .utility) {
            guard case .maia = opponent, !game.finished else { return }
            await maia.prepare()
        }
        .task(id: request) { await respond(to: request) }
        .onDisappear { Task { [maia] in await maia.stop() } }
    }

    private func leave() {
        game.discard()
        close()
    }

    private func watchFlag(_ revision: UUID) async {
        while !Task.isCancelled, game.revision == revision, !game.finished, let clock = game.clock, !clock.paused {
            let now = SparringClock.now
            let left = clock.remaining(clock.turn, at: now)
            if left <= .zero {
                game.expire(at: now)
                return
            }
            do { try await Task.sleep(for: left, clock: .suspending) } catch { return }
        }
    }

    private func saveResult() {
        saveFailed = false
        guard game.hasRecord else { return }
        do { try library.saveSparring(game.completedGame()) }
        catch { saveFailed = true }
    }

    @ViewBuilder private var result: some View {
        if saveFailed {
            Text("Couldn’t save this game. Keep the board open and retry.").foregroundStyle(Desk.warning)
            Button("Retry save", action: saveResult).buttonStyle(DeskButton(primary: true, wide: true))
            Menu("Leave without saving") {
                Button("Discard game", role: .destructive, action: close)
            }
        } else {
            if game.hasRecord {
                Text(library.temporary ? "Added to your temporary library for this session." :
                    "Saved in Games for review and analysis.")
                    .foregroundStyle(Desk.muted)
            } else {
                Text("No game was saved.").foregroundStyle(Desk.muted)
            }
            if game.canSwitchSidesForRematch {
                Button("Switch sides and play again", systemImage: "arrow.left.arrow.right") {
                    guard !saveFailed else { return }
                    game.newGame(switchSides: true)
                }
                .buttonStyle(DeskButton(wide: true))
                .help("Play the next game as the other color.")
            }
            HStack(spacing: 8) {
                Button("Play again") { game.newGame() }.buttonStyle(DeskButton(wide: true))
                Button("Finish", action: close).buttonStyle(DeskButton(primary: true, wide: true))
            }
        }
    }

    private var recentMoves: some View {
        let line = game.tree.history
        let start = max(line.moves.count - game.tree.ply, line.moves.count - 6)
        return HStack(spacing: 8) {
            if game.tree.ply == 0 {
                Text("Move \(line.board.fullmoveNumber)").foregroundStyle(Desk.muted)
            } else {
                Text((start..<line.moves.count).map { index in
                    let board = line.boards[index]
                    let number = board.turn == .white ? "\(board.fullmoveNumber)." :
                        (index == start ? "\(board.fullmoveNumber)…" : "")
                    return number + line.notation(index)
                }.joined(separator: "  "))
            }
        }
        .monospacedDigit().fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
        .padding(12).background(Desk.inset, in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private var drawOptions: some View {
        let line = game.tree.history
        if line.claimable {
            Button("Claim draw") { game.claimDraw() }.buttonStyle(DeskButton())
        } else if !line.intendedClaims.isEmpty {
            Menu("Claim draw by move") {
                ForEach(line.intendedClaims, id: \.uci) { move in
                    Button(line.board.san(move)) { game.claimDraw(by: move) }
                }
            }
        }
    }

    private func coachNote(_ assessment: Assessment) -> some View {
        let line = game.tree.history
        let before = line.boards[line.moves.count - 1]
        return VStack(alignment: .leading, spacing: 5) {
            Text("Stockfish estimate").font(Desk.caption).foregroundStyle(Desk.muted)
            if assessment.stable, let grade = assessment.grade {
                Text(assessment.verdict).font(.headline)
                if grade == .miss, let alternative = before.parse(assessment.best) {
                    Text("Consider \(before.san(alternative)) instead.").foregroundStyle(Desk.accent)
                }
            } else {
                Text("No clear verdict on this move.")
            }
        }
    }

    private func respond(to request: Request) async {
        guard !Task.isCancelled, request.revision == game.revision, request.retry == retry else { return }
        failure = nil
        feedback = nil
        guard !usesStockfish || request.stockfish != nil else { return }
        let line = game.tree.history
        do {
            if game.awaitingCoach, let move = game.tree.lastMove {
                let result = try await engine.evaluate(position: line.boards[line.moves.count - 1],
                    initial: line.boards[0].fen, prefix: line.moves.dropLast().map(\.uci), move: move)
                try Task.checkCancellation()
                guard request.revision == game.revision else { return }
                feedback = result
            } else if game.needsReply {
                let earliest = ContinuousClock.now + .milliseconds(450)
                var target = Duration.zero
                if let clock = game.clock, !game.instant {
                    guard let timing else { return }
                    var rng = SystemRandomNumberGenerator()
                    target = timing.delay(line: line, control: clock.control, remaining: clock.turnBudget,
                                          rating: usesStockfish ? 1500 : opponent.level, using: &rng)
                }
                let move: Move
                switch opponent {
                case .maia(let elo):
                    move = try await maia.reply(in: line, elo: elo)
                case .stockfish:
                    move = try await engine.opponentMove(in: line, settings: game.settings)
                }
                try Task.checkCancellation()
                guard request.revision == game.revision, request.retry == retry,
                      !usesStockfish || request.stockfish == engine.interactiveSession else { return }
                if game.timed {
                    let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                    resumeSignal = signal
                    defer { signal.finish() }
                    try await SparringReply.wait(for: target, revision: request.revision, game: { game }, resumes: events)
                } else {
                    // Preserve the existing minimum animation time in untimed games.
                    try await Task.sleep(until: earliest, clock: .continuous)
                }
                try Task.checkCancellation()
                guard request.retry == retry, !usesStockfish || request.stockfish == engine.interactiveSession else { return }
                game.play(move, replyTo: request.revision)
            }
        } catch {
            guard !Task.isCancelled, request.revision == game.revision else { return }
            failure = error.localizedDescription
        }
    }
}
