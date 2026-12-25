import SwiftUI
import TrainerCore

extension Library {
    var practiceCheckPending: Bool {
        let retry = practice.active?.retry
        return practice.confidencePrompt != nil || practice.active?.run?.pending != nil ||
            (retry?.outcome == nil && retry?.run.pending != nil)
    }

    func finishPracticeSet(seconds: Double = 0) -> Bool {
        guard practice.daily == nil, practice.active != nil, !practiceCheckPending else { return false }
        return edit {
            if $0.answer != nil { $0.advance(seconds: seconds) }
            $0.finish()
        }
    }

    var labCheckPending: Bool {
        lab.current?.waiting != nil || lab.current?.pending != nil
    }

    func dailyTurnComplete(_ session: DailySession, referenceAnswered: Bool) -> Bool {
        switch session.current {
        case .study: practice.daily?.studyAnswered == true
        case .personal: practice.answer != nil && practice.confidencePrompt == nil
        case .ending: lab.current?.finished != nil && !labCheckPending
        case .reference: referenceAnswered
        case nil: false
        }
    }

    // Use the same turn owners as the live board. Only the reference store
    // knows whether an interrupted puzzle already has a saved first answer.
    func finishPausedToday(_ session: DailySession, store: ReferencePuzzleStore = .shared) async -> Bool {
        var answered = false
        if case .reference(let id) = session.current {
            guard let saved = try? await store.dailyReference(id), saved.cursor.pending == nil else { return false }
            answered = saved.cursor.hasFirstAnswer
        }
        guard !Task.isCancelled else { return false }
        return advanceToday(session, seconds: 0, completed: dailyTurnComplete(session, referenceAnswered: answered),
                            finish: true, abandonPendingLab: labCheckPending)
    }
}

/// On Today this replaces setup. Elsewhere keep it above the workspace so
/// the reason for hidden openings and the way back to practice stay together.
struct PausedPractice: View {
    let library: Library
    @Binding var training: Bool
    var banner: Page?
    @Environment(\.openLab) private var openLab
    @State private var confirming = false
    @State private var finishing = false
    @State private var failed = false

    private var daily: DailySession? { library.practice.daily }
    private var set: PracticeSet? { daily == nil ? library.practice.active : nil }
    private var ending: LabRun? { daily == nil && set == nil ? library.lab.current : nil }
    private var complete: Bool {
        if let daily { return daily.finished }
        if let set { return set.current == nil && !set.needsMore }
        return ending?.finished != nil && !library.labCheckPending
    }

    private var title: String {
        if ending != nil { return complete ? "Endgame complete" : "Endgame paused" }
        if complete { return "Session complete" }
        return daily != nil ? "Daily practice paused" : "Practice paused"
    }

    private var resumeTitle: String {
        if ending != nil { return complete ? "View endgame review" : "Resume endgame" }
        return complete ? "View summary" : "Resume practice"
    }

    private var detail: String {
        if banner == .games && !library.showsOpeningNames {
            if set != nil, library.lab.current != nil { return "Close both sessions to see opening names." }
            return complete ? "Choose Done to see opening names." : "Finish practice to see opening names."
        }
        if let daily { return "\(Desk.count(daily.completed, "position")) completed" }
        if let set {
            if set.unlimited || set.ongoingPuzzles { return "\(Desk.count(set.reviewed, "decision")) reviewed" }
            return "\(set.cursor) of \(set.items.count) reviewed"
        }
        return complete ? "Your ending is ready to review." : "Your board is saved."
    }

    var body: some View {
        Group {
            if banner != nil {
                HStack(spacing: 12) {
                    heading
                    Text(detail).foregroundStyle(Desk.muted)
                    Spacer(minLength: 0)
                    finishButton
                    resume
                }
                .padding(.horizontal, 20).padding(.vertical, 9)
                .background(Desk.accent.opacity(0.08))
                .overlay(alignment: .bottom) { Divider() }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    heading
                    Text(detail).foregroundStyle(Desk.muted)
                    if let set, !set.unlimited, !set.ongoingPuzzles {
                        ProgressView(value: Double(set.cursor), total: Double(max(1, set.items.count)))
                    }
                    resume
                    finishButton
                }
            }
        }
        .disabled(finishing)
        .alert("Finish this session?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Finish session") { finishing = true }
        } message: {
            if ending != nil || (daily != nil && library.labCheckPending) {
                Text("This ends the current game and stops any pending check. Your saved moves stay in history.")
            } else {
                Text("Saved answers stay in your history. Any unfinished position or draft will close.")
            }
        }
        .task(id: finishing) {
            guard finishing else { return }
            if let daily, !daily.finished {
                if await library.finishPausedToday(daily) { training = true }
                else if !Task.isCancelled { failed = true }
            } else if let daily {
                failed = !library.endToday(daily)
            } else if let ending {
                failed = library.practice.labConfidencePrompt != nil || !library.leaveLab(ending.token, end: true)
            } else if set != nil {
                failed = !library.finishPracticeSet()
            }
            finishing = false
        }
        .alert("Session still open", isPresented: $failed) {
            Button("OK") {}
        } message: {
            Text("Resume practice to finish the current position or complete a pending check.")
        }
    }

    private var heading: some View {
        Label(title, systemImage: complete ? "checkmark.circle" : "pause.circle.fill")
            .font(banner == nil ? .trainingTitle : .headline)
            .foregroundStyle(Desk.accent)
            .accessibilityAddTraits(.isHeader)
    }

    private var resume: some View {
        Button(resumeTitle) {
            if ending != nil { openLab() } else { training = true }
        }
        .buttonStyle(DeskButton(primary: true, wide: banner == nil))
        .keyboardShortcut(banner == nil ? .defaultAction : nil)
    }

    private var finishButton: some View {
        Button(complete ? "Done" : "Finish session…", systemImage: complete ? "checkmark" : "flag.checkered") {
            if complete { finishing = true } else { confirming = true }
        }
        .buttonStyle(DeskButton(wide: banner == nil))
    }
}
