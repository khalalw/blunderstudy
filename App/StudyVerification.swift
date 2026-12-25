import SwiftUI
import TrainerCore

struct StudyVerificationTools: View {
    let library: Library
    let study: Study
    let item: LibraryGame?
    let side: BoardPerspective
    @State private var selected: StudyVerificationMode?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Check this position").font(.headline)
            Text("Verify locally and try the position once. Your study and review dates stay unchanged.")
                .font(.callout).foregroundStyle(Desk.muted)
            Button("Tactical puzzle", systemImage: "puzzlepiece") { selected = .tactical }
                .buttonStyle(DeskButton(wide: true))
            Button("Practical decision", systemImage: "arrow.triangle.branch") { selected = .practical }
                .buttonStyle(DeskButton(wide: true))
        }
        .workspaceDestination(item: $selected) { mode in
            if let position = study.position(in: item) {
                VerificationBoard(library: library, studyID: study.id, path: study.path, initial: position,
                                  side: side, mode: mode)
            }
        }
    }
}

private struct VerificationBoard: View {
    let library: Library
    let studyID: UUID
    let path: [String]
    let initial: Position
    let side: BoardPerspective
    let mode: StudyVerificationMode
    @Environment(LocalEngine.self) private var engine
    @Environment(\.isEnabled) private var enabled
    @Environment(\.closeWorkspace) private var dismiss
    @State private var start: StudyVerification?
    @State private var current: StudyVerification?
    @State private var checking: Task<Void, Never>?
    @State private var problem: String?
    @State private var serial = UUID()

    private var available: Bool {
        if let current { return library.canShowVerification(current, engine: engine) }
        guard let source = library.practice.studies.first(where: { $0.id == studyID }) else { return false }
        return source.path == path && library.canBrowse(source) && library.canPreviewLab(initial)
    }

    var body: some View {
        if available {
            let board = current?.position ?? initial
            let done = current?.feedback != nil
            let action: ((Move) -> Void)? = enabled && !done && checking == nil && current != nil ? { play($0) } : nil
            let physical = TrainingTurn(id: serial.uuidString, position: board,
                                        phase: done ? .feedback : action == nil ? .checking : .answer, play: action)
            TrainingLayout(inspectorWidth: 320, physical: physical) {
                ChessBoard(position: board, side: side, highlight: current?.previous, play: action)
            } inspector: {
                VStack(alignment: .leading, spacing: 16) {
                    WorkspaceBackButton(action: close)
                    if let current, let feedback = current.feedback {
                        VerifiedFeedback(feedback: feedback, source: current.source)
                        ThreatControls()
                        Button("Try again") { currentRetry() }
                            .buttonStyle(DeskButton(wide: true)).keyboardShortcut(.defaultAction)
                    } else if checking != nil {
                        ProgressView(current == nil ? "Checking this position…" : "Checking your move…")
                        Button("Cancel check") { stop(); problem = "Check canceled." }
                            .buttonStyle(DeskButton(wide: true))
                    } else {
                        if let problem { Text(problem).foregroundStyle(Desk.muted) }
                        if let current {
                            TurnHeading(turn: board.turn)
                            if current.ply > 0 { Text("Continue from the reply.").foregroundStyle(Desk.muted) }
                            Button("Reveal line") { play(nil) }.buttonStyle(DeskButton(wide: true))
                        } else if problem != nil {
                            Button("Check again") { prepare() }.buttonStyle(DeskButton(wide: true))
                        }
                    }
                }
            }
            .threatReview(board, previous: current?.previousPosition,
                          access: current?.feedback?.played == nil ? .hidden : .review)
            .onAppear { if current == nil, checking == nil, problem == nil { prepare() } }
            .onDisappear { stop() }
            .onChange(of: enabled) { if !enabled { stop(); problem = "Check paused. Try again when ready." } }
        } else {
            VStack(spacing: 12) {
                Text("The study or engine changed, or this position is reserved for practice.")
                WorkspaceBackButton("Back to study", action: close)
            }
        }
    }

    private func close() { stop(); dismiss() }
    private func stop() {
        checking?.cancel()
        checking = nil
        serial = UUID()
    }

    private func currentRetry() {
        current = start
        problem = nil
        serial = UUID()
    }

    private func prepare() {
        guard enabled, checking == nil else { return }
        problem = nil
        let request = serial
        checking = Task {
            defer { if serial == request { checking = nil; serial = UUID() } }
            do {
                let value = try await library.verifyStudy(studyID, path: path, mode: mode, engine: engine)
                guard !Task.isCancelled, serial == request else { return }
                start = value
                current = value
                if value == nil {
                    problem = "No reliable exercise of this kind was found. Choose another position or try the other check."
                }
            } catch { if !Task.isCancelled, serial == request { problem = error.localizedDescription } }
        }
    }

    private func play(_ move: Move?) {
        guard enabled, checking == nil, let run = current, run.feedback == nil else { return }
        problem = nil
        let request = serial
        checking = Task {
            defer { if serial == request { checking = nil; serial = UUID() } }
            do {
                let next = try await library.answerVerification(run, move: move, engine: engine)
                guard !Task.isCancelled, serial == request else { return }
                current = next
            } catch { if !Task.isCancelled, serial == request { problem = error.localizedDescription } }
        }
    }
}

struct VerifiedFeedback: View {
    let feedback: StudyVerification.Feedback
    let source: String

    var body: some View {
        Text(feedback.title).font(.trainingTitle)
        if let played = feedback.played { Text("You played " + played) }
        Text("Checked line").bold()
        Text(feedback.solution).font(.body.monospaced()).foregroundStyle(Desk.accent)
        if !feedback.alternatives.isEmpty {
            Text("Also accepted · " + feedback.alternatives.joined(separator: ", "))
        }
        Text(feedback.explanation)
        Text(source).font(.callout).foregroundStyle(Desk.muted)
    }
}
