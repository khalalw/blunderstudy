import SwiftUI
import TrainerCore

enum ThinkingLabels {
    static func move(_ index: Int) -> String {
        switch index {
        case 0: "Move"
        case 1: "Reply"
        case 2: "Follow-up"
        default: index.isMultiple(of: 2) ? "Follow-up \(index / 2)" : "Reply \((index + 1) / 2)"
        }
    }

    static func total(_ index: Int) -> String {
        switch index {
        case 0: "Sound first moves"
        case 1: "Sound replies"
        case 2: "Sound follow-ups"
        case 3: "Sound second replies"
        default: "Sound second follow-ups"
        }
    }

    static func conditions(_ draft: ThinkingDraft) -> String {
        let display = draft.recordedDisplay == .blind ? "Hidden board" : draft.recordedDisplay.rawValue
        let peek = draft.peeked.map { $0 ? "Peeked" : "No peek" } ?? "Peek not recorded"
        return "\(display) · \(draft.lineLimit) half-moves · \(peek)"
    }
}

struct ThinkingFeedback: View {
    let library: Library
    let decision: Decision
    let answer: ThinkingAttempt
    let next: (() -> Void)?
    @Environment(LocalEngine.self) private var engine
    @State private var line: [String]?
    @State private var comparisonFrom: Int?
    @State private var step = 1
    @State private var playback: UUID?
    @State private var checking = false
    @State private var request = 0
    @State private var stopped = false

    private var draft: ThinkingDraft { answer.draft }
    private var root: Position { decision.position }
    private var study: MomentStudy? {
        guard case let .game(id, ply) = answer.exercise else { return nil }
        return library.analyses[id]?.moment(at: ply)
    }

    var body: some View {
        let replay = Replay(position: root, line: line ?? draft.line, step: step, limit: 255, comparisonFrom: comparisonFrom)
        TrainingLayout(inspectorWidth: TrainingInspector.thinking) {
            ChessBoard(position: replay.position, side: root.turn, highlight: replay.highlight, replayPly: replay.current, inspectPieces: true)
                .environment(\.playingSolution, playback != nil)
        } inspector: {
            VStack(alignment: .leading, spacing: 13) {
                replay.controls($step, playback: $playback)
                ThreatControls()
                if let next {
                    Button(library.practiceSetAnswered ? "Done" : "Continue", action: next)
                        .buttonStyle(DeskButton(primary: true, wide: true))
                        .keyboardShortcut(.defaultAction)
                }
                if let summary = library.firstMoveSummary(answer.id) {
                    Text(summary).font(.callout).foregroundStyle(.secondary)
                }
                Text("Your line").font(.title2.bold())
                if answer.mode == .calculation {
                    Text(ThinkingLabels.conditions(draft)).font(.callout).foregroundStyle(Desk.muted)
                }
                if let frames = root.replay(draft.line) {
                    ForEach(frames.indices, id: \.self) { index in
                        let result = answer.checks[index]
                        let name = ThinkingLabels.move(index)
                        Button { show(draft.line, at: index + 1) } label: {
                            HStack {
                                Text(name).foregroundStyle(Desk.muted)
                                Text(frames[index].san).monospaced().bold()
                                Spacer()
                                Text(result?.grade == .sound ? "Sound" : result?.grade == .miss ? "Costly" :
                                    result == nil ? "Unchecked" : "Unclear")
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if let result {
                            let prefix = Array(draft.line.prefix(index))
                            let board = index == 0 ? root : frames[index - 1].position
                            if let best = board.parse(result.best) {
                                let label = best == frames[index].move ? "Replay best line" : "Compare with \(board.san(best))"
                                Button(label, systemImage: "play.fill") {
                                    show(prefix + result.bestLine, at: index)
                                    comparisonFrom = index
                                    playback = UUID()
                                }.buttonStyle(QuietButton()).font(.callout)
                            }
                        }
                    }
                }
                if checking {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Checking with Stockfish…")
                        Spacer()
                        Button("Stop") { stopped = true; request += 1 }
                    }
                } else if answer.checks.count < draft.line.count || study == nil {
                    Text(engine.url == nil ? "Connect Stockfish to finish checking this line." :
                        "Your answer is saved. You can finish checking it in Thinking history.")
                        .foregroundStyle(Desk.muted).font(.callout)
                    Button("Check line") { stopped = false; request += 1 }.disabled(engine.url == nil)
                }
                Divider()
                notes
                if let study {
                    Divider()
                    MomentEvidence(board: root, study: study) { show($0, at: 1) }
                }
            }
        }
        .threatReview(replay.position, previous: replay.previous ?? decision.previous,
                      access: next != nil ? .feedback(for: decision, in: library) : .review)
        .onAppear { library.displayedFeedback(answer.id) }
        .onChange(of: answer.checks[0]?.grade, initial: true) { _, grade in
            if next != nil, grade != nil { library.displayedSkillFeedback(answer.id) }
        }
        .task(id: request) {
            guard !stopped, request != 0 || next != nil else { checking = false; return }
            checking = true
            do { try await library.checkThinking(answer.id, using: engine) }
            catch { /* Keep any completed checks and offer to resume. */ }
            if !Task.isCancelled { checking = false }
        }
    }

    private func show(_ moves: [String], at ply: Int) {
        if moves != draft.line { library.displayedFeedback(answer.id, solution: true) }
        playback = nil
        comparisonFrom = nil
        line = moves
        step = ply
    }

    @ViewBuilder private var notes: some View {
        if let call = draft.call, let time = draft.callSeconds {
            Text("\(call.rawValue) after \(time, specifier: "%.1f") s").bold()
        }
        HStack {
            Text("\(draft.seconds, specifier: "%.1f") s used\(answer.overBudget ? " · Over budget" : "")")
            if let confidence = draft.confidence { Text("·  \(confidence)% confident") }
        }
        if !draft.candidates.isEmpty {
            let moves = draft.candidates.compactMap(root.parse).map(root.san)
            Text("Considered \(moves.joined(separator: ", "))")
        }
        if !draft.note.isEmpty { Text(draft.note).textSelection(.enabled) }
        if case .sample = decision.exercise {
            Text(decision.source).foregroundStyle(Desk.muted)
        } else {
            PracticeGameLink(library: library, gameID: decision.exercise.gameID, ply: decision.ply,
                             playback: $playback, backTitle: next == nil ? "Back to attempt" : "Back to practice")
        }
        Button("Played in the game · \(root.san(decision.example))") { show([decision.example.uci], at: 1) }
        if case let .game(id, ply) = answer.exercise, let item = library.gamesByID[id],
           let comparison = MomentReport(item: item, analysis: library.analyses[id]).comparison(at: ply) {
            Text(comparison).font(.callout).foregroundStyle(Desk.muted)
        }
    }
}

struct ThinkingTotals: View {
    let answers: [ThinkingAttempt]
    private func count(_ rows: [ThinkingAttempt], at index: Int) -> String {
        let grades = rows.compactMap { $0.checks[index]?.grade }
        return "\(grades.filter { $0 == .sound }.count) of \(grades.count) graded"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(answers.count) decision\(answers.count == 1 ? "" : "s") · \(answers.reduce(0) { $0 + $1.draft.seconds }, specifier: "%.0f") s used")
                .font(.headline)
            ForEach(ThinkingGroup.groups(answers)) { group in
                if let first = group.answers.first {
                    Divider()
                    Text(group.mode == .recognition ? "Recognition" : ThinkingLabels.conditions(first.draft)).bold()
                    Text("\(group.answers.count) decision\(group.answers.count == 1 ? "" : "s")")
                        .font(.callout).foregroundStyle(Desk.muted)
                    ForEach(0..<group.lineLimit, id: \.self) { index in
                        if group.answers.contains(where: { $0.draft.line.indices.contains(index) }) {
                            let label = ThinkingLabels.total(index)
                            let grades = group.grades(at: index)
                            let score = "\(grades.sound) of \(grades.graded) graded"
                            LabeledContent(label, value: score).accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(label), \(score)")
                        }
                    }
                }
            }
            if answers.contains(where: { $0.draft.confidence != nil }) {
                Divider()
                Text("Confidence in the first move").bold()
            }
            ForEach([50, 75, 90], id: \.self) { confidence in
                let rows = answers.filter { $0.draft.confidence == confidence }
                if !rows.isEmpty {
                    let score = count(rows, at: 0)
                    LabeledContent("\(confidence)%", value: score).accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(confidence)% confident, \(score) sound")
                }
            }
            Text("Ungraded moves stay out of these counts. Reopen a line in Progress to finish checking it.")
                .font(.callout).foregroundStyle(Desk.muted)
        }
    }
}

struct ThinkingHistory: View {
    let library: Library
    @Environment(\.closeWorkspace) private var dismiss
    @State private var selection: UUID?
    var body: some View {
        let answers = library.practice.thoughts.filter {
            !library.isDisputed($0.exercise) && !library.practice.mixedDisputed($0.exercise)
        }
        VStack(alignment: .leading) {
            HStack(spacing: 12) {
                WorkspaceBackButton(selection == nil ? "Back" : "All decisions") {
                    if selection != nil { selection = nil } else { dismiss() }
                }
                Text("Thinking history").font(.title2.bold())
            }.padding()
            if let answer = answers.first(where: { $0.id == selection }),
               let decision = Decision(answer.exercise, library: library.gamesByID) {
                ThinkingFeedback(library: library, decision: decision, answer: answer, next: nil).id(answer.id)
            } else {
                List {
                    ThinkingTotals(answers: answers).padding(.vertical)
                    ForEach(answers.reversed()) { answer in
                        Button { selection = answer.id } label: {
                            HStack {
                                Text(answer.submitted, format: .dateTime.month().day().hour().minute())
                                VStack(alignment: .leading) {
                                    Text(answer.mode.rawValue)
                                    if answer.mode == .calculation {
                                        Text(ThinkingLabels.conditions(answer.draft)).font(.callout).foregroundStyle(Desk.muted)
                                    }
                                }
                                Spacer()
                                Text(answer.draft.call?.rawValue ?? "\(answer.draft.line.count) half-moves")
                                Text("\(answer.draft.seconds, specifier: "%.1f") s").monospacedDigit()
                                Image(systemName: "chevron.right")
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
