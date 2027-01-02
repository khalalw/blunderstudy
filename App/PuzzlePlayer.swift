import SwiftUI
import TrainerCore

/// The prompt owns only presentation delays. Game evidence, accepted moves
/// and checks waiting for Stockfish survive a pause in the practice snapshot.
struct PuzzlePlayer: View {
    let library: Library
    let exercise: Exercise
    let decision: Decision
    let run: PuzzleRun
    var retrying: UUID? = nil
    let next: () -> Void
    @Environment(\.blindMix) private var blindMix
    @Environment(LocalEngine.self) private var engine
    @Environment(OnlinePlay.self) private var online: OnlinePlay?
    @Environment(\.isEnabled) private var visible
    @Environment(\.scenePhase) private var phase
    @Environment(\.analysisHold) private var hold
    @AppStorage("puzzles.paused") private var puzzlesPaused = false
    var flash: PracticeFlash?
    var takeBack: () -> Void = {}
    @State private var retryPrompt: ImmediateRetry?
    @Environment(\.linkedAnalysis) private var destination
    var opening = DecisionOpening()
    @State private var failedReply = false
    @Environment(\.decisionClock) private var clock
    @Environment(\.trainingBoard) private var trainingBoard
    @State private var turnID = UUID()
    @Environment(\.puzzleRecall) private var recall
    private var uptime: TimeInterval { recall?.uptime() ?? ProcessInfo.processInfo.systemUptime }
    @State private var started: TimeInterval?
    @State var awaitingReply = false
    @State private var error: String?
    @State private var retry = 0
    @State private var rewind = PuzzleRewind()
    @State private var whyNot: WhyNotQuestion?
    @State private var inspecting: PracticeMiss?
    @State private var revealing = false
    @State private var expanded = false
    @State private var showingPlayed = false
    @State private var solutionStep: Int?
    @State private var playback: UUID?

    private var practiceBoard: ImmediateRetry? { library.practice.active?.retry }
    // This board also handles ordinary decision retries and paired exercises.
    private var personalPuzzle: Bool {
        guard case .game = exercise, let active = library.practice.active, active.current == exercise,
              active.pair == nil, active.mixed == nil else { return false }
        guard let retrying else { return true }
        return library.practice.answer?.id == retrying && library.practice.answer?.puzzle != nil
    }

    private struct Preparation: Equatable {
        let run: PuzzleRun
        let connection: UUID
        let smallNet: Bool
    }

    private func preparation(ready: Bool) -> Preparation? {
        guard ready, visible, phase == .active, online?.locked == false, hold == nil, !puzzlesPaused,
              personalPuzzle, !library.gameAnalysisActive, let connection = engine.backgroundSession else { return nil }
        return Preparation(run: run, connection: connection, smallNet: engine.usesSmallNet)
    }

    private var nextTitle: String {
        if !blindMix && library.practiceSetAnswered { return "Done" }
        return library.practice.active?.ongoingPuzzles == true ? "Next puzzle" : "Next"
    }

    var body: some View {
        let guided = library.practice.active?.pair?.guided == true
        let unscored = library.practice.active?.unscored == true
        let run = self.run
        let shown = max(0, run.ply - (awaitingReply ? 1 : 0))
        let final = practiceBoard?.outcome == .matched ? run.line[run.ply] : run.pending
        let moves = Array(run.prefix.prefix(shown)) + [final].compactMap { $0 }
        let history = PuzzleHistory(root: decision.position, previous: decision.previous,
                                    setup: decision.previousMove, moves: moves)
        let frame = history.played.last
        let board = frame?.position ?? decision.position
        let connection = engine.interactiveSession
        let canCheck = connection != nil || run.position(from: decision.position)?.smallEnding == true
        let checkBlocked = !canCheck || error != nil
        let starting = retrying == nil && run.ply == 0 && final == nil
        let before = starting && opening.before(decision, in: library)
        let leading = starting && opening.active
        let previous = rewind.locked
        let displayed = history.frame(stepsBack: before ? 1 : rewind.distance)
        let enabled = final == nil && !leading && !awaitingReply && !previous && !revealing
        let takingBack = flash?.mark == .miss
        let preparation = preparation(ready: enabled && !takingBack && practiceBoard?.outcome == nil)
        let solved = practiceBoard?.outcome == .matched || practiceBoard?.outcome == .alternative
        let settled = retrying != nil && (revealing || solved)
        let playedLine = settled ? retryLine : nil
        let onPlayed = showingPlayed || (!revealing && practiceBoard?.outcome == .alternative)
        let reviewLine = onPlayed ? gameLine ?? playedLine ?? run.line : run.line
        let solution = settled
            ? Replay(position: decision.position, line: reviewLine, step: solutionStep ?? run.ply + 1, limit: 255) : nil
        let replyTree = solved && !revealing && !awaitingReply && !previous &&
            destination != nil && destination?.wrappedValue == nil
            ? try? AnalysisBoard(decision: decision, continuation: solution?.visibleMoves ?? moves) : nil
        let answer: ((Move) -> Void)? = enabled ? { submit($0, at: run.ply) } : nil
        let play: ((Move) -> Void)? = enabled ? answer :
            replyTree?.canPlay == true ? { explore($0, from: solution?.position ?? board, tree: replyTree) } : nil
        let visible = solution?.position ?? displayed.position
        // The saved line can already contain the opponent reply while only
        // the player's move is visible. Never send that next edge early.
        let feedback = revealing || practiceBoard?.outcome != nil
        // A stalled retry shows feedback controls, but the unchecked move
        // still grants no access to threats or the solution until reveal.
        let feedbackControls = feedback || (retrying != nil && run.requestID != nil && checkBlocked)
        let access: ThreatAccess = feedback && !enabled && !previous && !awaitingReply
            ? .feedback(for: decision, in: library) : .hidden
        let physical = TrainingTurn(id: "\(turnID)-\(run.ply)", position: visible,
                                    phase: takingBack ? .leadIn : enabled ? .answer : feedbackControls ? .feedback :
                                        awaitingReply ? .reply : leading || previous ? .leadIn : .checking,
                                    previous: enabled ? history.prior : nil,
                                    lastMove: enabled ? displayed.lastMove : nil,
                                    showingHint: enabled && practiceBoard?.showingHint == true, play: answer)
        let reviewing = feedback && !takingBack
        TrainingLayout(inspectorWidth: TrainingInspector.practice, practice: true, physical: physical, feedback: reviewing) {
            if let solution {
                // The recorded game can have a different move at the same ply.
                let accepted = solved && playback == nil && solution.visibleMoves == moves
                let check = flash?.mark == .correct ? flash : PracticeFlash.restoredCheck
                ChessBoard(position: solution.position, side: decision.position.turn, highlight: solution.highlight,
                           replayPly: solution.current, inspectPieces: true, play: play)
                    .environment(\.playingSolution, playback != nil)
                    .practiceFlash(accepted ? check : nil) {}
            } else {
                ChessBoard(position: visible, side: decision.position.turn,
                           highlight: displayed.lastMove, replayPly: displayed.ply,
                           hintSquare: enabled ? practiceBoard?.hintSquare(from: decision.position) : nil,
                           inspectPieces: final != nil && !previous,
                           play: play)
                    .transformEnvironment(\.practiceMark) { if awaitingReply { $0 = .correct } }
                    .practiceFlash(!previous && final != nil ? flash : nil) {
                        takeBack()
                        turnID = UUID()
                    }
            }
        } inspector: {
            // Keep the solver's turn and the accepted prefix in the sidebar
            // while the board alone shows the missed move.
            let prompt = takingBack ? PuzzleHistory(root: decision.position, previous: decision.previous,
                                                     setup: decision.previousMove, moves: run.prefix) : history
            let promptBoard = prompt.frame().position
            let promptRetry = takingBack ? retryPrompt : practiceBoard
            // The first miss in a combination already has a saved retry.
            // Only show retry controls if the player was retrying before it.
            let retrying = takingBack && retryPrompt == nil ? nil : self.retrying
            let retryTurn = retrying != nil && (enabled || previous || takingBack)
            VStack(alignment: .leading, spacing: reviewing ? PracticeResult.spacing : blindMix ? 14 : 12) {
                let status = guided ? "Guided · Unscored" : unscored ? "Unscored review" : "Unscored practice"
                let label = Text(status.uppercased()).font(Desk.caption).foregroundStyle(Desk.accent)
                let showsStatus = solution == nil && !retryTurn && (guided || unscored)
                if showsStatus && !reviewing { label }
                if let solution {
                    retryFeedback(solution, line: reviewLine, played: playedLine, showingPlayed: onPlayed)
                } else if let retrying, promptRetry?.outcome == .missed, let frame {
                    PuzzleVerdict(feedback: .miss(practiceBoard?.puzzleFeedback), san: frame.san,
                                  allowsMate: frame.position.hasMateInOne)
                    PracticeReveal(show: { reveal(retrying) }) {
                        analysisLink(moves)
                        originalAttempt
                    }
                } else if promptRetry?.outcome == .unclear {
                    if practiceBoard?.puzzleFeedback == .stillWinning, let frame {
                        PuzzleVerdict(feedback: .stillWinning, san: frame.san, graded: false)
                    } else {
                        PracticeResult(title: "Inconclusive", san: frame?.san)
                    }
                } else if let id = run.requestID, !takingBack {
                    if retrying == nil && !unscored { Text("Move saved").font(.system(size: 19, weight: .semibold)) }
                    if checkBlocked {
                        Text(error ?? (retrying == nil && !unscored ? "Connect Stockfish to compare your move, or check it later in Practice history." : "Connect Stockfish to check this alternative."))
                        if !canCheck {
                            AnalysisSettingsLink { Text("Connect Stockfish") }
                        } else {
                            Button("Retry check") { error = nil; retry += 1 }
                        }
                        if let retrying { retryOptions(retrying) }
                        else { Button("Continue ungraded") { resolve(id, check: nil) } }
                    } else {
                        MoveCheckProgress()
                        if retrying != nil {
                            retryLinks(skip: true)
                        } else if !blindMix {
                            Text("Pause to stop the check. It will resume with the puzzle.").foregroundStyle(.secondary)
                        }
                    }
                } else if retryTurn, let retrying {
                    RetryPrompt(turn: promptBoard.turn,
                                status: guided || unscored ? status : "Retry · Score and review date unchanged",
                                rewind: rewind, count: prompt.count, moves: prompt.played.map(\.san),
                                hinted: promptRetry?.showingHint == true, hint: { hint(at: run.ply) },
                                reveal: { reveal(retrying) }) {
                        if let missedMove = promptRetry?.missedMove {
                            Button("Show reply", systemImage: "arrowshape.turn.up.left") { showReply(missedMove) }
                        }
                        originalAttempt
                        if !checkingDailyRetry { skipRetry }
                    }
                    if let error { Text(error).foregroundStyle(.secondary) }
                } else if leading {
                    Text("Opponent’s move").font(.headline)
                } else if previous && run.ply == 0 {
                    PuzzleHistoryHeading(rewind: rewind, count: history.count)
                } else if awaitingReply {
                    Text("Opponent’s reply").font(.system(size: 19, weight: .semibold))
                } else if blindMix && retrying == nil && run.ply == 0 && (enabled || takingBack) {
                    MixPrompt(turn: promptBoard.turn, hint: { hint(at: 0) }, skip: next, scored: !unscored)
                    if let error { Text(error).foregroundStyle(.secondary) }
                } else if retrying == nil, run.ply == 0, let set = library.practice.active,
                          set.minutes > 0 || set.unlimited || set.skipOnly || (takingBack && library.practice.answer?.puzzle == nil) {
                    DecisionPrompt(library: library, decision: decision, unscored: unscored,
                                   hint: { hint(at: 0) })
                    if let error { Text(error).foregroundStyle(.secondary) }
                } else {
                    // Keep the replay buttons stationary for repeated clicks.
                    if previous {
                        PuzzleHistoryHeading(rewind: rewind, count: history.count)
                    } else {
                        TurnHeading(turn: promptBoard.turn)
                    }
                    if !prompt.played.isEmpty {
                        Text(prompt.played.map(\.san).joined(separator: "   "))
                            .font(.body.monospaced().bold()).opacity(previous ? 0.55 : 1).deskPanel(10)
                    }
                    Text(previous ? "Return to your turn to play." : run.ply == 0 ?
                         "Play the move you would choose in a game." : "Continue from here.")
                        .foregroundStyle(.secondary)
                    if enabled || previous || takingBack {
                        Divider()
                        if let error { Text(error).foregroundStyle(.secondary) }
                        HintButton(scored: !guided && !unscored) { hint(at: run.ply) }
                            .buttonStyle(DeskButton(wide: true)).disabled(previous)
                        if !guided && retrying == nil && run.ply == 0 && library.practice.active?.retryOf == nil {
                            Button(library.practice.active?.pair == nil ? "I remember this · Try another" : "I remember this · Skip",
                                   action: replace)
                                .practiceKey("s", action: replace).help("I remember this position (S)")
                                .buttonStyle(.plain).foregroundStyle(Desk.muted)
                        }
                    }
                }
                if showsStatus && reviewing { label }
                if !retryTurn, takingBack || (!leading && final == nil && !awaitingReply && !feedback) {
                    if prompt.count > 0 {
                        PuzzleMoveControls(rewind: rewind, count: prompt.count)
                    }
                    if retrying == nil {
                        PreviousPuzzleButton(position: decision.position, current: promptBoard)
                    }
                }
                if !takingBack, let retrying, let answer = library.practice.answer, answer.id == retrying,
                   settled || practiceBoard?.outcome == .unclear {
                    if !settled { revealButton(retrying) }
                    PracticeMore(sparring: settled
                                 ? PracticeSparring(playback: $playback, decision: decision, library: library) : nil,
                                 expanded: $expanded, reflection: PracticeReflection(library: library, answer: answer)) {
                        if settled { whyNotButton }
                        analysisLink(solution?.visibleMoves ?? moves)
                    }
                    if expanded {
                        originalAttempt
                        if !guided && !unscored {
                            Text("First miss kept · Review date unchanged").font(.callout).foregroundStyle(Desk.muted)
                            ReviewMenu(library: library, exercise: exercise)
                        }
                        if settled, let reason = library.personalPickReason(showingSolution: true) {
                            Text(reason).foregroundStyle(Desk.muted)
                        }
                        if case .game = exercise, settled {
                            SimilarPracticeLink(library: library, exercise: exercise, playback: $playback)
                        }
                    }
                }
            }
            // Keep V mounted when Try again moves Show solution from the
            // feedback controls to the prompt. A miss has its own shortcuts.
            .practiceKey("v", when: retrying != nil && !revealing && promptRetry?.outcome != .missed && (enabled || feedbackControls)) {
                if let retrying { reveal(retrying) }
            }
            .buttonStyle(DeskButton()).disabled(takingBack)
        } footer: {
            if let retrying, feedbackControls, !takingBack {
                FeedbackActions {
                    if feedback, library.practice.answer?.id == retrying {
                        PracticeContext(library: library, decision: decision, playback: $playback)
                    }
                    PracticeActions(retry: solved ? nil : { restart(retrying) }, nextTitle: nextTitle,
                                    next: checkingDailyRetry ? nil : next,
                                    retryByDefault: !revealing && practiceBoard?.outcome == .missed)
                }
            }
        }
        .threatReview(visible, previous: solution == nil ? history.prior : solution?.previous ?? decision.previous,
                      access: access, settled: settled)
        .whyNot($whyNot, physical: physical, threatAccess: access)
        .practiceReply($inspecting, physical: physical)
        .onChange(of: retrying) { whyNot = nil }
        .onChange(of: practiceBoard, initial: true) { _, retry in
            if retry?.run.pending == nil, retry?.outcome == nil { retryPrompt = retry }
        }
        .task {
            if started == nil { started = uptime }
            guard starting else { return }
            await opening.start(decision, in: library)
            if !Task.isCancelled { started = uptime }
        }
        .onChange(of: retrying == nil && final == nil && !leading && !awaitingReply, initial: true) { _, ready in
            clock?.setReady(ready)
        }
        .onDisappear { clock?.setReady(false) }
        .onChange(of: practiceBoard?.outcome == .missed ? retrying : nil, initial: true) { _, id in
            if let id { library.displayedSkillFeedback(id) }
        }
        .onChange(of: before, initial: true) { _, before in
            guard !before else { return }
            if let id = library.practice.answer?.id { library.displayedFeedback(id) }
            else { library.displayExercise(exercise, session: library.practice.active?.pair?.episode.id) }
        }
        .alert("Couldn’t replay this position", isPresented: $failedReply) {
            Button("OK", role: .cancel) {}
        }
        .task(id: preparation, priority: .utility) {
            guard let preparation, !Task.isCancelled, !library.gameAnalysisActive,
                  preparation.connection == engine.backgroundSession else { return }
            try? await engine.preparePuzzleSolution(preparation.run, decision: decision)
        }
        .task(id: awaitingReply) {
            guard awaitingReply else { return }
            AccessibilityNotification.Announcement(PracticeMark.correct.label).post()
            do { try await Task.sleep(for: PracticeMark.feedbackDelay) }
            catch { return }
            awaitingReply = false
            started = uptime
        }
        .task(id: "\(revealing)-\(run.requestID?.uuidString ?? "")-\(connection?.uuidString ?? "")-\(retry)") {
            let check = PracticeAnswerCheck(library: library, engine: engine, decision: decision, connection: connection)
            guard check.isCurrent, !takingBack, !revealing, practiceBoard?.outcome == nil,
                  let id = run.requestID, canCheck else { return }
            error = nil
            do {
                let result = try await check.puzzle(run, personal: personalPuzzle, mixed: library.practice.answer?.mixed?.proof)
                if check.isCurrent { resolve(id, check: result) }
            } catch {
                if check.isCurrent { self.error = error.localizedDescription }
            }
        }
    }

    private func replace() {
        var changed = false
        library.edit { changed = $0.replaceRemembered(library: library.games, analyses: library.analyses) }
        if !changed { error = "No other eligible position right now." }
    }

    /// A retry can diverge later than the scored answer. Only attach a
    /// continuation when it belongs to this exact move and prefix.
    private var retryLine: [String]? {
        guard let retry = practiceBoard else { return nil }
        if retry.outcome == .matched { return run.line }
        guard let move = run.pending ?? retry.missedMove else { return nil }
        let moves = run.prefix + [move]
        if let check = retry.turnCheck, check.playedLine.first == move { return run.prefix + check.playedLine }
        if let saved = library.practice.answer?.assessment?.playedLine, saved.starts(with: moves) { return saved }
        if let saved = library.practice.savedRetryAnalysis(for: decision, analyses: library.analyses),
           saved.playedLine.starts(with: moves) { return saved.playedLine }
        return moves
    }

    private func retryMate(_ moves: [String]) -> String? {
        if let mate = PracticeLesson.allowedMate(from: decision.position, moves: moves, at: run.ply) { return mate }
        let check = practiceBoard?.turnCheck ?? library.practice.answer?.assessment
        guard let check, check.stable, check.puzzleFeedback == .allowsMate,
              check.playedLine == moves || run.prefix + check.playedLine == moves else { return nil }
        return "Your opponent can force checkmate."
    }

    private var gameLine: [String]? {
        guard practiceBoard?.outcome == .matched, run.line.first != decision.example.uci,
              !library.isDisputed(exercise), !library.practice.mixedDisputed(exercise) else { return nil }
        return decision.recordedLine(in: library)
    }

    private var retryTitle: String {
        switch practiceBoard?.outcome {
        case .matched: "You found it"
        case .alternative: practiceBoard?.puzzleFeedback == .stillWinning ? "Still winning" : "Good alternative"
        case .unclear: "Inconclusive"
        case .missed: "Miss"
        case nil: practiceBoard?.missedMove != nil ? "Miss" : "Solution"
        }
    }

    @ViewBuilder private func retryFeedback(_ replay: Replay, line: [String], played: [String]?, showingPlayed: Bool) -> some View {
        let board = decision.position
        let ply = run.ply
        let san = played.flatMap { board.replay(Array($0.prefix(ply + 1)))?.last?.san }
        PracticeResult(title: retryTitle, san: san)
            .onAppear {
                if let retrying, practiceBoard?.outcome == .matched { library.displayedFeedback(retrying, solution: true) }
            }
        let game = gameLine
        let inGame = showingPlayed && game != nil
        let lessonLine = inGame ? run.line : line
        if !library.isDisputed(exercise), !library.practice.mixedDisputed(exercise),
           let turn = PracticeLesson.turn(in: lessonLine, step: inGame ? 0 : replay.current, revealed: true),
           let idea = retryLesson(line: lessonLine, played: played, turn: turn, compareGame: game != nil) {
            ExplanationText(idea, at: board, lines: [lessonLine] + [game].compactMap { $0 })
                .practiceExplanation()
                .id(idea)
        }
        let comparison = san.flatMap { playedSAN -> PracticeComparison? in
            let start = game == nil ? ply : 0
            let other = game == nil ? playedSAN : board.san(decision.example)
            guard let best = board.replay(Array(run.line.prefix(start + 1)))?.last?.san, best != other else { return nil }
            return PracticeComparison(move: best, played: other, showingBest: !showingPlayed, ply: start,
                                      kind: game == nil ? .answer : .game) {
                if let retrying { reveal(retrying) }
                solutionStep = start + 1
            } yourLine: {
                playback = nil
                self.showingPlayed = true
                solutionStep = start + 1
            }
        }
        let step = Binding(get: { solutionStep ?? ply + 1 }, set: { solutionStep = $0 })
        replay.practiceControls(step, playback: $playback, comparison: comparison,
                                played: replay.current == ply + 1 ? san : nil)
    }

    private func retryLesson(line: [String], played: [String]?, turn: Int, compareGame: Bool) -> String? {
        if turn == run.ply, let played, let mate = retryMate(played) {
            return PracticeLesson.mateLesson(mate, from: decision.position, solution: run.line, at: turn,
                                             history: try? decision.replayLine(), proof: decision.savedReview(in: library.analyses))
        }
        if compareGame, turn == 0,
           let idea = PracticeLesson.solvedRetry(decision: decision, solution: run.line, analyses: library.analyses) {
            return idea
        }
        return PracticeLesson.line(from: decision.position, moves: line, at: turn)
    }

    private func analysisLink(_ moves: [String]) -> some View {
        AnalysisLink(title: "Analyze from here", side: decision.position.turn, library: library,
                     gameID: exercise.gameID, style: .inherited) {
            playback = nil
            return try AnalysisBoard(decision: decision, continuation: moves)
        }
    }

    private func explore(_ move: Move, from board: Position, tree: AnalysisBoard?) {
        guard let tree, let retrying, library.practice.answer?.id == retrying, practiceBoard?.run == run else { return }
        do {
            try destination?.openAnalysis(tree, adding: move, from: board, side: decision.position.turn,
                                          library: library, gameID: exercise.gameID,
                                          threatAccess: .feedback(for: decision, in: library))
        } catch { failedReply = true }
    }

    private func revealButton(_ id: UUID) -> some View {
        Button("Show solution") { reveal(id) }.help("Show solution (V)")
    }

    private func reveal(_ id: UUID) {
        guard library.practice.answer?.id == id, practiceBoard?.run == run else { return }
        library.displayedFeedback(id, solution: true)
        solutionStep = run.ply + 1
        showingPlayed = false
        revealing = true
        playback = nil
    }

    private var checkingDailyRetry: Bool {
        library.practice.daily != nil && retrying != nil && practiceBoard?.outcome == nil && run.pending != nil
    }

    @ViewBuilder private var whyNotButton: some View {
        if let root = try? decision.replayLine(),
           let question = WhyNotQuestion.after(line: root, solution: run.line, ply: run.ply, revealed: true,
                                               replayStep: revealing && !showingPlayed ? solutionStep : nil,
                                               solved: practiceBoard?.outcome == .matched) {
            WhyNotButton {
                playback = nil
                whyNot = question.offeringCommon(in: library, for: exercise,
                                                   excluding: [library.practice.answer?.moves.first, run.pending])
            }
        }
    }

    private func retryOptions(_ id: UUID) -> some View {
        HStack {
            revealButton(id).buttonStyle(QuietButton())
            Spacer()
            retryLinks(skip: false)
        }
    }

    private var originalAttempt: some View {
        Button("Original attempt", systemImage: "clock.arrow.circlepath") { library.edit { $0.endRetry() } }
            .accessibilityLabel("Review original attempt")
    }

    private var skipRetry: some View {
        let title = library.practice.active?.ongoingPuzzles == true ? "Next puzzle" : "Skip retry"
        return Button(title, systemImage: "arrow.right", action: next)
            .practiceKey("n", action: next).help("\(title) (N)")
    }

    private func retryLinks(skip: Bool) -> some View {
        HStack {
            originalAttempt
            if skip && !checkingDailyRetry {
                Spacer()
                skipRetry
            }
        }.labelStyle(.titleOnly).buttonStyle(.plain).foregroundStyle(Desk.muted)
    }

    private func showReply(_ move: String) {
        let saved = library.practice.savedRetryAnalysis(for: decision, analyses: library.analyses)
        guard let root = try? decision.replayLine(), practiceBoard?.run == run, practiceBoard?.missedMove == move,
              let miss = PracticeMiss(root: root, prefix: run.prefix, move: move, expected: run.line[run.ply],
                                      assessment: library.practice.answer?.assessment, turnCheck: practiceBoard?.turnCheck, alternative: saved)
        else { error = "Couldn’t replay this move."; return }
        inspecting = miss
    }

    private func restart(_ id: UUID) {
        var restarted = false
        guard library.edit({ restarted = $0.retryNow(id, library: library.gamesByID) }), restarted else { return }
        turnID = UUID()
        playback = nil
        showingPlayed = false
        solutionStep = nil
        revealing = false
        expanded = false
        error = nil
    }

    private var moveSeconds: Double {
        if let clock { return (library.practice.daily?.playableSeconds ?? 0) + clock.delta }
        let elapsed = max(0, uptime - (started ?? uptime))
        return trainingBoard?.decisionSeconds(fallback: elapsed) ?? elapsed
    }

    private func hint(at ply: Int) {
        guard !rewind.locked else { return }
        if retrying != nil {
            library.edit(context: trainingBoard?.interaction) { $0.showRetryHint() }
        } else {
            var accepted = false
            let saved = library.edit(context: trainingBoard?.interaction) {
                accepted = $0.requestHint(for: exercise, expectedPly: ply,
                                           seconds: moveSeconds,
                                           library: library.gamesByID, analyses: library.analyses)
            }
            if !saved || !accepted { error = "Couldn’t save the hint. Try again." }
        }
    }

    private func submit(_ move: Move, at ply: Int) {
        guard !awaitingReply, !revealing, run.pending == nil, !rewind.locked else { return }
        var accepted = false
        let saved = library.edit(context: trainingBoard?.interaction) {
            if let retrying {
                accepted = $0.playRetry(move, attempt: retrying, expectedPly: ply, library: library.gamesByID, analyses: library.analyses)
                return
            }
            accepted = $0.playPuzzle(move, exercise: exercise, expectedPly: ply,
                                     seconds: moveSeconds,
                                     library: library.gamesByID, analyses: library.analyses)
        }
        guard saved && accepted else { error = "Couldn’t save this move. Try again."; return }
        error = nil
        awaitingReply = (practiceBoard?.run.ply ?? library.practice.active?.run?.ply) == ply + 2
    }

    private func resolve(_ id: UUID, check: Assessment?) {
        if retrying != nil {
            guard let check, practiceBoard?.run.requestID == id else { return }
            var accepted = false
            let saved = library.edit { accepted = $0.resolveRetry(id, check: check, library: library.gamesByID) }
            if !saved || !accepted { error = "Couldn’t verify this move." }
            return
        }
        guard library.practice.active?.run?.requestID == id else { return }
        var recorded = false
        let saved = library.edit {
            recorded = $0.resolvePuzzle(id, check: check, library: library.gamesByID, analyses: library.analyses)
        }
        if !saved || !recorded { error = "Couldn’t save this check. Try again." }
    }
}

struct PracticeReveal<Actions: View>: View {
    let show: () -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 14) {
            Button("Show solution", action: show).buttonStyle(DeskButton())
                .practiceKey("v", action: show).help("Show solution (V)")
            PracticeMore(actions: actions)
        }
    }
}

struct PuzzleScore: View {
    let stats: PuzzleStats

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                if let accuracy = stats.accuracy {
                    Text("\(accuracy)% correct").font(.system(size: 16, weight: .semibold))
                }
                if let average = stats.averageSeconds {
                    Text("\(average)s average").foregroundStyle(.secondary)
                }
            }
            Text("\(stats.solved) solved  ·  \(stats.missed) missed  ·  \(stats.ungraded) ungraded")
            if !stats.recurring.isEmpty {
                Text("Repeat misses by move type").font(.headline)
                Text(stats.recurring.joined(separator: "    "))
            }
        }.monospacedDigit()
    }
}

struct HintButton: View {
    let scored: Bool
    let action: (() -> Void)?

    var body: some View {
        let title = scored ? "Hint · counts as a miss" : "Hint"
        if let action {
            Button(title, systemImage: "lightbulb", action: action)
                .practiceKey("h", action: action).help("Highlight only the piece to move (H)")
        } else {
            // Keep Skip and draw claims stationary while the Lab verifies a move.
            Button(title, systemImage: "lightbulb") {}.hidden().accessibilityHidden(true)
        }
    }
}
