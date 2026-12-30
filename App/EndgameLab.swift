import SwiftUI
import TrainerCore

extension EnvironmentValues {
    @Entry var openLab: @MainActor () -> Void = {}
}

@MainActor
func checkLabSource(_ seed: LabExercise) throws {
    guard case let .reference(id, _, _) = seed.source else { return }
    let shelf = ReferenceShelf()
    shelf.load()
    guard let source = shelf.sources.first(where: { $0.id == id }) else { throw LabError.changed }
    try source.checkFile()
}

struct LabOptions: DynamicProperty {
    @AppStorage("labMode") var mode = LabMode.play
    @AppStorage("labDifficulty") var difficulty = LabDifficulty.challenging
    @AppStorage("labSkill") var skill = 6
    var settings: LabSettings { LabSettings(mode: mode, difficulty: difficulty, skill: skill) }
}

struct LabLaunch: View {
    @State private var shelf = ReferenceShelf()
    @State private var showingLibrary = false
    @State private var settingUp = false
    @Environment(\.playLocalGame) private var playLocalGame
    @State private var scanning = false
    @AppStorage("labPausedScan") private var paused = false
    @Environment(LocalEngine.self) private var engine
    var options = LabOptions()
    let library: Library
    let preview: LabSuggestion?
    let confident: LabSuggestion?
    let clearPreview: () -> Void
    @Environment(\.savedPracticePresented) private var training
    @Environment(\.openLab) private var open
    private enum Launch { case next, confident }
    @State private var launch: Launch?
    private var loading: Bool { launch != nil }
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if library.lab.current != nil {
                PausedPractice(library: library, training: training, labOnly: !library.practice.dailyOwnsLab)
            } else {
                HStack {
                    Label("Endgame Lab", systemImage: "flag.checkered").font(.trainingTitle)
                    Spacer()
                    Group {
                        if let preview {
                            Text("\(preview.exercise.side.rawValue.capitalized) to move")
                        } else {
                            Text("Example position")
                                .help("Your practice position appears when you start.")
                        }
                    }
                    .font(.callout).foregroundStyle(Desk.muted)
                }
                Text(options.mode == .coach
                     ? "Pause after each verified move to learn the idea and compare alternatives."
                     : "Play without interruptions. Review the move that changed the result.")
                    .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                SegmentedChoice(title: "Mode", selection: options.$mode,
                                options: LabMode.allCases.map { ($0.rawValue, $0) })
                Picker("Opponent", selection: options.$difficulty) {
                    ForEach(LabDifficulty.allCases, id: \.self) { Text($0.rawValue) }
                }
                if options.difficulty == .practice {
                    Stepper("Skill level \(options.skill)", value: options.$skill, in: 0...19)
                    if engine.url == nil {
                        Text("Connect Stockfish for reduced strength. Offline, the tables vary the defense.")
                            .font(.callout).foregroundStyle(Desk.muted)
                    }
                }
                Button(loading ? "Cancel" : preview?.selection == .due ? "Review due ending" : "Start endgame") {
                    launch = loading ? nil : .next
                }
                .buttonStyle(DeskButton(primary: true, wide: true))
                .keyboardShortcut(.defaultAction)
                if let confident, confident.exercise.line.board != preview?.exercise.line.board {
                    Button("Review a confident endgame miss") { launch = .confident }
                        .buttonStyle(DeskButton(wide: true))
                        .disabled(loading)
                }
            }
            if loading { ProgressView("Checking local positions…").controlSize(.small) }
            if let notice { Text(notice).font(.callout).foregroundStyle(Desk.muted) }
            HStack {
                Button("Positions…", systemImage: "books.vertical") { showingLibrary = true }
                Button("Set up…", systemImage: "square.grid.3x3") { settingUp = true }
                    .help("Set up an unscored game against Stockfish")
            }
            .buttonStyle(DeskButton(wide: true))
            .disabled(loading)
        }
        .workspaceDestination(isPresented: $settingUp) {
            PositionEditor(initial: nil, play: true) { position, side in
                do {
                    let game = try LocalGame(position: position, side: side, settings: options.settings)
                    settingUp = false
                    playLocalGame(game)
                } catch {
                    settingUp = false
                    notice = error.localizedDescription
                }
            }
        }
        .sheet(isPresented: $showingLibrary) {
            LabLibrary(library: library, sources: shelf.sources, settings: options.settings,
                       scanning: $scanning, paused: $paused, notice: $notice)
        }
        .onAppear {
            shelf.load()
            scanning = !paused && !shelf.collections.isEmpty && library.lab.current == nil &&
                !ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .task(id: scanning, priority: .utility) {
            guard scanning else { return }
            defer { if !Task.isCancelled { scanning = false } }
            for source in shelf.collections {
                guard !Task.isCancelled, !loading else { return }
                do { try await library.scanLab(source) }
                catch {
                    if !Task.isCancelled { notice = "Scan paused. Check linked files and local tables." }
                }
            }
        }
        .task(id: launch) {
            guard let request = launch else { return }
            scanning = false
            notice = nil
            defer { if !Task.isCancelled { launch = nil } }
            do {
                let suggestion: LabSuggestion
                if request == .confident, let selected = confident {
                    try await selected.exercise.checkTables()
                    suggestion = selected
                } else {
                    guard request == .next else { throw LabError.changed }
                    let linked = await ReferenceShelf.linkedCollections()
                    if let preview {
                        let current = try await library.labPreview(linked: linked, engineAvailable: engine.url != nil)
                        try Task.checkCancellation()
                        guard current?.exercise == preview.exercise, current?.selection == preview.selection else {
                            clearPreview()
                            notice = "Available positions changed. Start again to load the next ending."
                            return
                        }
                        suggestion = preview
                    } else {
                        guard let next = try await library.suggestLab(using: engine, linked: linked) else { throw LabError.noGoal }
                        suggestion = next
                    }
                }
                try Task.checkCancellation()
                try checkLabSource(suggestion.exercise)
                guard library.pending == nil, suggestion.exercise.line.board.smallEnding || engine.url != nil,
                      library.startLab(suggestion.exercise, selection: suggestion.selection,
                                       relatedTo: suggestion.relatedTo, settings: options.settings) else { throw LabError.changed }
                open()
            } catch {
                if !Task.isCancelled {
                    clearPreview()
                    notice = error.localizedDescription
                }
            }
        }
    }
}

struct LabReferenceStart: View {
    var options = LabOptions()
    @Environment(LocalEngine.self) private var engine
    let game: ReferenceGame
    let source: ReferenceSource
    let row: Int
    let ply: Int
    @Environment(Library.self) private var library
    @Environment(\.openLab) private var open
    @Environment(\.closeWorkspace) private var dismiss
    @State private var loading = false
    @State private var notice: String?

    var body: some View {
        if (game.positions[ply].smallEnding || (engine.url != nil && game.positions[ply].labEnding)) &&
            library.lab.current == nil && library.canPreviewLab(game.positions[ply]) {
            Button(loading ? "Cancel" : "Practice from here") { loading.toggle() }
                .buttonStyle(DeskButton())
                .task(id: loading) {
                    guard loading else { return }
                    defer { loading = false }
                    do {
                        let line = try LabLine.reference(game, at: ply)
                        let seed = try await engine.labSeed(line, source: .reference(source.id, row, ply)).linked(to: game)
                        try Task.checkCancellation()
                        try source.checkFile()
                        if library.startLab(seed, selection: .chosen, settings: options.settings) { dismiss(); open() }
                    } catch {
                        if !Task.isCancelled { notice = error.localizedDescription }
                    }
                }
            if let notice { Text(notice).font(.caption) }
        }
    }
}

struct LabSession: View {
    let library: Library
    let run: LabRun
    var dailyCheckpoint: (() -> Bool)? = nil
    var dailyNext: (() -> Void)? = nil
    let close: () -> Void
    @Environment(LocalEngine.self) private var engine
    @Environment(\.trainingBoard) private var trainingBoard
    @Environment(OnlinePlay.self) private var online: OnlinePlay?
    @Environment(\.analysisHold) private var hold
    @Environment(\.isEnabled) private var enabled
    @State private var preparedHint: (request: HintRequest, move: Move)?
    @Environment(\.linkedAnalysis) private var destination
    @State private var rewind = PuzzleRewind()
    @State private var intro = PuzzleLeadIn()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("replaySpeed") private var speed = ReplaySpeed.normal
    @State private var notice: String?
    @State private var reviewPly: Int?
    @State private var comparing = false
    @State private var showingSource = false
    @State private var ending = false
    @Environment(\.scenePhase) private var phase
    @State private var entered: Date? = .now
    @State private var reload = UUID()
    @State private var ready = false

    private var elapsed: Double { dailyNext != nil ? 0 : entered.map { max(0, Date.now.timeIntervalSince($0)) } ?? 0 }
    private var reviewing: Bool { run.finished != nil && run.waiting == nil }
    private var threatAccess: ThreatAccess {
        reviewing && run.ply > run.start && library.practice.active == nil ? .feedback : .hidden
    }
    private var index: Int {
        guard reviewing else { return run.ply }
        return min(run.ply, max(run.start, reviewPly ?? run.reviewPly))
    }

    var body: some View {
        // The confidence prompt replaces the board within the same session.
        ZStack {
            if let prompt = library.practice.labConfidencePrompt {
                ConfidenceView(library: library, prompt: prompt, root: run.seed.line.board,
                               inspectorWidth: TrainingInspector.lab, close: close)
                    .toolbar {
                        if dailyNext == nil { Button("Pause", systemImage: "pause") { leave(false) }.keyboardShortcut("p") }
                    }
                    .onAppear { entered = nil }
            } else {
                session.onAppear { if entered == nil && phase == .active { entered = .now } }
            }
        }
        .navigationTitle(dailyNext == nil ? "Endgame Lab" : "Practice")
        .onAppear { library.labOnScreen = true }
        .onDisappear { library.labOnScreen = false }
    }

    private var lesson: LabLesson? {
        guard run.preferences.mode == .coach, run.stop != nil || reviewing,
              let decision = reviewing ? (run.firstMiss ?? run.decisions.last) : run.decisions.last,
              index == decision.ply + 1 else { return nil }
        return LabLesson(decision, in: run.line)
    }

    private var dailyPrompt: Bool {
        dailyNext != nil && run.ply == run.start && run.canMove && !reviewing && run.stop == nil &&
            run.hintSquare == nil && run.selection != .retry
    }

    private var opening: Bool { dailyPrompt && index > 0 && library.practice.awaitingLabDisplay }
    private var leading: Bool { intro.active && opening }
    private var answering: Bool { ready && run.canMove && !leading && !rewind.locked && !ending }

    private struct HintRequest: Equatable {
        let token: UUID
        let position: Position
        let connection: UUID?
        let tables: Int?
    }

    private var hintRequest: HintRequest? {
        guard answering, enabled, online?.locked != true, run.hintSquare == nil,
              library.lab.current?.token == run.token else { return nil }
        let board = run.line.board
        let exact = board.smallEnding
        guard exact || engine.interactiveSession != nil else { return nil }
        return HintRequest(token: run.token, position: board, connection: exact ? nil : engine.interactiveSession,
                           tables: exact ? EndgameTables.shared.installationGeneration : nil)
    }

    private var hintAction: (() -> Void)? {
        guard let preparedHint, preparedHint.request == hintRequest else { return nil }
        return {
            // The shortcut can outlive the displayed turn. Only an explicit,
            // still-current request may reveal a square or schedule a miss.
            guard preparedHint.request == hintRequest else { return }
            do {
                try checkLabSource(run.seed)
                if !library.revealLabHint(preparedHint.move, token: run.token, context: trainingBoard?.interaction) {
                    notice = "Couldn’t save this hint."
                }
            } catch {
                ready = false
                notice = error.localizedDescription
            }
        }
    }

    private var session: some View {
        let request = phase == .active && (hold == nil || hold == .unknown) ? hintRequest : nil
        let before = intro.showsPrevious(enabled: opening, speed: speed, reduceMotion: reduceMotion)
        let preview = comparing ? lesson?.alternative : nil
        let tree = reviewing && destination?.wrappedValue == nil
            ? try? AnalysisBoard(reviewing: run, through: index, alternative: preview?.move) : nil
        let board = run.line.boards[index]
        let submitted = run.pending.flatMap(board.parse)
        let previous = before || dailyPrompt && rewind.previous && index > 0
        let visible = previous ? run.line.boards[index - 1] : preview?.position ?? submitted.map(board.playing) ?? board
        let answer: ((Move) -> Void)? = answering ? { play($0) } : nil
        let action: ((Move) -> Void)? = answering ? answer :
            tree?.canPlay == true ? { explore($0, from: visible, tree: tree) } : nil
        let copy = answering && index > 0 && (index > run.start || dailyPrompt)
        let physical = TrainingTurn(id: "\(run.id)-\(index)", position: visible,
                                    phase: answering ? .answer : leading || rewind.locked ? .leadIn :
                                        reviewing || run.stop != nil ? .feedback :
                                        run.needsWork && submitted == nil ? .reply : .checking,
                                    previous: copy ? run.line.boards[index - 1] : nil,
                                    lastMove: copy ? run.line.moves[index - 1] : nil,
                                    showingHint: answering && run.hintSquare != nil, play: answer)
        return TrainingLayout(inspectorWidth: dailyNext == nil ? TrainingInspector.lab : TrainingInspector.practice,
                              practice: true, physical: ending || showingSource ? nil : physical) {
            ChessBoard(position: visible, side: run.side,
                       highlight: previous ? nil : preview?.move ?? submitted ?? (index > 0 ? run.line.moves[index - 1] : nil),
                       replayPly: previous ? index - 1 : submitted == nil ? index : index + 1,
                       hintSquare: reviewing || submitted != nil ? nil : run.hintSquare, inspectPieces: reviewing,
                       play: action)
        } inspector: {
            VStack(alignment: .leading, spacing: 14) {
                if !reviewing && (dailyNext == nil || run.selection == .retry) {
                    Text(run.selection == .retry ? "UNSCORED RETRY" : "ENDGAME LAB")
                        .font(Desk.caption).tracking(1.3).foregroundStyle(Desk.accent)
                }
                if reviewing { review }
                else if let stop = run.stop { coaching(stop) }
                else if let dailyNext, dailyPrompt {
                    if leading || rewind.locked { Text("Opponent’s move").font(.headline) }
                    else {
                        MixPrompt(turn: run.side, hint: hintAction, skip: dailyNext, scored: !run.assisted)
                            .disabled(!ready)
                        claims
                    }
                    if !leading && index > 0 { PuzzleMoveControls(rewind: rewind) }
                } else { playControls }
                if let notice {
                    Text(notice).font(.callout).foregroundStyle(Desk.muted)
                    if !ready || run.needsWork || run.waiting != nil {
                        Button("Try again") { reload = UUID() }.buttonStyle(DeskButton())
                    }
                }
                if reviewing {
                    ThreatControls()
                    Spacer(minLength: 0)
                    Divider()
                    reviewActions
                } else if let dailyNext, !dailyPrompt, !run.needsWork, run.waiting == nil {
                    Spacer(minLength: 0)
                    Button("Skip position", action: dailyNext).buttonStyle(.plain).foregroundStyle(Desk.muted)
                } else if dailyNext == nil {
                    Spacer(minLength: 0)
                    Divider()
                    HStack(spacing: 8) {
                        Button("Pause", systemImage: "pause") { leave(false) }.keyboardShortcut("p").buttonStyle(DeskButton(wide: true))
                        FinishSessionButton(endgame: true) { ending = true }
                    }
                }
                if dailyNext != nil, !reviewing, !leading, !run.needsWork, run.waiting == nil {
                    PreviousPuzzleButton(position: run.seed.line.board, current: run.line.board)
                }
            }
        }
        .threatReview(visible, previous: index > 0 ? run.line.boards[index - 1] : nil,
                      access: threatAccess)
        .task(id: run.id) {
            if opening {
                await intro.start(from: run.line.boards[index - 1], move: run.line.moves[index - 1],
                                  to: run.line.boards[index], enabled: true, speed: speed, reduceMotion: reduceMotion)
            }
            if !Task.isCancelled { library.displayLab(run) }
        }
        .confirmSessionEnd(isPresented: $ending, endgame: true, pendingCheck: library.labCheckPending) { leave(true) }
        .onChange(of: phase) { _, value in
            guard dailyNext == nil else { return }
            if value == .active {
                if entered == nil { entered = .now }
            } else {
                library.saveLabTime(run.id, seconds: elapsed)
                entered = nil
            }
        }
        .onChange(of: index) { comparing = false }
        .onChange(of: run.stop) { comparing = false }
        .onChange(of: run.id) { comparing = false }
        .onChange(of: reviewing || run.stop != nil ? (preview?.position ?? run.line.boards[index]) : nil, initial: true) { _, board in
            if let board {
                library.sawLabBoard(board, source: run.seed.source, screen: .review, ply: index, run: run.id)
            }
        }
        .task(id: [run.token, reload]) { await advance() }
        .task(id: [run.waiting?.id, reload]) {
            guard let check = run.waiting else { return }
            do {
                let verdict = try await engine.checkLab(run)
                try Task.checkCancellation()
                try checkLabSource(run.seed)
                if !library.finishLabCheck(verdict, id: check.id) { notice = "Check could not be saved. Try again." }
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
        .onChange(of: reviewing) { _, done in
            if done { library.labFeedback(run.token) }
        }
        .task(id: request, priority: .utility) {
            guard let request, preparedHint?.request != request, !Task.isCancelled,
                  let move = try? await engine.labHint(run), !Task.isCancelled, request == hintRequest else { return }
            do {
                try checkLabSource(run.seed)
                preparedHint = (request, move)
            } catch {
                ready = false
                notice = error.localizedDescription
            }
        }
    }

    private func explore(_ move: Move, from position: Position, tree: AnalysisBoard?) {
        guard reviewing, let tree else { return }
        do {
            try destination?.openAnalysis(tree, adding: move, from: position, side: run.side, library: library,
                                          gameID: run.seed.source.gameID, reference: run.seed.source.pool == "reference",
                                          threatAccess: threatAccess)
        } catch { notice = "Couldn’t replay this position." }
    }

    @ViewBuilder private var playControls: some View {
        let checking = run.pending != nil || run.waiting != nil
        if checking { Text("Checking your move").font(.displayTitle) }
        else { TurnHeading(turn: run.line.board.turn) }
        if dailyNext == nil {
            Text("\(run.preferences.mode.rawValue)  ·  \(run.preferences.difficulty.rawValue)").foregroundStyle(Desk.muted)
        }
        if run.canMove && ready {
            if run.hintSquare != nil {
                Text("The highlighted piece has a sound move.").foregroundStyle(Desk.accent)
            } else {
                HintButton(scored: run.selection != .retry && !run.assisted, action: hintAction)
                    .buttonStyle(DeskButton(wide: true))
            }
            claims
        } else if notice == nil {
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder private var claims: some View {
        if run.line.claimable {
            Button("Claim draw") { library.claimLab(run.token) }.buttonStyle(DeskButton())
        } else if !run.line.intendedClaims.isEmpty {
            Menu("Claim draw by move") {
                ForEach(run.line.intendedClaims, id: \.uci) { move in
                    Button(run.line.board.san(move)) { library.claimLab(run.token, by: move) }
                }
            }
        }
    }

    @ViewBuilder private var review: some View {
        let heading = comparing ? "Alternative" : run.finishTitle
        VStack(alignment: .leading, spacing: 6) {
            Text(heading).font(.displayTitle).accessibilityAddTraits(.isHeader)
            if run.selection == .retry { Text("Unscored retry").foregroundStyle(Desk.accent) }
            if run.assisted { Text("Hint used · assisted").foregroundStyle(Desk.accent) }
            if run.estimated && (lesson?.exact ?? run.firstMiss?.exact) != false {
                Text("Includes Stockfish estimates").font(.callout).foregroundStyle(Desk.muted)
            }
            if run.uncertain { Text("Some moves could not be graded.").foregroundStyle(Desk.muted) }
        }
        if let lesson {
            CoachNote(lesson: lesson, comparing: $comparing, heading: heading)
            if !comparing, let miss = run.firstMiss { Text(run.consequence(miss)) }
        } else if let miss = run.firstMiss {
            LabCorrection(line: run.line, miss: miss, start: run.start)
            Text(run.consequence(miss)).fixedSize(horizontal: false, vertical: true)
        } else if run.reachedGoal && !run.uncertain {
            Text("Goal reached").font(.headline)
        }
        reviewControls
        DisclosureGroup("Details") {
            VStack(alignment: .leading, spacing: 8) {
                Text(run.seed.goal == .win ? "Goal · Convert the win" : "Goal · Hold a draw or better")
                if let summary = library.firstMoveSummary(run.id) { Text(summary) }
                if case .study = run.seed.source {
                    Text(run.seed.source.label)
                } else {
                    Button(run.seed.source.label, systemImage: "book") { showingSource = true }
                        .buttonStyle(QuietButton()).help("Replay the source game")
                        .workspaceDestination(isPresented: $showingSource) {
                            LabSourceReplay(seed: run.seed, library: library, runID: run.id)
                        }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
        }
        .foregroundStyle(Desk.muted)
    }

    @ViewBuilder private var reviewControls: some View {
        let move = comparing ? lesson?.alternative?.notation ?? "" : index == run.start ? "Start" : run.line.notation(index - 1)
        HStack(spacing: 8) {
            Button("Previous move", systemImage: "chevron.left") { reviewPly = index - 1 }
                .keyboardShortcut(.leftArrow, modifiers: []).disabled(index <= run.start)
                .help("Previous move (←)")
            Text("\(index - run.start) / \(run.ply - run.start)  ·  \(move)")
                .monospacedDigit().frame(maxWidth: .infinity)
            Button("Next move", systemImage: "chevron.right") { reviewPly = index + 1 }
                .keyboardShortcut(.rightArrow, modifiers: []).disabled(index >= run.ply)
                .help("Next move (→)")
        }
        .labelStyle(.iconOnly).buttonStyle(DeskButton())
        AnalysisLink(title: "Analyze from here", side: run.side, library: library,
                     gameID: run.seed.source.gameID, reference: run.seed.source.pool == "reference", style: .inline) {
            try AnalysisBoard(reviewing: run, through: index, alternative: comparing ? lesson?.alternative?.move : nil)
        }
    }

    private var reviewActions: some View {
        HStack(spacing: 8) {
            if run.retryPly != nil { retryButton }
            Button(dailyNext == nil ? "Done" : "Next") {
                if let dailyNext { dailyNext() } else { leave(true) }
            }.buttonStyle(DeskButton(primary: true, wide: true)).keyboardShortcut(.defaultAction)
        }
    }

    private var retryButton: some View {
        Button("Retry decision") {
            guard dailyCheckpoint?() != false else { return }
            if library.retryLab(run.token, seconds: elapsed) { reviewPly = nil; entered = .now }
        }.buttonStyle(DeskButton(wide: true))
    }

    @ViewBuilder private func coaching(_ stop: CoachStop) -> some View {
        if let lesson {
            Text(comparing ? "Alternative" : stop == .slip ? "Turning point" : "Coach").font(.displayTitle)
            CoachNote(lesson: lesson, comparing: $comparing)
        } else if stop == .checkpoint {
            Text("Goal reached").font(.displayTitle)
        } else if let miss = run.decisions.last {
            Text("A turning point").font(.displayTitle)
            Text("\(run.line.notation(miss.ply)) · \(miss.exact ? "Tablebase" : "Stockfish estimate")").foregroundStyle(Desk.muted)
            Text(run.consequence(miss))
            if let text = miss.best, let alternative = run.line.boards[miss.ply].parse(text) {
                Text("\(run.line.boards[miss.ply].san(alternative)) keeps the \(run.seed.goal == .win ? "win" : "draw").")
                    .font(.headline).foregroundStyle(Desk.accent)
            }
        }
        HStack(spacing: 8) {
            if run.canFinishLesson {
                Button("Finish lesson") { library.continueLab(run.token, finishLesson: true) }
                    .buttonStyle(DeskButton(wide: true))
            } else if stop == .slip { retryButton }
            Button(comparing ? "Play on from \(run.line.notation(run.ply - 1))" : "Continue") {
                comparing = false
                library.continueLab(run.token)
            }.keyboardShortcut(.defaultAction).buttonStyle(DeskButton(primary: true, wide: true))
        }
    }

    private func leave(_ end: Bool) {
        // A registered keyboard shortcut can outlive a hint or an opponent
        // reply. Pause the same attempt at its latest saved position only.
        guard let current = library.lab.current, current.id == run.id else { return }
        let token = end ? run.token : current.token
        if library.leaveLab(token, end: end, seconds: elapsed) { close() }
    }

    private func play(_ move: Move) {
        guard !ending, !rewind.locked, run.token == library.lab.current?.token,
              dailyCheckpoint?() != false else { return }
        if library.playLab(move, token: run.token, seconds: elapsed, context: trainingBoard?.interaction) { notice = nil }
    }

    private func advance() async {
        notice = nil
        if reviewing || run.stop != nil { library.labFeedback(run.token); return }
        do {
            guard library.validForLab(run.seed) else { throw LabError.changed }
            try checkLabSource(run.seed)
            ready = true
            guard run.needsWork else { return }
            if run.pending == nil { try await Task.sleep(for: .milliseconds(210)) }
            let work = try await engine.labAdvance(run)
            try Task.checkCancellation()
            try checkLabSource(run.seed)
            if !library.applyLab(work, token: run.token) { notice = "Unable to save this move. Try again." }
        } catch {
            if !Task.isCancelled { notice = error.localizedDescription; ready = false }
        }
    }
}

/// Show the two outcomes from the player's perspective, with the evidence
/// attached to the decision even when the board has moved on in replay.
struct LabCorrection: View {
    let line: LabLine
    let miss: LabDecision
    let start: Int

    var body: some View {
        let board = line.boards[miss.ply]
        VStack(alignment: .leading, spacing: 10) {
            Text("First miss · Move \((miss.ply - start) / 2 + 1) · \(miss.exact ? "Tablebase" : "Stockfish estimate")")
                .font(.callout).foregroundStyle(Desk.muted)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Your move").foregroundStyle(Desk.muted)
                    Text(line.notation(miss.ply)).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                    Text(miss.after?.rawValue ?? "")
                }
                .accessibilityElement(children: .combine)
                if let best = miss.best.flatMap(board.parse), best != line.moves[miss.ply] {
                    GridRow {
                        Text("Try instead").foregroundStyle(Desk.muted)
                        Text(board.san(best)).font(.headline).foregroundStyle(Desk.accent)
                        Text(miss.before?.rawValue ?? "")
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Desk.inset, in: RoundedRectangle(cornerRadius: 6))
        }
    }
}
