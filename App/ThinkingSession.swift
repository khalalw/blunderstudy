import SwiftUI
import TrainerCore

private struct ThinkingDisplayPicker: View {
    @Binding var display: ThinkingDisplay

    var body: some View {
        Picker("Board display", selection: Binding(
            get: { display == .board ? ThinkingDisplay.board : .visualize },
            set: { if $0 == .board || display == .board { display = $0 } }
        )) {
            Text("Board").tag(ThinkingDisplay.board)
            Text("Visualize").tag(ThinkingDisplay.visualize)
        }.labelsHidden().deskSegments()
        if display != .board {
            Toggle("Hide the board", isOn: Binding(
                get: { display == .blind },
                set: { display = $0 ? .blind : .visualize }
            ))
            .accessibilityHint("Blindfold practice with notation")
        }
    }
}

struct ThinkingLaunch: View {
    let library: Library
    @Binding var training: Bool
    @AppStorage("thinking.mode") private var previousMode = ThinkingMode.calculation
    @AppStorage("thinking.clock") private var clock = ThinkingClock.untimed
    @AppStorage("thinking.display") private var display = ThinkingDisplay.board
    @AppStorage("thinking.lineLimit") private var lineLimit = 3
    @State private var empty = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label("Calculation", systemImage: "hourglass").font(.trainingTitle)
            Text("Consider candidates, predict their reply and plan a follow-up.").foregroundStyle(Desk.muted)
            ThinkingDisplayPicker(display: $display)
            Picker("Line length", selection: $lineLimit) {
                Text("3 half-moves").tag(3)
                Text("5 half-moves").tag(5)
            }
            Picker("Budget", selection: $clock) {
                ForEach(ThinkingClock.allCases, id: \.self) { Text($0.rawValue) }
            }
            Text(clock == .original ? "Start each position with the time you had left in the game." :
                "Up to three games. Your review dates stay the same.").font(.callout).foregroundStyle(Desk.muted)
            if empty {
                Text(clock == .original ? "No eligible turns with a game clock. Try untimed." :
                    "No turns available. Try another clock setting or import more games.").font(.callout)
            }
            Spacer(minLength: 0)
            Button("Start thinking practice") {
                let games = library.games, analyses = library.analyses
                guard library.edit({
                    $0.startThinking(mode: .calculation, clock: clock, games: games, analyses: analyses,
                                     display: display, lineLimit: lineLimit)
                }) else { return }
                empty = library.practice.active?.thinking == nil || library.practice.active?.current == nil
                if !empty { training = true }
            }.buttonStyle(DeskButton(wide: true)).disabled(library.practice.daily != nil)
        }
        .onAppear {
            // Only reset the launcher. A paused set owns its original mode.
            if previousMode == .recognition { previousMode = .calculation }
        }
        .onChange(of: clock) { empty = false }
    }
}

struct ThinkingSession: View {
    let library: Library
    let session: PracticeSet
    let set: ThinkingSet
    let close: () -> Void
    @State private var confirming = false

    var body: some View {
        if let exercise = session.current, let decision = Decision(exercise, library: library.gamesByID) {
            Group {
                if let prompt = library.practice.confidencePrompt {
                    ConfidenceView(library: library, prompt: prompt, root: decision.position,
                                   inspectorWidth: TrainingInspector.thinking, draft: set.draft, close: close)
                        .toolbar { Button("Pause", systemImage: "pause", action: close).keyboardShortcut("p") }
                } else if library.isDisputed(exercise) || library.practice.mixedDisputed(exercise) {
                    Text("This position is under review.")
                } else if let answer = library.practice.thoughts.last, set.answer == answer.id {
                    ThinkingFeedback(library: library, decision: decision, answer: answer) {
                        library.edit { $0.advanceThinking(answer.id) }
                    }
                    .toolbar { Button("Pause", systemImage: "pause", action: close).keyboardShortcut("p") }
                } else {
                    ThinkingPrompt(library: library, exercise: exercise, decision: decision, set: set,
                                   close: close, draft: set.draft)
                }
            }
            .id(exercise)
            .toolbar {
                if library.practice.confidencePrompt == nil {
                    ToolbarItem(placement: .primaryAction) {
                        FinishSessionButton(complete: library.practiceSetAnswered, finish: requestFinish)
                    }
                    .boardToolbarStyle()
                }
            }
            .confirmSessionEnd(isPresented: $confirming, finish: finish)
            .navigationTitle("\(set.mode.rawValue)   ·   \(session.cursor + 1) of \(session.items.count)")
        } else {
            VStack(alignment: .leading, spacing: 18) {
                Text("Session complete").font(.displayTitle)
                ScrollView {
                    ThinkingTotals(answers: library.practice.thoughts.filter {
                        $0.set == set.id && !library.isDisputed($0.exercise) && !library.practice.mixedDisputed($0.exercise)
                    }).frame(maxWidth: .infinity, alignment: .leading)
                }
                if library.practiceSetAnswered {
                    Button("Done", action: finish)
                        .buttonStyle(DeskButton(primary: true)).keyboardShortcut(.defaultAction)
                } else {
                    FinishSessionButton(finish: requestFinish)
                }
            }.deskPanel(28).frame(maxWidth: 540, maxHeight: 680).padding(24)
                .confirmSessionEnd(isPresented: $confirming, finish: finish)
        }
    }

    private func requestFinish() {
        if library.practiceSetAnswered { finish() } else { confirming = true }
    }

    private func finish() {
        if library.finishPracticeSet() { close() }
    }
}

private struct ThinkingPrompt: View {
    let library: Library
    let exercise: Exercise
    let decision: Decision
    let set: ThinkingSet
    let close: () -> Void
    @AppStorage("thinking.display") private var preferredDisplay = ThinkingDisplay.board
    @State var draft: ThinkingDraft
    @State private var notation = ""
    @State private var invalid = false
    @State private var started: TimeInterval?
    @Environment(\.scenePhase) private var phase

    private var root: Position { decision.position }
    private var deciding: Bool { self.set.mode == .recognition && draft.call == nil }
    private var canPlay: Bool {
        draft.canEnter(for: decision, mode: set.mode)
    }
    private var elapsed: Double {
        draft.seconds + (started.map { max(0, ProcessInfo.processInfo.systemUptime - $0) } ?? 0)
    }

    var body: some View {
        let frames = root.replay(draft.line) ?? []
        TrainingLayout(inspectorWidth: TrainingInspector.thinking,
                       allowsFocus: canPlay && draft.display == .board && draft.studying != true,
                       focusClock: AnyView(clock)) {
            if draft.studying == true {
                ChessBoard(position: root, side: root.turn)
            } else if draft.display == .blind {
                ContentUnavailableView("Blindfold", systemImage: "eye.slash", description: Text("Enter your line using notation."))
            } else if draft.display == .visualize {
                ChessBoard(position: root, side: root.turn)
            } else {
                ChessBoard(position: frames.last?.position ?? root, side: root.turn, highlight: frames.last?.move,
                           replayPly: frames.count, play: canPlay ? { enter($0.uci) } : nil)
            }
        } inspector: {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    let side = (frames.last?.position ?? root).turn
                    Text(canPlay ? "\(side.rawValue.capitalized) to move" : "\(root.turn.rawValue.capitalized) at bottom")
                        .font(Desk.caption).foregroundStyle(Desk.muted)
                    Spacer()
                    clock
                }
                if draft.studying == true {
                    Text("Memorize the position").font(.title2.bold())
                    Text("The board will stay hidden while you enter your line. You can peek at any time.")
                    Button("Hide the board and start") {
                        var value = draft
                        value.hideAfterStudy()
                        checkpoint(value)
                    }.buttonStyle(DeskButton(primary: true, wide: true)).keyboardShortcut(.defaultAction)
                } else if deciding {
                    Text("How much time would you give this position?").font(.title2.bold())
                    HStack(spacing: 8) {
                        ForEach(TimeCall.allCases, id: \.self) { call in
                            Button(call.rawValue) {
                                captureTime()
                                draft.decide(call)
                            }.buttonStyle(DeskButton(wide: true))
                        }
                    }
                    Text("Choose before making a move.").foregroundStyle(Desk.muted)
                } else {
                    Text(prompt).font(.title2.bold())
                    if set.mode == .calculation { visualization }
                    if !frames.isEmpty {
                        HStack {
                            Text(frames.map(\.san).joined(separator: "  ")).font(.title3.monospaced()).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Undo", systemImage: "arrow.uturn.backward") {
                                draft.undo()
                                invalid = false
                            }.keyboardShortcut(.delete, modifiers: .command)
                        }
                    }
                    if canPlay && draft.display != .board {
                        TextField("Move notation", text: $notation)
                            .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                            .onSubmit { enter(notation) }
                    }
                    if invalid { Text("Check the notation and move order.").foregroundStyle(.secondary) }
                    if set.mode == .calculation { candidates }
                    Divider()
                    TextField("What’s your plan? (optional)", text: $draft.note, axis: .vertical)
                        .lineLimit(2...5).textFieldStyle(.plain).padding(10).background(Desk.inset, in: RoundedRectangle(cornerRadius: 6))
                    Button("Commit answer") { save(commit: true) }
                        .buttonStyle(DeskButton(primary: true, wide: true)).keyboardShortcut(.return, modifiers: .command)
                        .disabled(!draft.ready(for: decision, mode: set.mode) || !notation.isEmpty)
                }
            }
        }
        .toolbar {
            Button("Pause", systemImage: "pause") { save(commit: false, pause: true) }.keyboardShortcut("p")
        }
        .onAppear {
            library.displayExercise(exercise, session: set.id)
            if phase == .active { started = ProcessInfo.processInfo.systemUptime }
        }
        .onChange(of: phase) {
            if phase == .active { started = ProcessInfo.processInfo.systemUptime }
            else if started != nil { save(commit: false) }
        }
        .task(id: draft) {
            guard draft != set.draft else { return }
            do { try await Task.sleep(for: .milliseconds(380)) } catch { return }
            guard !Task.isCancelled, library.practice.active?.thinking?.answer == nil else { return }
            var checkpoint = draft
            checkpoint.seconds = elapsed
            persist(checkpoint, commit: false)
        }
    }

    private var prompt: String {
        guard canPlay else { return "Ready to commit?" }
        switch draft.line.count {
        case 0: return "What would you play?"
        case 1: return "Their strongest reply?"
        case 2: return "Your follow-up (optional)"
        case 3: return "Their next reply (optional)"
        default: return "Your next move (optional)"
        }
    }

    // Save the transition before showing a position that was hidden.
    @discardableResult private func checkpoint(_ value: ThinkingDraft) -> Bool {
        var value = value
        value.seconds = elapsed
        guard persist(value, commit: false), library.practice.active?.thinking?.draft == value else { return false }
        draft = value
        started = phase == .active ? ProcessInfo.processInfo.systemUptime : nil
        return true
    }

    @ViewBuilder private var visualization: some View {
        ThinkingDisplayPicker(display: Binding(get: { draft.display }, set: { display in
            var value = draft
            value.display = display
            guard checkpoint(value) else { return }
            preferredDisplay = display
            notation = ""
            invalid = false
        }))
        HStack {
            Text("\(draft.line.count) of \(draft.lineLimit) half-moves")
            if draft.peeked == true {
                Label("Peek recorded", systemImage: "eye")
            }
        }.font(Desk.caption).foregroundStyle(Desk.muted)
        if draft.display == .board {
            Text("Play both sides. Right-click to mark squares or drag to draw arrows.")
                .font(.callout).foregroundStyle(Desk.muted)
        } else {
            Text(draft.display == .visualize ? "The board stays at the start. Enter each move with Return." : "Enter each move from memory with Return.")
                .font(.callout).foregroundStyle(Desk.muted)
        }
    }

    @ViewBuilder private var candidates: some View {
        if let first = draft.line.first, !draft.candidates.contains(first), draft.candidates.count < 3 {
            Button("Keep first move as a candidate and reset") { draft.keepCandidate() }
                .buttonStyle(.plain).foregroundStyle(Desk.accent)
        }
        if !draft.candidates.isEmpty {
            HStack {
                Text("Candidates").font(.caption)
                ForEach(draft.candidates, id: \.self) { token in
                    if let move = root.parse(token) {
                        Button(root.san(move)) {
                            while !draft.line.isEmpty { draft.undo() }
                            enter(token)
                        }
                        Button("Remove \(root.san(move))", systemImage: "xmark.circle") {
                            draft.removeCandidate(token)
                        }.labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder private var clock: some View {
        let game = library.games.first { $0.id == exercise.gameID }
        let before = game.flatMap { TimeUse($0).readings.first { $0.id == exercise.sourcePly }?.before }
        if let budget = set.budget(before: before) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let left = budget - elapsed
                Text("\(set.clock == .shared ? "Set" : "Game")  \(left < 0 ? "+" : "")\(ClockReading.format(Int(abs(left) * 100)))")
                    .monospacedDigit().bold().foregroundStyle(left < 0 ? Desk.warning : Desk.accent)
            }
        }
    }

    private func enter(_ token: String) {
        invalid = !draft.enter(token, for: decision, mode: set.mode)
        if !invalid { notation = "" }
    }

    private func captureTime() {
        draft.seconds = elapsed
        started = phase == .active ? ProcessInfo.processInfo.systemUptime : nil
    }

    @discardableResult private func persist(_ value: ThinkingDraft, commit: Bool) -> Bool {
        let games = library.gamesByID
        return library.edit { $0.saveThinking(value, for: exercise, set: set.id, games: games, commit: commit) }
    }

    private func save(commit: Bool, pause: Bool = false) {
        captureTime()
        if persist(draft, commit: commit), pause { close() }
    }
}
