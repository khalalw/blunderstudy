import SwiftUI
import TrainerCore

/// The daily session owns pause/resume, timing, next and finish. This view
/// only submits one recall response and never invokes a chess-quality grader.
struct StudyReviewBoard: View {
    let library: Library
    let session: DailySession
    let prompt: StudyPrompt
    let next: () -> Void
    @Environment(\.trainingBoard) private var physical
    @Environment(\.decisionClock) private var clock
    @Environment(\.isEnabled) private var enabled
    @State private var failed = false
    @State private var retrying = false
    @State private var retry: Move?
    @State private var serial = UUID()

    @State private var showingSolution = false
    private var hinted: Bool { !session.focusedStudy && session.studyAnswered && session.studyAnswer == nil }
    private var showingHint: Bool { hinted && !showingSolution && retry == nil && !retrying }
    private var done: Bool { session.studyAnswered && !retrying && !showingHint }
    private var played: Move? { retry ?? session.studyAnswer.flatMap { prompt.position.parse($0) } }
    private var visible: Position {
        guard done, let played else { return prompt.position }
        return prompt.position.playing(played)
    }

    var body: some View {
        let action: ((Move) -> Void)? = !done && enabled ? { submit($0) } : nil
        let turn = TrainingTurn(id: serial.uuidString, position: visible, phase: done ? .feedback : .answer,
                                showingHint: showingHint, play: action)
        TrainingLayout(inspectorWidth: TrainingInspector.practice, practice: true, physical: turn) {
            ChessBoard(position: visible, side: prompt.position.turn, highlight: done ? played : nil,
                       replayPly: done && played != nil ? 1 : 0,
                       hintSquare: showingHint ? prompt.answers.first?.from : nil, play: action)
        } inspector: {
            VStack(alignment: .leading, spacing: 14) {
                if done {
                    let correct = played.map { prompt.answers.contains($0) } ?? false
                    Text(correct ? "Line recalled" : played == nil ? "Line revealed" : "Different move")
                        .font(.trainingTitle)
                    if let played { Text("You played \(prompt.position.san(played))") }
                    Text("Saved · " + prompt.answers.map { prompt.position.san($0) }.joined(separator: " or "))
                        .foregroundStyle(Desk.accent)
                    Text(hinted ? "Hint used · Your review is due tomorrow." :
                            retry != nil ? "Retry · Your first answer stands." :
                            "This checks recall of your line. Move quality is separate.")
                        .font(.callout).foregroundStyle(Desk.muted)
                    ThreatControls()
                    if let study = library.practice.studies.first(where: { $0.id == prompt.studyID }) {
                        let note = study.nodes.first { $0.id == prompt.path }?.note ?? ""
                        if !note.isEmpty { Text(note) }
                        StudyLink(library: library, seed: study, side: prompt.position.turn,
                                  resumePath: prompt.path, label: "Open study")
                    }
                    Divider()
                    HStack {
                        Button("Retry") { showingSolution = true; retrying = true; retry = nil; serial = UUID() }
                            .buttonStyle(DeskButton(wide: true))
                        Button("Next", action: next).buttonStyle(DeskButton(primary: true, wide: true))
                            .keyboardShortcut(.defaultAction)
                            .practiceKey("n", action: next).help("Next (N)")
                    }
                } else {
                    if retrying {
                        TurnHeading(turn: prompt.position.turn)
                        Text("Try the saved line again.").foregroundStyle(Desk.muted)
                        Button("Show first answer") { retrying = false; serial = UUID() }
                    } else if showingHint {
                        TurnHeading(turn: prompt.position.turn)
                        Text("Try moving the highlighted piece. The hint counts as a miss.").foregroundStyle(Desk.muted)
                        Button("Show answer") { showingSolution = true; serial = UUID() }
                    } else if session.focusedStudy {
                        TurnHeading(turn: prompt.position.turn)
                        Text("Play a move you saved for this position.").foregroundStyle(Desk.muted)
                        Button("Reveal · counts as a miss") { save(nil) }
                            .buttonStyle(DeskButton(wide: true))
                        Button("Skip position", action: next).buttonStyle(.plain).foregroundStyle(Desk.muted)
                            .practiceKey("s", action: next).help("Skip position (S)")
                    } else {
                        MixPrompt(turn: prompt.position.turn, hint: { save(nil) }, skip: next)
                    }
                    if !retrying { PreviousPuzzleButton(position: prompt.position) }
                    if failed { Text("Couldn’t save. Pause and reopen this position.").foregroundStyle(Desk.rose) }
                }
            }
        }
        .threatReview(visible, previous: prompt.position, access: done && played != nil ? .feedback : .hidden)
        .onChange(of: session.studyAnswered, initial: true) { clock?.setReady(!session.studyAnswered) }
    }

    private func submit(_ move: Move) {
        guard enabled, !done, prompt.position.legalMoves.contains(move) else { return }
        if retrying || showingHint {
            guard library.sawStudyPath(prompt.studyID, path: prompt.path, moves: [move]) else { failed = true; return }
            retry = move
            retrying = false
            serial = UUID()
        }
        else { save(move) }
    }

    private func save(_ move: Move?) {
        failed = !library.answerStudy(prompt, move: move, session: session, context: physical?.interaction)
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
