import SwiftUI
import TrainerCore

extension Library {
    var practicePositionAnswered: Bool {
        guard let set = practice.active, !practiceCheckPending else { return false }
        if let retry = set.retry { return retry.outcome != nil }
        return practice.answer != nil || set.thinking?.answer != nil
    }

    var practiceSetAnswered: Bool {
        guard let set = practice.active, practice.daily == nil else { return false }
        if set.current == nil { return !set.needsMore }
        return !set.unlimited && !set.ongoingPuzzles && set.cursor + 1 == set.items.count && practicePositionAnswered
    }
}

struct SessionView: View {
    let library: Library
    let session: PracticeSet
    var mixNext: (() -> Void)? = nil
    let close: () -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var enabled
    @Environment(OnlinePlay.self) private var online: OnlinePlay?
    @Environment(\.analysisHold) private var hold
    @Environment(\.puzzleRecall) private var recall
    private var uptime: TimeInterval { recall?.uptime() ?? ProcessInfo.processInfo.systemUptime }
    @State private var started: TimeInterval?
    @State private var reference = ReferenceShelf()
    @State private var matching = false
    @State private var refillFailed = false
    @State private var confirming = false
    @State private var flash: PracticeFlash?
    @State private var forecasting = false
    @State private var upcoming: SkillPuzzlePreview?
    @State private var waitingForNext: UUID?

    private var previewRequest: PracticeSnapshot? {
        guard session.ongoingPuzzles, mixNext == nil, phase == .active, enabled,
              online?.locked != true, hold == nil || hold == .unknown, !library.practiceCheckPending else { return nil }
        return library.nextSkillPuzzleRequest
    }

    private func checkpoint(advance: Bool = false) -> Bool {
        let now = uptime
        let seconds = started.map { max(0, now - $0) } ?? 0
        if advance {
            guard library.advancePractice(seconds: seconds, prepared: upcoming) else { return false }
        } else if seconds > 0 && session.minutes > 0 && session.current != nil {
            guard library.edit({ $0.addTime(seconds) }) else { return false }
        }
        started = advance && phase == .active ? now : nil
        return true
    }

    private func next() {
        if previewRequest != nil, upcoming == nil, let answer = library.practice.answer {
            waitingForNext = answer.id
            return
        }
        advance()
    }

    private func advance() {
        let answerID = library.practice.answer?.id
        let previous = PreviousPuzzle(personal: library)
        if let mixNext { mixNext() }
        else if !checkpoint(advance: true) { return }
        if let previous, library.practice.answer?.id != answerID { recall?.previous = previous }
    }

    private func takeBack() {
        guard let answer = library.practice.answer, answer.id == session.submitted,
              library.practice.active?.retry == session.retry else { return }
        // If a save fails, leave the ordinary manual retry actions available.
        flash = nil
        library.edit { $0.retryNow(answer.id, library: library.gamesByID, automatic: true) }
    }

    private func requestFinish() {
        if library.practiceSetAnswered { finish() }
        else { confirming = true }
    }

    private func finish() {
        guard library.practice.daily == nil, !library.practiceCheckPending else { return }
        if mixNext != nil {
            close()
        } else if session.ongoingPuzzles {
            library.edit { $0.finishSkillPuzzles() }
        } else if session.unlimited && session.current != nil && session.run == nil {
            library.edit { $0.finishUnlimited() }
        } else {
            let seconds = started.map { max(0, uptime - $0) } ?? 0
            if library.finishPracticeSet(seconds: seconds) { close() }
        }
    }

    var body: some View {
        Group {
            if matching {
                ReferencePuzzles(sources: reference.sources, source: nil, rows: [],
                                 fromGame: false, startFocused: true) { matching = false }
            } else if let exercise = session.current, let decision = Decision(exercise, library: library.gamesByID) {
                Group {
                    if let prompt = library.practice.confidencePrompt {
                        ConfidenceView(library: library, prompt: prompt, root: decision.position,
                                       inspectorWidth: TrainingInspector.practice, close: close)
                            .onAppear { forecasting = true }
                    } else if session.mixed != nil, session.submitted == nil,
                       !library.practice.mixedAvailable(exercise, games: library.gamesByID, analyses: library.analyses) {
                        ProgressView("Updating session…").task(id: exercise) {
                            if library.practice.daily != nil { next() }
                            else { library.edit { $0.skipUnavailableMixed(exercise) } }
                        }
                    } else if let answer = library.practice.answer,
                              let run = session.retry?.run ?? (flash?.mark == .miss ? answer.puzzle?.run : nil) {
                        PuzzlePlayer(library: library, exercise: exercise, decision: decision, run: run,
                                     retrying: session.retry == nil ? nil : answer.id, next: next,
                                     flash: flash, takeBack: takeBack)
                    } else if library.practice.usesPuzzle(exercise), library.practice.answer == nil,
                              session.pair != nil || exercise.isPunishment || session.puzzleSet != nil || session.run != nil ||
                                library.practice.plan(for: exercise, library: library.gamesByID, analyses: library.analyses) != nil {
                        if let plan = library.practice.plan(for: exercise, library: library.gamesByID, analyses: library.analyses),
                           session.run == nil || session.run?.line == plan.line,
                           session.combinationsOnly != true || plan.line.count > 1 {
                            PuzzlePlayer(library: library, exercise: exercise, decision: decision,
                                         run: session.run ?? PuzzleRun(plan: plan), next: next,
                                         awaitingReply: forecasting && session.run?.ply == 2)
                        } else {
                            ProgressView("Updating set…").task(id: exercise) {
                                if library.practice.daily != nil { next() }
                                else { library.edit { $0.skipUnavailablePuzzle(exercise) } }
                            }
                        }
                    } else {
                        DecisionView(library: library, decision: decision, exercise: exercise, answer: library.practice.answer, next: next,
                                     decisionSeconds: { started.map { max(0, uptime - $0) } ?? 0 },
                                     flash: flash, takeBack: takeBack)
                    }
                }
                .disabled(waitingForNext != nil)
                .id(exercise)
                .navigationTitle(mixNext != nil ? "Practice" : session.ongoingPuzzles ? "Practice   ·   Puzzle \(session.cursor + 1)" :
                    session.unlimited ? "Practice   ·   Decision \(session.reviewed + 1)" :
                    "Practice   ·   \(session.cursor + 1) of \(session.items.count)")
                .toolbar {
                    if library.practice.daily == nil && mixNext != nil {
                        MixFinish(disabled: library.practiceCheckPending, finish: requestFinish)
                    } else if library.practice.daily == nil {
                        TrainingToolbar(
                            canFinish: !library.practiceCheckPending,
                            complete: library.practiceSetAnswered,
                            finish: requestFinish,
                            togglePause: { if checkpoint() { close() } }
                        )
                    }
                }
            } else if let mixNext {
                ProgressView("Choosing a position…").task { mixNext() }
            } else if session.needsMore {
                if refillFailed {
                    VStack {
                        Button("Try again") { refillFailed = false }
                        Button("Pause", action: close)
                    }
                } else {
                    ProgressView("Choosing positions…")
                        .task {
                            let loaded = session.ongoingPuzzles
                            ? await library.continueSkillPuzzles() : await library.continueUnlimited()
                            if !loaded && !Task.isCancelled { refillFailed = true }
                        }
                        .toolbar {
                            ToolbarItem {
                                Button("Pause", systemImage: "pause", action: close).keyboardShortcut("p", modifiers: .command)
                            }
                        }
                }
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    Text(session.current == nil ? "Session complete" : "Position unavailable")
                        .font(.displayTitle)
                    if let id = session.mixed {
                        MixedSummary(attempts: library.practice.attempts.filter { $0.mixed?.set == id &&
                            !library.practice.mixedDisputed($0.exercise) && !library.isDisputed($0.exercise) })
                    } else if let set = session.puzzleSet {
                        let stats = PuzzleStats(library.practice.attempts, set: set)
                        Text(session.retryOf == nil ? "First attempts" : "Retry round").font(.headline)
                        PuzzleScore(stats: stats)
                        if let first = session.retryOf {
                            Text("Original results").font(.headline)
                            PuzzleScore(stats: PuzzleStats(library.practice.attempts, set: first))
                        }
                        if stats.missed > 0 {
                            Button("Retry misses") {
                                library.edit { $0.retryMisses(library: library.gamesByID, analyses: library.analyses) }
                            }
                            Text("Retries keep the original score and review dates.").foregroundStyle(.secondary)
                        }
                    } else if session.unlimited {
                        Text("\(Desk.count(session.reviewed, "decision")) reviewed. Early reviews and repeats left your scores and review dates unchanged.")
                    } else {
                        Text("\(Desk.count(session.cursor, "decision")) reviewed. You can revisit your moves in Progress.")
                    }
                    HStack {
                        if library.practiceSetAnswered {
                            Button("Done", action: finish).keyboardShortcut(.defaultAction).buttonStyle(DeskButton(primary: true))
                        } else {
                            FinishSessionButton(finish: requestFinish)
                        }
                        if session.minutes > 0 && session.current == nil {
                            TodayFollowUp(library: library, session: session, matching: $matching,
                                          hasReferences: !reference.sources.isEmpty)
                        }
                    }
                    .onAppear {
                        if session.minutes > 0 && session.current == nil { reference.load() }
                    }
                }
                .deskPanel(28).frame(maxWidth: 480).padding(24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Desk.base)
        .task(id: previewRequest, priority: .utility) {
            guard !Task.isCancelled else { return }
            upcoming = nil
            // If a write cancelled the draw after Next was pressed, let
            // the normal refill finish it instead of waiting through another scan.
            if waitingForNext == nil, previewRequest != nil {
                let preview = await library.prepareNextSkillPuzzle()
                guard !Task.isCancelled else { return }
                upcoming = preview
            }
            if let id = waitingForNext {
                waitingForNext = nil
                if phase == .active, enabled, online?.locked != true,
                   library.practice.answer?.id == id, !library.practiceCheckPending { advance() }
            }
        }
        .confirmSessionEnd(isPresented: $confirming, finish: finish)
        .analysisHost("Back to practice", enabled: library.practice.daily == nil)
        .onChange(of: PersonalVerdict(library.practice)) { old, new in
            flash = new?.newMark(after: old).map { PracticeFlash(mark: $0) }
        }
        .onChange(of: phase, initial: true) { _, value in
            if value == .active && library.practice.confidencePrompt == nil { started = uptime }
            else if started != nil { _ = checkpoint() }
        }
        .onChange(of: library.practice.confidencePrompt?.id) { _, id in
            if id != nil { _ = checkpoint() }
            else {
                forecasting = false
                if phase == .active { started = uptime }
            }
        }
    }
}

/// Share the opening across one-move decisions and multi-turn puzzles.
/// The display event is recorded when the playable position first appears.
@MainActor
struct DecisionOpening: DynamicProperty {
    @State private var intro = PuzzleLeadIn()
    @AppStorage("replaySpeed") private var speed = ReplaySpeed.normal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var active: Bool { intro.active }
    var settlingDelay: Duration { reduceMotion ? .zero : speed.settlingDelay }

    func before(_ decision: Decision, in library: Library) -> Bool {
        intro.showsPrevious(enabled: decision.previous != nil && library.practice.awaitingFirstDisplay,
                            speed: speed, reduceMotion: reduceMotion)
    }

    func start(_ decision: Decision, in library: Library) async {
        guard active else { return }
        await intro.start(from: decision.previous, move: decision.previousMove, to: decision.position,
                          enabled: library.practice.awaitingFirstDisplay, speed: speed, reduceMotion: reduceMotion)
    }
}

struct DecisionView: View {
    let library: Library
    let decision: Decision
    let exercise: Exercise
    let answer: Attempt?
    var next: () -> Void = {}
    var history = false
    var decisionSeconds: () -> Double = { 0 }
    var flash: PracticeFlash?
    var takeBack: () -> Void = {}
    @Environment(LocalEngine.self) private var engine

    @Environment(\.blindMix) private var blindMix
    @Environment(\.linkedAnalysis) private var destination
    @Environment(\.trainingBoard) private var trainingBoard
    @State private var turnID = UUID()
    var opening = DecisionOpening()
    @Environment(\.decisionClock) private var clock
    @Environment(\.puzzleRecall) private var recall
    private var uptime: TimeInterval { recall?.uptime() ?? ProcessInfo.processInfo.systemUptime }
    @State private var readyAt: TimeInterval?
    @State private var failedReply = false
    @State private var hintUnavailable = false
    @State private var solutionRevealed = false
    @State private var tactic: (answer: UUID, lesson: RevealedTactic)?

    private var confirmedTactic: RevealedTactic? {
        guard let answer, let tactic, answer.id == tactic.answer, answer.exercise == exercise,
              answer.score == .miss, answer.puzzle == nil || step < 2, !library.isDisputed(exercise),
              answer.mixed == nil || !library.practice.mixedDisputed(exercise) else { return nil }
        return tactic.lesson
    }

    private nonisolated static func lesson(_ answer: Attempt, _ decision: Decision,
                                           _ analyses: [String: GameAnalysis]) async -> RevealedTactic? {
        PracticeLesson.tactic(for: answer, decision: decision, analyses: analyses)
    }

    @State private var playback: UUID?
    @State private var expanded = false
    @State private var rewind = PuzzleRewind()
    @State private var analysisError: String?
    @State private var retry = 0
    @State private var line: [String]?
    @State private var step = 1
    @State private var returning = false
    @State private var displayedAnswer: UUID?
    @State private var comparisonFrom: Int?
    @State private var whyNot: WhyNotQuestion?

    private var position: Position { decision.position }
    private var unscored: Bool { !history && library.practice.active?.unscored == true }
    private var threatAccess: ThreatAccess {
        guard let answer, answer.exercise == exercise, !history || answer.uci != nil else { return .hidden }
        return history || library.lab.current != nil ? .review : .feedback
    }

    var body: some View {
        // Display the submitted position on the first frame, before onChange
        // initializes replay controls for a new answer.
        let replay = answer.map { answer in
            displayedAnswer == answer.id
                ? Replay(position: position, line: line ?? answer.moves, step: step, limit: 255,
                         comparisonFrom: comparisonFrom)
                : Replay(position: position, line: answer.moves, step: answer.moves.count)
        }
        let before = !history && answer == nil && opening.before(decision, in: library)
        let solved = answer?.assessment?.stable == true && answer?.assessment?.grade == .sound && answer?.hint == nil
        let revealed = displayedAnswer == answer?.id && solutionRevealed
        let settled = history || solved || revealed || answer.map(showsSampleExample) == true
        let replyTree = solved && playback == nil && destination != nil && destination?.wrappedValue == nil
            ? replay.flatMap { frame in answer.flatMap { try? analysis($0, at: frame.current) } } : nil
        let rewound = before || rewind.previous
        // A delayed grade can arrive after the player has stepped back. Only
        // hold the prompt when the submitted move and its timer are on screen.
        let boardFlash: PracticeFlash? = if let answer, let replay, playback == nil,
                                           replay.current == answer.moves.count,
                                           (line ?? answer.moves).starts(with: answer.moves) {
            flash
        } else { nil }
        let takingBack = boardFlash?.mark == .miss
        let visible = replay?.position ?? (rewound ? decision.previous ?? position : position)
        let answering = answer == nil && !opening.active && !rewind.locked
        let action: ((Move) -> Void)? = answering ? { submit($0) } : nil
        let connection = engine.interactiveSession
        let checking = answer?.uci != nil && answer?.assessment == nil && answer?.puzzle == nil &&
            analysisError == nil && (connection != nil || position.smallEnding)
        let physical = TrainingTurn(id: turnID.uuidString, position: visible,
                                    phase: answering ? .answer : answer == nil ? .leadIn : checking ? .checking : .feedback,
                                    previous: answering ? decision.previous : nil,
                                    lastMove: answering ? decision.previousMove : nil, play: action)
        TrainingLayout(inspectorWidth: TrainingInspector.practice, practice: !history, physical: history ? nil : physical) {
            board(visible: visible, replay: replay, before: rewound, replyTree: replyTree, answerMove: action, boardFlash: boardFlash)
        } inspector: {
            VStack(alignment: .leading, spacing: 14) {
                if history {
                    WorkspaceBackButton(wide: true) { next() }
                }
                if unscored {
                    Text("UNSCORED REVIEW").font(Desk.caption).foregroundStyle(Desk.accent)
                }
                if let answer, let replay, !takingBack {
                    let missed = !history && answer.score == .miss
                    if missed && !revealed {
                        if answer.hint != nil {
                            Text(unscored ? "Hint used" : "Hint used · Missed").font(.title2.bold())
                        } else if let san = position.replay(answer.moves)?.last?.san {
                            PuzzleVerdict(feedback: .miss(answer.assessment?.puzzleFeedback), san: san)
                        }
                        Text("Retries are unscored.")
                            .font(.callout).foregroundStyle(Desk.muted)
                        replay.controls($step, playback: $playback)
                        PuzzleMissActions(retry: { tryAgain(answer) }, show: { showSolution(answer) },
                                          nextTitle: lastItem ? "Done" : "Next", next: next) {
                            analysisLink(answer, at: replay.current)
                        }
                    } else {
                        let isSolution = (line ?? answer.moves) == answer.puzzle?.run.line
                        feedback(answer, replay: replay, solved: solved, canExplore: replyTree?.canPlay == true)
                        if !history, !unscored, let reason = library.personalPickReason() {
                            Text(reason).foregroundStyle(Desk.muted)
                        }
                        replay.controls($step, playback: $playback, onReplaySolution: isSolution ? {
                            library.displayedFeedback(answer.id, solution: true)
                        } : nil)
                        if let question = question(after: answer, at: replay.current) {
                            WhyNotButton {
                                playback = nil
                                whyNot = question.offeringCommon(in: library, for: exercise, excluding: [answer.moves.first])
                            }
                        }
                        ThreatControls()
                        if missed && !unscored {
                            Divider()
                            PracticeReflection(library: library, answer: answer)
                            if let id = exercise.gameID, let game = library.gamesByID[id] {
                                let due = library.practice.dueDate(exercise)?.formatted(date: .abbreviated, time: .omitted)
                                Text("From your game · \(game.date)" + (due.map { " · Due \($0)" } ?? ""))
                                    .font(.callout).foregroundStyle(Desk.muted)
                            }
                        }
                        if !history {
                            HStack(spacing: 8) {
                                if missed {
                                    Button("Try again") { tryAgain(answer) }.buttonStyle(DeskButton(wide: true))
                                        .practiceKey("r") { tryAgain(answer) }.help("Try again (R)")
                                }
                                advanceButton(answer)
                            }
                        }
                        HStack {
                            if !solved { analysisLink(answer, at: replay.current) }
                            Spacer()
                            Button("Details", systemImage: expanded ? "chevron.up" : "chevron.down") {
                                expanded.toggle()
                            }.buttonStyle(.plain).foregroundStyle(Desk.muted)
                            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                        }
                        if expanded { details(answer) }
                    }
                } else if opening.active && !takingBack {
                    Text("Opponent’s move").font(.headline)
                } else if rewind.locked {
                    Text("Opponent’s move").font(.headline)
                } else if blindMix {
                    MixPrompt(turn: position.turn, hint: requestHint, skip: next, scored: !unscored)
                    if hintUnavailable { Text("Couldn’t save the hint. Try again.") }
                } else {
                    DecisionPrompt(library: library, decision: decision, unscored: unscored,
                                   hint: requestHint)
                    if hintUnavailable {
                        Text("No verified hint is saved here. Your score is unchanged.").foregroundStyle(.secondary)
                    }
                }
                if !history, takingBack || (!opening.active && answer == nil) {
                    if decision.previous != nil, decision.previousMove != nil {
                        PuzzleMoveControls(rewind: rewind)
                    }
                    PreviousPuzzleButton(position: position)
                }
            }.buttonStyle(DeskButton()).disabled(takingBack)
        }
        .threatReview(visible, previous: replay?.previous ?? decision.previous, access: threatAccess, settled: settled)
        .whyNot($whyNot, physical: history ? nil : physical, threatAccess: threatAccess)
        .onChange(of: !opening.active && answer == nil, initial: true) { _, ready in clock?.setReady(ready) }
        .onDisappear { clock?.setReady(false) }
        .onChange(of: answer?.id, initial: true) { _, id in
            whyNot = nil
            displayedAnswer = id
            playback = nil
            expanded = false
            solutionRevealed = false
            line = nil
            comparisonFrom = nil
            if let answer {
                step = answer.moves.count
                library.displayedFeedback(answer.id)
                if history, answer.score != nil { library.revealedSolution(answer.exercise) }
            }
        }
        .task(id: answer?.score == .miss ? answer?.id : nil) {
            tactic = nil
            guard let answer, answer.score == .miss, answer.hint == nil, answer.pair == nil,
                  let lesson = await Self.lesson(answer, decision, library.analyses),
                  !Task.isCancelled else { return }
            tactic = (answer.id, lesson)
        }
        .onChange(of: answer?.assessment?.grade == nil ? nil : answer?.id, initial: true) { _, id in
            if let id, !history, !unscored { library.displayedSkillFeedback(id) }
        }
        .task {
            if readyAt == nil { readyAt = uptime }
            guard !history, answer == nil, opening.active else { return }
            await opening.start(decision, in: library)
            if !Task.isCancelled { readyAt = uptime }
        }
        .onChange(of: before, initial: true) { _, before in
            guard !before, !history, answer == nil else { return }
            let set = library.practice.active
            library.displayExercise(exercise, session: set?.mixed ?? set?.pair?.episode.id)
        }
        .alert("Couldn’t replay this position", isPresented: $failedReply) {
            Button("OK", role: .cancel) {}
        }
        .task(id: "\(answer?.id.uuidString ?? "")-\(connection?.uuidString ?? "")-\(retry)") {
            await checkAnswer(connection: connection)
        }
    }

    private func board(visible: Position, replay: Replay?, before: Bool, replyTree: AnalysisBoard?,
                       answerMove: ((Move) -> Void)?, boardFlash: PracticeFlash?) -> some View {
        let play: ((Move) -> Void)?
        if let replay, let answer, let replyTree, replyTree.canPlay {
            play = { explore($0, tree: replyTree, answer: answer, replay: replay) }
        } else {
            play = answerMove
        }
        // Keep the prompt mounted through feedback so a click slides once and a drag stays put.
        let highlight = replay == nil && !before ? decision.previousMove : replay?.highlight
        let ply = replay?.current ?? (before ? -1 : 0)
        return ChessBoard(position: returning ? position : visible, side: position.turn,
                          highlight: returning ? nil : highlight, replayPly: returning ? 0 : ply,
                          quality: history || solutionRevealed ? feedbackMark(ply) : nil,
                          lessonMoves: solutionRevealed && replay?.current == 0 && playback == nil &&
                              line == answer?.assessment?.bestLine ? confirmedTactic?.moves ?? [] : [],
                          inspectPieces: replay != nil, play: play)
            .environment(\.playingSolution, playback != nil)
            .practiceFlash(boardFlash) {
                // Slide back before the retry hands off to a new board in PuzzlePlayer.
                let delay = opening.settlingDelay
                if delay > .zero {
                    returning = true
                    defer { returning = false }
                    try await Task.sleep(for: delay)
                    try Task.checkCancellation()
                }
                takeBack()
            }
    }

    private func checkAnswer(connection: UUID?) async {
        guard !Task.isCancelled, connection == engine.interactiveSession,
              (!history || retry > 0), let answer, answer.assessment == nil,
              let uci = answer.uci, let move = position.parse(uci) else { return }
        analysisError = nil
        if let puzzle = answer.puzzle {
            guard retry > 0, engine.url != nil || puzzle.run.position(from: position)?.smallEnding == true else { return }
            do {
                let check: Assessment
                if let saved = decision.originalAnswer(for: puzzle.run, in: library.analyses) {
                    check = saved
                } else {
                    let personal = if case .game = answer.exercise { answer.pair == nil && answer.mixed == nil } else { false }
                    check = try await engine.checkPuzzle(puzzle.run, decision: decision, personal: personal)
                }
                guard !Task.isCancelled, connection == engine.interactiveSession else { return }
                let saved = library.edit {
                    $0.recordDeferredPuzzle(check, for: answer.id, library: library.gamesByID, analyses: library.analyses)
                }
                let updated = unscored ? library.practice.answer : library.practice.attempts.last(where: { $0.id == answer.id })
                if !saved || updated?.assessment == nil {
                    analysisError = "The saved puzzle has changed or is unavailable."
                }
            } catch {
                if !Task.isCancelled, connection == engine.interactiveSession { analysisError = error.localizedDescription }
            }
            return
        }
        let reviewing = answer.exercise.gameID != nil && answer.mixed == nil && answer.puzzleSet == nil
        let solution: Assessment?
        if reviewing {
            solution = decision.savedReview(in: library.analyses)
        } else if answer.puzzleSet != nil {
            solution = PersonalPuzzles.solution(for: answer.exercise, games: library.gamesByID, analyses: library.analyses,
                                                issuedIn: library.practice.active)
        } else {
            solution = nil
        }
        // A resumed answer from an earlier build may predate instant grading.
        if let match = decision.originalAnswer(move, in: library.analyses) ?? solution?.matchingSolution(move) {
            if !library.edit({ $0.record(match, for: answer.id, library: library.gamesByID, analyses: library.analyses) }) {
                analysisError = "The result could not be saved."
            }
            return
        }
        guard engine.url != nil || (reviewing && position.smallEnding) else { return }
        do {
            let assessment: Assessment
            if let proof = answer.mixed?.proof {
                assessment = try await engine.checkMixed(proof, decision: decision, move: move)
            } else if reviewing {
                assessment = try await engine.checkReview(solution, decision: decision, move: move)
            } else {
                assessment = try await engine.evaluate(position: position, initial: decision.initialFEN,
                                                       prefix: decision.prefix, move: move, puzzleSolution: solution?.best)
            }
            if !Task.isCancelled, connection == engine.interactiveSession {
                let saved = library.edit {
                    $0.record(assessment, for: answer.id, library: library.gamesByID, analyses: library.analyses,
                              disputed: library.isDisputed(answer.exercise))
                }
                if !saved { analysisError = "The result could not be saved." }
            }
        } catch {
            if !Task.isCancelled, connection == engine.interactiveSession { analysisError = error.localizedDescription }
        }
    }

    private func feedbackMark(_ index: Int) -> MoveQuality? {
        guard let answer, let result = answer.assessment, result.stable else { return nil }
        let moves = answer.moves
        guard index == moves.count, Array((line ?? moves).prefix(index)) == moves else { return nil }
        if let puzzle = answer.puzzle {
            if result.grade == .miss { return .mistake }
            return puzzle.run.pending == nil ? .best : .good
        }
        return result.quality
    }

    private func requestHint() {
        var accepted = false
        let saved = library.edit(context: trainingBoard?.interaction) {
            accepted = $0.requestHint(for: exercise, expectedPly: 0, library: library.gamesByID,
                                      analyses: library.analyses)
        }
        hintUnavailable = saved && !accepted
    }

    private func submit(_ move: Move) {
        guard !history, !opening.active, !rewind.locked, library.practice.active?.current == exercise else { return }
        // Count only playable time since the last active checkpoint.
        let standalone = min(decisionSeconds(), max(0, uptime - (readyAt ?? uptime)))
        let seconds = clock.map { (library.practice.daily?.playableSeconds ?? 0) + $0.delta }
            ?? trainingBoard?.decisionSeconds(fallback: standalone) ?? standalone
        library.edit(context: trainingBoard?.interaction) { practice in
            practice.submit(move, library: library.gamesByID, analyses: library.analyses, decisionSeconds: seconds)
        }
    }

    private func analysis(_ answer: Attempt, at ply: Int) throws -> AnalysisBoard {
        try AnalysisBoard(decision: decision, continuation: Array((line ?? answer.moves).prefix(ply)))
    }

    private func explore(_ move: Move, tree: AnalysisBoard, answer: Attempt, replay: Replay) {
        guard playback == nil, history || library.practice.answer?.id == answer.id else { return }
        do {
            try destination?.openAnalysis(tree, adding: move, from: replay.position, side: position.turn,
                                          library: library, gameID: exercise.gameID, threatAccess: threatAccess)
        } catch { failedReply = true }
    }

    private func analysisLink(_ attempt: Attempt, at ply: Int) -> some View {
        AnalysisLink(title: "Analyze from here", side: position.turn, library: library, gameID: exercise.gameID, style: .inline) {
            playback = nil
            return try analysis(attempt, at: ply)
        }
    }

    private func tryAgain(_ attempt: Attempt) {
        library.edit { $0.retryNow(attempt.id, library: library.gamesByID) }
    }

    private func showSolution(_ answer: Attempt) {
        solutionRevealed = true
        if confirmedTactic != nil, let moves = answer.assessment?.bestLine {
            show(moves)
            step = 0
            comparisonFrom = 0
        } else if let puzzle = answer.puzzle { playSolution(puzzle.run.line, from: puzzle.run.ply) }
        else if let hint = answer.hint { playSolution([hint]) }
        else if let moves = answer.assessment?.bestLine { playSolution(moves) }
    }

    private func question(after attempt: Attempt, at step: Int) -> WhyNotQuestion? {
        guard attempt.exercise == exercise, let root = try? decision.replayLine(),
              !library.isDisputed(exercise),
              attempt.mixed == nil || !library.practice.mixedDisputed(exercise) else { return nil }
        if let run = attempt.puzzle?.run {
            let onSolution = (line ?? attempt.moves) == run.line
            return .after(line: root, solution: run.line, ply: run.ply,
                          revealed: attempt.score == .sound || solutionRevealed || history || line == run.line,
                          replayStep: onSolution ? step : nil, solved: attempt.score == .sound)
        }
        let solution: [String]
        if let hint = attempt.hint {
            guard solutionRevealed || line == [hint] else { return nil }
            solution = [hint]
        } else if let assessment = attempt.assessment, assessment.stable, assessment.grade != nil {
            solution = assessment.bestLine
        } else if showsSampleExample(attempt) {
            solution = [decision.example.uci]
        } else if let visible = line, let first = visible.first,
                  first == (attempt.mixed?.proof.best ?? decision.savedReview(in: library.analyses)?.best) {
            solution = visible
        } else { return nil }
        return .after(line: root, solution: solution, ply: 0, revealed: true)
    }

    private func alternative(for attempt: Attempt, result: Assessment) -> (san: String, ply: Int)? {
        if attempt.mixed != nil, library.isDisputed(exercise) || library.practice.mixedDisputed(exercise) { return nil }
        let ply = attempt.puzzle?.run.ply ?? 0
        guard attempt.moves.indices.contains(ply), result.bestLine.indices.contains(ply),
              result.bestLine[ply] != attempt.moves[ply],
              result.bestLine.prefix(ply).elementsEqual(attempt.moves.prefix(ply)),
              let frames = position.replay(result.bestLine), frames.indices.contains(ply) else { return nil }
        return (frames[ply].san, ply)
    }

    private func showsSampleExample(_ attempt: Attempt) -> Bool {
        guard case .sample = exercise, attempt.hint == nil, attempt.assessment == nil else { return false }
        return analysisError != nil || !waitingForAnalysis(attempt)
    }

    private func waitingForAnalysis(_ attempt: Attempt) -> Bool {
        engine.url != nil && ((!history && attempt.puzzle == nil) || retry > 0)
    }

    @ViewBuilder private func feedback(_ attempt: Attempt, replay: Replay, solved: Bool, canExplore: Bool) -> some View {
        if let prior = library.practice.previousForecast(for: attempt.id) {
            Text("Earlier miss · \(prior)% confident").font(.callout).foregroundStyle(Desk.muted)
        }
        if let task = attempt.pair {
            Text((exercise.isPunishment ? "Punishment" : "Prevention") + (task.guided ? " · Guided, unscored" : ""))
                .font(.headline)
                .onAppear {
                    if task.feedback == nil { library.edit { $0.sawPairFeedback(attempt.id) } }
                }
        }
        if attempt.hint == nil && attempt.assessment == nil {
            Text("Your move · \(attempt.san)").font(.headline)
        }
        if attempt.puzzle == nil, let uci = attempt.uci, let submitted = position.parse(uci) {
            let next = position.playing(submitted)
            if next.legalMoves.isEmpty {
                Text(next.inCheck ? "Checkmate" : "Stalemate").font(.system(size: 16, weight: .semibold))
            }
        }
        if let hint = attempt.hint {
            Text(attempt.pair?.guided == true || unscored ? "Hint used" : "Missed · Hint used").font(.title2.bold())
            if attempt.puzzle == nil {
                Button("Show solution") { playSolution([hint]) }.buttonStyle(DeskButton(wide: true))
            }
        } else if let result = attempt.assessment {
            HStack(alignment: .firstTextBaseline) {
                Text(confirmedTactic?.title ?? result.practiceTitle).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let san = position.replay(attempt.moves)?.last?.san {
                    Text(confirmedTactic == nil ? san : "You played \(san)").font(.headline).foregroundStyle(Desk.accent)
                        .accessibilityLabel("Your move \(san)")
                }
            }
            if result.stable, result.grade != nil {
                let run = attempt.puzzle?.run
                let visible = line ?? attempt.moves
                let solution = visible == result.bestLine || visible == run?.line
                let frame = solution ? replay.current : min(replay.current, run?.ply ?? 0)
                if line == nil || solution || line == result.playedLine || line == attempt.moves,
                   let ply = PracticeLesson.turn(in: run?.line, step: frame, revealed: true) {
                    PracticeIdea(library: library, decision: decision, answer: attempt,
                                 fallback: solution ? confirmedTactic?.explanation ?? result.practiceDetail : result.practiceDetail,
                                 ply: ply, showingSolution: solution)
                }
            } else if !library.isDisputed(exercise), !library.practice.mixedDisputed(exercise) {
                Text(result.practiceDetail)
            }
            let alternative = alternative(for: attempt, result: result)
            if let alternative {
                CompareMoves(move: alternative.san) {
                    playSolution(result.bestLine, from: alternative.ply)
                    comparisonFrom = alternative.ply
                } yourLine: {
                    show(result.playedLine)
                    comparisonFrom = alternative.ply
                    step = attempt.moves.count
                }
            }
            if solved {
                analysisLink(attempt, at: replay.current).disabled(playback != nil)
                if canExplore {
                    Text("Or play a move on the board to analyze it.").font(.callout).foregroundStyle(Desk.muted)
                }
            }
            if alternative == nil, attempt.puzzle == nil,
               attempt.mixed?.proof.examples.contains(where: { $0.playedLine == result.playedLine }) != true {
                Button("Your line") { show(result.playedLine) }.buttonStyle(DeskButton(wide: true))
            }
            let exact = attempt.pair?.episode.exact == true || attempt.mixed?.proof.exact == true || result.exactReview == true
            let checker = result.puzzleEngine.map { "Your move · \($0) estimate" } ?? "Stockfish estimate"
            Text(exact ? "Exact · Local tables" : checker)
                .font(.caption).foregroundStyle(.secondary)
                .onAppear {
                    guard !history, !unscored, attempt.pair?.guided != true, result.stable, case let .game(id, ply) = attempt.exercise,
                          let item = library.gamesByID[id], item.synced,
                          let material = library.analyses[id]?.results[ply]?.assessment.material, material.current, material.resolved,
                          !library.practice.hasBaseline(MaterialPool(item)) else { return }
                    library.edit { $0.sawFeedback(attempt.id, games: library.games, analyses: library.analyses) }
                }
        } else if let analysisError {
            if case .sample = exercise { sampleExample(attempt) }
            Text(analysisError).foregroundStyle(.secondary)
            Button("Retry analysis") { retry += 1 }
        } else if waitingForAnalysis(attempt) {
            MoveCheckProgress()
        } else {
            if case .sample = exercise { sampleExample(attempt) }
            Text(unscored ? "Move unchecked." : "Move recorded without a grade.")
                .font(.callout).foregroundStyle(Desk.muted)
            if engine.url != nil || attempt.puzzle?.run.position(from: position)?.smallEnding == true {
                Button(unscored ? "Check move" : "Check saved move") { retry += 1 }
            } else {
                AnalysisSettingsLink { Text("Connect Stockfish to check it") }
            }
        }
        if let puzzle = attempt.puzzle {
            let visible = line ?? attempt.moves
            // The saved puzzle text can name a later move and the original
            // game's reply. An unchecked attempt isn't a solution reveal.
            if attempt.assessment == nil, line == puzzle.run.line,
               !library.isDisputed(exercise), !library.practice.mixedDisputed(exercise),
               let ply = PracticeLesson.turn(in: visible, step: replay.current, revealed: solutionRevealed),
               let idea = PracticeLesson.line(from: position, moves: visible, at: ply) {
                ExplanationText(idea, at: position, lines: [visible]).fixedSize(horizontal: false, vertical: true)
            }
            let played = attempt.assessment?.playedLine ?? attempt.moves
            let canShowPlayed = !attempt.moves.isEmpty && attempt.moves != puzzle.run.line && visible != played
            if (puzzle.run.pending == nil || attempt.assessment == nil || attempt.hint != nil) &&
                (canShowPlayed || visible != puzzle.run.line) {
                HStack(spacing: 8) {
                    if canShowPlayed {
                        Button("Your line") {
                            show(played)
                            step = attempt.moves.count
                        }
                    }
                    if visible != puzzle.run.line {
                        Button("Replay solution") { playSolution(puzzle.run.line) }
                    }
                }.buttonStyle(DeskButton(wide: true))
            }
        } else if attempt.assessment == nil && attempt.hint == nil {
            if let mixed = attempt.mixed {
                if !library.isDisputed(exercise), !library.practice.mixedDisputed(exercise),
                   let best = mixed.proof.choices.first?.bestLine {
                    Button("Show solution") { playSolution(best) }.buttonStyle(DeskButton(wide: true))
                }
            } else if let saved = decision.savedReview(in: library.analyses) {
                Button("Show solution") { playSolution(saved.bestLine) }.buttonStyle(DeskButton(wide: true))
            }
        }
        if !history && unscored {
            Text("Your score and review date stay the same.").font(.callout).foregroundStyle(.secondary)
        } else if !history && attempt.hint == nil && attempt.puzzleSet == nil && engine.url != nil && attempt.assessment == nil && analysisError == nil {
            Text("Advancing stops this check. You can retry it in Progress.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The sample illustrates one choice. Matching it never awards credit.
    @ViewBuilder private func sampleExample(_ attempt: Attempt) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("One example").font(.headline)
            Text(decision.note).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { library.displayedFeedback(attempt.id, solution: true) }
        if attempt.uci != decision.example.uci {
            CompareMoves(move: position.san(decision.example)) {
                playSolution([decision.example.uci])
            } yourLine: {
                show(attempt.moves)
            }
        }
    }

    @ViewBuilder private func details(_ attempt: Attempt) -> some View {
        if let puzzle = attempt.puzzle {
            Text("\(puzzle.difficulty)  ·  \(Int(puzzle.run.seconds.rounded()))s\(puzzle.retry ? "  ·  Retry" : "")")
                .font(Desk.caption).foregroundStyle(Desk.muted)
        }
        if let summary = library.firstMoveSummary(attempt.id) {
            Text(summary).font(.callout).foregroundStyle(.secondary)
        }
        if let mixed = attempt.mixed, !library.isDisputed(exercise) {
            let flagged = library.practice.mixedDisputed(exercise)
            MixedFeedback(proof: mixed.proof, board: position, show: show)
            Button(flagged ? "Restore to mixed practice" : "Flag this position", systemImage: flagged ? "flag.fill" : "flag") {
                library.edit { $0.toggleMixedDispute(exercise) }
            }.buttonStyle(QuietButton())
            if flagged {
                Text("Excluded from mixed practice and first attempts. Your original game analysis stays intact.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        Divider()
        if let task = attempt.pair {
            EpisodeButton(library: library, episode: task.episode, attempt: attempt)
        }
        if !exercise.isPunishment {
            let label = exercise.gameID == nil ? "Example" : "In the game"
            Button("\(label)   \(position.san(decision.example))") { show([decision.example.uci]) }
        }
        if line != nil && attempt.assessment == nil && attempt.puzzle == nil && attempt.hint == nil {
            Button("Show my move") { show(attempt.moves) }
        }
        if !library.isDisputed(exercise), !library.practice.mixedDisputed(exercise) {
            Text(decision.note)
        }
        if attempt.puzzleSet != nil || attempt.puzzle != nil, case let .game(id, ply) = exercise,
           let job = library.analyses[id], !job.disputed(ply), let result = job.results[ply]?.assessment,
           result.witness != nil, let best = position.parse(result.best) {
            Text("Game analysis").font(.headline)
            ForEach(result.tacticalNotes(for: decision), id: \.self) { Text($0).font(.callout) }
            Button("Full engine line · \(position.san(best))") { show(result.bestLine) }
            if job.grade(at: ply) == .miss {
                Button("Why the original move fell short") { show(result.playedLine) }
            }
        }
        if case let .game(id, ply) = exercise, let job = library.analyses[id],
           !job.disputed(ply), let review = job.results[ply]?.assessment.material, review.current,
           let example = review.example {
            Text("In the original game · " + review.targetDescription(in: position))
                .font(.headline)
            Text(review.reason).font(.callout)
            if attempt.puzzleSet == nil {
                Button("Example capture") { show(example.neglect); step = 2 }
                Button("Example defense") { show(example.defense) }
            }
        }
        Text(decision.source).font(.callout).foregroundStyle(.secondary)
        if !unscored && attempt.pair?.guided != true { ReviewMenu(library: library, exercise: exercise) }
        if history {
            if let reason = attempt.reflection { Text("Your reflection · \(reason)") }
        } else if !unscored && attempt.score != .miss {
            Divider()
            PracticeReflection(library: library, answer: attempt)
        }
    }

    private func advanceButton(_ attempt: Attempt) -> some View {
        let title = blindMix ? "Next" : lastItem ? "Done" : (attempt.puzzleSet == nil ? "Next decision" : "Next puzzle")
        return Button(title, action: next)
            .practiceKey("n", action: next).help("\(title) (N)")
            .disabled(attempt.puzzleSet != nil && attempt.puzzle == nil && engine.url != nil && attempt.assessment == nil && analysisError == nil)
            .buttonStyle(DeskButton(primary: true, wide: true)).keyboardShortcut(.defaultAction)
    }

    private var lastItem: Bool { !blindMix && library.practiceSetAnswered }

    private func playSolution(_ moves: [String], from ply: Int = 0) {
        solutionRevealed = true
        show(moves)
        step = ply
        playback = UUID()
    }

    private func show(_ moves: [String]) {
        playback = nil
        if let answer { library.displayedFeedback(answer.id, solution: true) }
        line = moves
        comparisonFrom = nil
        step = 1
    }
}

struct Replay {
    let position: Position
    let previous: Position?
    let highlight: Move?
    let nextMove: Move?
    private let line: [String]
    var visibleMoves: [String] { Array(line.prefix(current)) }
    let current: Int
    let count: Int
    let label: String
    let pause: ComparisonReplay?
    let previewEnd: Int
    let opponentComparison: Bool

    func playbackEnd(from step: Int) -> Int {
        step < previewEnd ? previewEnd : count
    }

    init(position: Position, line: [String], step: Int, limit: Int = 12, comparisonFrom: Int? = nil) {
        let steps = position.replayForDisplay(Array(line.prefix(limit)))
        opponentComparison = comparisonFrom.map { !$0.isMultiple(of: 2) } ?? false
        pause = comparisonFrom.flatMap { start in
            guard steps.count == line.count else { return nil }
            return ComparisonReplay(position: position, line: line, from: start)
        }
        // Keep the old preview length for long, inconclusive comparisons.
        // Manual navigation and Play rest can always reach the saved tail.
        if let pause { previewEnd = pause.stop }
        else if let comparisonFrom, steps.indices.contains(comparisonFrom), steps.last?.san.hasSuffix("#") != true {
            previewEnd = min(steps.count, comparisonFrom + 12)
        } else { previewEnd = steps.count }
        let index = min(max(step, 0), steps.count)
        let frame = index == 0 ? nil : steps[index - 1]
        self.line = line
        nextMove = index < steps.count ? steps[index].move : nil
        self.position = frame?.position ?? position
        previous = index > 1 ? steps[index - 2].position : (index == 1 ? position : nil)
        highlight = frame?.move
        current = index
        count = steps.count
        label = frame.map { steps.count == 1 ? $0.san : "\(index) / \(steps.count)   ·   \($0.san)" } ?? "Decision"
    }

    @MainActor func controls(_ step: Binding<Int>, playback: Binding<UUID?>? = nil,
                             onReplaySolution: (() -> Void)? = nil) -> some View {
        ReplayControls(replay: self, step: step, playback: playback, onReplaySolution: onReplaySolution)
    }
}

struct LineBoard: View {
    let replay: Replay
    let side: BoardPerspective
    @Binding var step: Int

    var body: some View {
        VStack {
            ChessBoard(position: replay.position, side: side, highlight: replay.highlight, replayPly: replay.current, inspectPieces: true)
            replay.controls($step)
        }
    }
}

extension LineBoard {
    init(position: Position, side: BoardPerspective, line: [String], step: Binding<Int>) {
        self.init(replay: Replay(position: position, line: line, step: step.wrappedValue), side: side, step: step)
    }
}

struct HistoryView: View {
    let library: Library
    @State private var selected: Attempt?
    @State private var showingMix = false
    @State private var showingThinking = false

    private func submittedMove(_ attempt: Attempt) -> String {
        // The stored SAN is always the first move, even in a long combination.
        guard let run = attempt.puzzle?.run, run.ply > 0, run.pending != nil else { return attempt.san }
        let turn = "Move \(run.ply / 2 + 1)"
        guard let root = Decision(attempt.exercise, library: library.gamesByID)?.position,
              let san = root.replay(attempt.moves)?.last?.san else { return turn }
        return "\(turn) · \(san)"
    }

    private func summary(_ attempt: Attempt) -> String {
        if attempt.pair?.guided == true { return "Guided" }
        if attempt.hint != nil { return "Missed · Hint used" }
        guard let result = attempt.assessment else { return "Ungraded" }
        if result.grade == nil, result.practiceFeedback == .stillWinning { return "Still winning · Ungraded" }
        return result.practiceTitle
    }

    var body: some View {
        let attempts = library.practice.attempts
        VStack(alignment: .leading, spacing: 14) {
            if !attempts.isEmpty || !library.practice.thoughts.isEmpty {
                HStack {
                    Text("Practice history").font(.displayTitle)
                    Spacer()
                    if !library.practice.thoughts.isEmpty {
                        Button("Thinking history", systemImage: "clock.arrow.circlepath") { showingThinking = true }
                            .buttonStyle(DeskButton())
                            .workspaceDestination(isPresented: $showingThinking) { ThinkingHistory(library: library) }
                    }
                    if attempts.contains(where: { $0.mixed != nil }) {
                        Button("Mixed results", systemImage: "chart.bar") { showingMix = true }
                            .buttonStyle(DeskButton())
                    }
                }
            }
            if !attempts.isEmpty {
                Text("For decisions in later games, see Reports → … → Transfer · Experimental.")
                    .foregroundStyle(.secondary)
            }
            if attempts.contains(where: { $0.puzzleSet != nil }) {
                Text("Puzzle sets · first attempts").font(.headline)
                PuzzleScore(stats: PuzzleStats(attempts))
            }
            if attempts.isEmpty && !library.practice.thoughts.isEmpty {
                EmptyPane("Guided decisions saved", systemImage: "hourglass",
                    description: Text("Open Thinking history to revisit them. Daily practice and puzzles appear here."))
            } else if attempts.isEmpty {
                EmptyPane("No moves recorded yet", systemImage: "clock",
                    description: Text("Start a session in Today to see your decisions here."))
            } else {
                List(attempts.reversed()) { attempt in
                    Button {
                        selected = attempt
                    } label: {
                        HStack(spacing: 18) {
                            Text(attempt.submitted, format: .dateTime.month().day().hour().minute())
                                .foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
                            Text(attempt.exercise.isPunishment ? "Opponent" : attempt.exercise.gameID == nil ? "Sample" : "My game")
                                .frame(width: 75, alignment: .leading)
                            Text(submittedMove(attempt)).font(.headline)
                            Spacer()
                            if attempt.revisit { Image(systemName: "bookmark.fill") }
                            Text(summary(attempt)).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                        }
                        .padding(.vertical, 7).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.inset)
            }
        }
        .padding(28)
        .sheet(isPresented: $showingMix) { MixedResults(library: library) }
        .workspaceDestination(item: $selected) { AttemptReview(library: library, id: $0.id) }
    }
}

struct AttemptReview: View {
    let library: Library
    let id: UUID
    @Environment(\.closeWorkspace) private var dismiss

    var body: some View {
        VStack {
            if let saved = library.practice.attempts.last(where: { $0.id == id }),
               let decision = Decision(saved.exercise, library: library.gamesByID) {
                DecisionView(library: library, decision: decision, exercise: saved.exercise,
                             answer: saved, next: { dismiss() }, history: true)
            } else {
                WorkspaceBackButton { dismiss() }
                Text("This attempt is no longer available.")
            }
        }
        .analysisHost("Back to review")
    }
}
