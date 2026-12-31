import SwiftUI
import TrainerCore

/// Each saved reply starts a fresh daily turn. Only the last turn shows
/// feedback for the line, so earlier notes can't give away the next move.
struct StudyReviewBoard: View {
    let library: Library
    let session: DailySession
    let prompt: StudyPrompt
    let answer: (Move?) -> Bool
    let next: () -> Void
    @Environment(\.decisionClock) private var clock
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("replaySpeed") private var speed = ReplaySpeed.normal
    @State private var intro = PuzzleLeadIn()
    @State private var failed = false
    @State private var retrying = false
    @State private var retry: Move?
    @State private var serial = UUID()

    @State private var showingSolution = false
    private var hinted: Bool { !session.focusedStudy && session.studyAnswered && session.studyAnswer == nil }
    private var showingHint: Bool { hinted && !showingSolution && retry == nil && !retrying }
    private var done: Bool { session.studyAnswered && !retrying && !showingHint }
    private var first: Move? { session.studyAnswer.flatMap { prompt.position.parse($0) } }
    private var played: Move? { retry ?? first }
    private var leading: Bool {
        !session.studyAnswered && prompt.lastMove != nil && intro.active && !reduceMotion && speed != .off
    }
    private var position: Position {
        guard done, let played else { return prompt.position }
        return prompt.position.playing(played)
    }

    var body: some View {
        let before = leading && intro.before
        let visible = before ? prompt.previous ?? position : position
        let action: ((Move) -> Void)? = !leading && !done && enabled ? { submit($0) } : nil
        let turn = TrainingTurn(id: serial.uuidString, position: visible,
                                phase: leading ? .reply : done ? .feedback : .answer,
                                previous: action == nil ? nil : prompt.previous,
                                lastMove: action == nil ? nil : prompt.lastMove,
                                showingHint: showingHint, play: action)
        TrainingLayout(inspectorWidth: TrainingInspector.practice, practice: true, physical: turn) {
            ChessBoard(position: visible, side: prompt.position.turn, highlight: before ? nil : done ? played : prompt.lastMove,
                       replayPly: before ? -1 : done && played != nil ? 1 : 0,
                       hintSquare: showingHint ? prompt.answers.first?.from : nil, play: action)
        } inspector: {
            VStack(alignment: .leading, spacing: 14) {
                if leading {
                    Text("Opponent’s move").font(.headline)
                } else if done {
                    feedback
                } else {
                    if let last = prompt.history.last {
                        Text("Opponent played \(last.replySAN)").font(.headline)
                    }
                    if retrying {
                        TurnHeading(turn: prompt.position.turn)
                        Text("Try the saved line again.").foregroundStyle(Desk.muted)
                        Button(first == nil ? "Show saved answer" : "Show first answer") {
                            retrying = false
                            serial = UUID()
                        }
                    } else if showingHint {
                        TurnHeading(turn: prompt.position.turn)
                        Text("Try moving the highlighted piece. The hint counts as a miss.").foregroundStyle(Desk.muted)
                        Button("Show answer") { showingSolution = true; serial = UUID() }
                    } else if session.focusedStudy {
                        TurnHeading(turn: prompt.position.turn)
                        Text("Play a move you saved for this position.").foregroundStyle(Desk.muted)
                        Button("Reveal · counts as a miss", action: reveal)
                            .buttonStyle(DeskButton(wide: true))
                            .practiceKey("v", action: reveal).help("Reveal (V)")
                        Button("Skip position", action: next).buttonStyle(.plain).foregroundStyle(Desk.muted)
                            .practiceKey("s", action: next).help("Skip position (S)")
                    } else {
                        MixPrompt(turn: prompt.position.turn, hint: reveal, skip: next)
                    }
                    if !retrying { PreviousPuzzleButton(position: prompt.position) }
                    if failed { Text("Couldn’t save. Pause and reopen this position.").foregroundStyle(Desk.rose) }
                }
            }
        }
        .threatReview(visible, previous: prompt.position, access: done && played != nil ? .feedback : .hidden)
        .onChange(of: !leading && !session.studyAnswered, initial: true) { _, ready in clock?.setReady(ready) }
        .task(id: enabled ? session.nextID : nil) {
            guard enabled, !session.studyAnswered, prompt.lastMove != nil, intro.active else { return }
            await intro.start(from: prompt.previous, move: prompt.lastMove, to: prompt.position, enabled: true,
                              speed: speed, reduceMotion: reduceMotion)
        }
    }

    @ViewBuilder private var feedback: some View {
        let study = library.practice.studies.first { $0.id == prompt.studyID && library.canBrowse($0) }
        let first = self.first
        let recalled = first.map { prompt.answers.contains($0) } ?? false
        let missed = first != nil && !recalled
        if let first, missed {
            StudyMiss(prompt: prompt, study: study, item: prompt.gameID.flatMap { library.gamesByID[$0] },
                      first: first, retry: retry)
        } else {
            Text(recalled ? "Line recalled" : hinted ? "Hint used" : "Line revealed")
                .font(.trainingTitle).accessibilityAddTraits(.isHeader)
            if !prompt.history.isEmpty {
                let count = prompt.history.count
                Text("\(count + (recalled ? 1 : 0)) of \(count + 1) moves recalled").font(.headline)
            }
            if let first { Text("You played \(prompt.position.san(first))") }
            if let retry {
                let result = prompt.answers.contains(retry) ? "Retry matched" : "Retry missed"
                Text("\(result) · \(prompt.position.san(retry))")
            }
            Text("Saved · " + prompt.answers.map { prompt.position.san($0) }.joined(separator: " or "))
                .foregroundStyle(Desk.accent)
            Text(retry != nil ? "Your first result and review date stand." :
                    recalled ? "Each move has its own review date." :
                    "This position is due tomorrow. A different move can still be good chess.")
                .font(.callout).foregroundStyle(Desk.muted)
        }
        HStack {
            Button("Retry", action: startRetry)
                .buttonStyle(DeskButton(wide: true))
                .practiceKey("r", action: startRetry).help("Retry this position (R)")
            Button("Next", action: next).buttonStyle(DeskButton(primary: true, wide: true))
                .keyboardShortcut(.defaultAction)
                .practiceKey("n", action: next).help("Next (N)")
        }
        ThreatControls()
        if let study {
            let saved = played.flatMap { prompt.answers.contains($0) ? $0 : nil } ?? prompt.answers.first
            let note = study.recallNote(at: prompt.path, answer: saved)
            if !note.isEmpty { Text(note) }
            if !prompt.history.isEmpty {
                if missed {
                    DisclosureGroup("Earlier moves") {
                        VStack(alignment: .leading, spacing: 10) { earlierMoves }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                    }
                } else {
                    Divider()
                    Text("Earlier moves").font(.headline).accessibilityAddTraits(.isHeader)
                    earlierMoves
                }
            }
            StudyLink(library: library, seed: study, side: prompt.position.turn,
                      resumePath: prompt.path, label: "Open study")
        }
    }

    private var earlierMoves: some View {
        ForEach(prompt.history.indices, id: \.self) { i in
            let step = prompt.history[i]
            VStack(alignment: .leading, spacing: 5) {
                Text("You played \(step.san) · Opponent played \(step.replySAN)").font(.callout.bold())
                if !step.note.isEmpty { Text(step.note) }
            }
        }
    }

    private func startRetry() {
        showingSolution = true
        retrying = true
        retry = nil
        serial = UUID()
    }

    private func submit(_ move: Move) {
        guard enabled, !leading, !done, prompt.position.legalMoves.contains(move) else { return }
        if retrying || showingHint {
            guard library.sawStudyPath(prompt.studyID, path: prompt.path, moves: [move]) else { failed = true; return }
            retry = move
            retrying = false
            serial = UUID()
        } else { failed = !answer(move) }
    }

    private func reveal() { failed = !answer(nil) }
}

extension Position {
    func numberedSAN(_ move: Move) -> String {
        String(fullmoveNumber) + (turn == .white ? "." : "…") + san(move)
    }
}

/// A review can start well into a chapter, with no earlier answers in this session.
private struct StudyMiss: View {
    let prompt: StudyPrompt
    let study: Study?
    let item: LibraryGame?
    let first: Move
    let retry: Move?

    var body: some View {
        let board = prompt.position
        let saved = prompt.answers.map(board.numberedSAN)
        VStack(alignment: .leading, spacing: 5) {
            Text("Off the saved line at move \(String(board.fullmoveNumber))")
                .font(.trainingTitle).accessibilityAddTraits(.isHeader)
            if let study, !study.title.isEmpty {
                Text(study.title).foregroundStyle(Desk.muted).lineLimit(1).help(study.title)
            }
        }
        VStack(alignment: .leading, spacing: 9) {
            if let study, let line = try? study.legalLine(in: item, at: prompt.path),
               line.board == board, !line.moves.isEmpty {
                Text(leadIn(line)).monospacedDigit().foregroundStyle(Desk.muted)
                    .lineLimit(1).truncationMode(.head)
                Divider()
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                row("You played", board.numberedSAN(first))
                row("Saved", saved.prefix(2).joined(separator: " or "), color: Desk.segmentText)
                if let retry {
                    row(prompt.answers.contains(retry) ? "Retry matched" : "Retry missed", board.numberedSAN(retry))
                }
            }
            if saved.count > 2 {
                DisclosureGroup(Desk.count(saved.count - 2, "more reply", plural: "more replies")) {
                    Text(saved.dropFirst(2).joined(separator: " or ")).foregroundStyle(Desk.segmentText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background(Desk.inset, in: RoundedRectangle(cornerRadius: 8))
        let due = Calendar.current.isDateInTomorrow(prompt.due) ? "tomorrow" :
            prompt.due.formatted(date: .abbreviated, time: .omitted)
        Text("\(result) · Due \(due)")
            .font(.callout).foregroundStyle(Desk.muted)
            .help("A different move can still be good chess.")
    }

    private var result: String {
        if retry != nil { return "First result kept" }
        let count = prompt.history.count
        return count == 0 ? "Recall only" : "\(count) of \(count + 1) moves recalled"
    }

    private func row(_ label: String, _ moves: String, color: Color = .primary) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Desk.muted).fixedSize()
            Text(moves).font(.headline).foregroundStyle(color)
        }
    }

    private func leadIn(_ line: LabLine) -> String {
        // Start on White's move when possible and keep the last three move numbers.
        let recent = line.moves.indices.suffix(line.board.turn == .white ? 6 : 5)
        return recent.map { i in
            let before = line.boards[i]
            return before.turn == .white || i == recent.first ? before.numberedSAN(line.moves[i]) : line.notation(i)
        }.joined(separator: " ")
    }
}

struct StudyLineOptions: View {
    let library: Library
    let study: Study
    let item: LibraryGame?
    let initialSide: BoardPerspective
    @State private var trainee: BoardPerspective?
    @State private var scope = 0
    @State private var excluded = Set<[String]>()
    @State private var drill: StudyDrill?
    @State private var running: StudyDrill?
    @State private var message: String?
    @State private var confirm = false
    @State private var removing = false
    @State private var choices = [LineChoice]()
    @AppStorage(TodayOptions.includeStudiesKey) private var includeStudies = true

    private struct LineChoice: Identifiable {
        let id: [String]
        let label: String
    }

    private struct Selection: Equatable {
        let scope: Int
        let side: BoardPerspective
        let omitted: Set<[String]>
        let paths: [[String]]
    }

    var body: some View {
        let side = trainee ?? initialSide
        let selection = Selection(scope: scope, side: side, omitted: excluded, paths: study.nodes.map(\.id))
        let count = library.practice.studyReviewCount(for: study.id)
        Text("Train this line").font(.headline)
        SegmentedChoice(title: "Play as", selection: Binding(get: { side }, set: { trainee = $0 }),
                        options: [("White", .white), ("Black", .black)])
            .labeled
        Picker("Moves", selection: $scope) {
            Text("Current line").tag(0)
            if !study.children(of: study.path).isEmpty { Text("Branches from here").tag(1) }
            Text("Whole chapter").tag(2)
        }.onChange(of: scope) { excluded.removeAll() }
        if choices.count > 1 {
            DisclosureGroup("\(choices.count - excluded.count) of \(choices.count) lines") {
                ForEach(choices) { row in
                    Toggle(isOn: Binding(get: { !excluded.contains(row.id) }, set: { selected in
                        if selected { excluded.remove(row.id) } else { excluded.insert(row.id) }
                    })) {
                        Text(row.label).font(.callout.monospaced()).lineLimit(3).truncationMode(.head)
                    }.help(row.label)
                }
            }
        }
        if let drill {
            Text("\(Desk.count(drill.decisions.count, "decision")) · All selected replies count for recall.")
                .font(.callout).foregroundStyle(Desk.muted)
            HStack {
                Button("Rehearse") { running = drill }.buttonStyle(DeskButton(wide: true))
                Button("Schedule reviews") {
                    if library.practice.changedResponses(in: drill) > 0 { confirm = true }
                    else { enroll(drill) }
                }.buttonStyle(DeskButton(primary: true, wide: true))
            }
        }
        if let message { Text(message).font(.callout).foregroundStyle(Desk.muted) }
        if count > 0 {
            HStack {
                Text("\(count) scheduled").font(.callout)
                Spacer()
                Button("Stop chapter reviews") { removing = true }.font(.callout)
            }
            if !includeStudies { Toggle("Include scheduled study lines in Today", isOn: $includeStudies) }
        }
        Color.clear.frame(height: 0)
            .workspaceDestination(item: $running) { selected in
                RehearsalBoard(library: library, study: study, item: item, drill: selected)
            }
            .alert("Replace saved replies?", isPresented: $confirm) {
                Button("Cancel", role: .cancel) {}
                Button("Replace and reschedule") { if let drill { enroll(drill) } }
            } message: {
                Text("Changed answers restart recall for those positions. Unchanged decisions keep their dates.")
            }
            .alert("Stop reviews for this chapter?", isPresented: $removing) {
                Button("Cancel", role: .cancel) {}
                Button("Stop reviews", role: .destructive) {
                    message = library.stopStudyReviews(study.id) ? "Removed from review. Your lines are saved." : "Unable to remove these reviews."
                }
            } message: { Text("This removes its recall cards and their schedules. Other reviews stay as they are.") }
            .task(id: selection) { await prepare(selection) }
    }

    private func enroll(_ selected: StudyDrill) {
        guard library.enrollStudy(selected) else { message = "Couldn’t schedule this selection."; return }
        message = includeStudies ? "Scheduled for Today. Existing reviews keep their dates." :
            "Scheduled. Enable study reviews to see them in Today."
    }

    private func prepare(_ selection: Selection) async {
        drill = nil
        message = nil
        let worker = Task.detached(priority: .userInitiated) { [study, item] in
            let start = selection.scope == 1 ? study.path : []
            let graph = try StudyLineGraph(study: study, item: item)
            var lines = [LineChoice]()
            if selection.scope == 0 {
                var path = study.path
                while let next = study.children(of: path).first { path = next.id }
                lines = [LineChoice(id: path, label: graph.notation(path))]
            } else {
                for entry in graph.layout() where entry.node.children.isEmpty && entry.id.starts(with: start) {
                    lines.append(LineChoice(id: entry.id, label: graph.notation(entry.id)))
                }
            }
            let paths = lines.map(\.id).filter { !selection.omitted.contains($0) }
            let drill = try? StudyDrill(study: study, item: item, side: selection.side, start: start, lines: paths)
            return (lines, drill)
        }
        let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
        guard !Task.isCancelled else { return }
        if case .success(let value) = result { choices = value.0; drill = value.1 }
        if drill == nil { message = "Select a line with a move for your side." }
    }
}

/// Free rehearsal walks only enrolled branches. A wrong move never mutates
/// either the authored tree or the FSRS card. Each new turn revokes pending BLE input.
struct RehearsalBoard: View {
    let library: Library
    let study: Study
    let item: LibraryGame?
    let drill: StudyDrill
    @Environment(\.closeWorkspace) private var close
    @Environment(\.isEnabled) private var enabled
    @State private var path: [String]?
    @State private var mistake: Move?
    @State private var revealed = false
    @State private var seen = Set<[String]>()
    @State private var error = false
    @State private var turnID = UUID()
    @State private var recordedTurn: UUID?
    private var prefix: [String] { path ?? drill.start }
    private var available: [String] { drill.continuations(at: prefix) }

    var body: some View {
        if !error, let position = study.position(in: item, at: prefix) {
            let choices = available.compactMap { position.parse($0) }
            let answering = position.turn == drill.side && !choices.isEmpty && mistake == nil && !revealed && enabled
            let action: ((Move) -> Void)? = answering ? { move in
                guard position.legalMoves.contains(move) else { return }
                if choices.contains(move) { advance(move) }
                else if library.sawStudyPath(study.id, path: prefix, moves: choices + [move]) {
                    mistake = move
                    turnID = UUID()
                } else { error = true }
            } : nil
            let last = prefix.count > drill.start.count ? prefix.last : nil
            let prior = last == nil ? nil : study.position(in: item, at: Array(prefix.dropLast()))
            let edge = last.flatMap { prior?.parse($0) }
            let shown = mistake.map { position.playing($0) } ?? position
            let physical = TrainingTurn(id: turnID.uuidString, position: shown,
                                        phase: answering ? .answer : .feedback,
                                        previous: prior, lastMove: edge, play: action)
            TrainingLayout(inspectorWidth: 304, physical: physical) {
                ChessBoard(position: shown, side: drill.side, highlight: mistake ?? edge,
                           replayPly: prefix.count + (mistake == nil ? 0 : 1), play: action)
            } inspector: {
                VStack(alignment: .leading, spacing: 15) {
                    WorkspaceBackButton("Back to study", action: close)
                    Text("Rehearsal · Unscored").font(.callout).foregroundStyle(Desk.muted)
                    if choices.isEmpty {
                        Text("Line complete").font(.trainingTitle)
                        if let remaining = drill.lines.first(where: { !seen.contains($0) }) {
                            Button("Next line") { reset(for: remaining) }.buttonStyle(DeskButton(primary: true, wide: true))
                        }
                        Button("Start again") { seen = []; reset(for: drill.lines[0]) }
                    } else if mistake != nil || revealed {
                        Text(revealed ? "Saved line" : "Different move").font(.trainingTitle)
                        Text(choices.map { position.san($0) }.joined(separator: " or ")).foregroundStyle(Desk.accent)
                        Button("Try again") { mistake = nil; revealed = false; turnID = UUID() }
                            .buttonStyle(DeskButton(wide: true))
                        Button("Play saved move") {
                            advance(preferred(at: position) ?? choices[0])
                        }
                    } else if answering {
                        TurnHeading(turn: drill.side)
                        Text("Recall a saved move.")
                        Button("Reveal") {
                            guard library.sawStudyPath(study.id, path: prefix, moves: choices) else { error = true; return }
                            revealed = true
                            turnID = UUID()
                        }
                    } else {
                        Text("Opponent’s move").font(.headline)
                    }
                    ThreatControls()
                }
            }
            .threatReview(shown, previous: mistake == nil ? prior : position,
                          access: mistake != nil || choices.isEmpty ? .review : .hidden)
            .task(id: enabled ? turnID : nil) {
                guard enabled, !Task.isCancelled else { return }
                // Resuming a covered reply should not log the same turn again.
                if recordedTurn != turnID {
                    guard library.sawStudyPath(study.id, path: prefix) else { error = true; return }
                    recordedTurn = turnID
                }
                guard position.turn != drill.side, let move = choices.first else { return }
                let token = turnID
                do { try await Task.sleep(for: .milliseconds(530)) } catch { return }
                guard !Task.isCancelled, token == turnID, enabled else { return }
                advance(preferred(at: position) ?? move)
            }
        } else {
            ContentUnavailableView {
                Text("This line is unavailable")
            } actions: { WorkspaceBackButton("Back to study", action: close) }
        }
    }

    @State private var target: [String]?

    private func preferred(at position: Position) -> Move? {
        guard let line = target, line.starts(with: prefix), line.count > prefix.count else { return nil }
        return position.parse(line[prefix.count])
    }

    private func reset(for line: [String]) {
        target = line
        path = drill.start
        turnID = UUID()
    }

    private func advance(_ move: Move) {
        let next = prefix + [move.uci]
        if drill.lines.contains(next) { seen.insert(next) }
        path = next
        mistake = nil
        revealed = false
        turnID = UUID()
    }
}
