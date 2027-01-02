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

    var dailyLabCheckPending: Bool { practice.dailyOwnsLab && labCheckPending }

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
                            finish: true, abandonPendingLab: dailyLabCheckPending)
    }

    var hasPausedPractice: Bool {
        if let daily = practice.daily { return !daily.finished }
        return practice.active != nil && !practiceSetAnswered
    }
}

extension EnvironmentValues {
    @Entry var savedPracticePresented: Binding<Bool> = .constant(false)
}

/// Shown for every game while the library gate is closed, even without a known name.
struct HiddenOpening: View {
    let library: Library
    var games = false
    @Environment(\.savedPracticePresented) private var presented

    var body: some View {
        PausedPractice(library: library, training: presented,
                       openingLabel: games ? "Openings hidden during practice" : "Opening hidden")
    }
}

/// The two runs can be paused independently. Offer the relevant way back,
/// without loading a report or exposing the board the player needs to solve.
struct PracticeHold: View {
    let library: Library
    let title: String
    var explanation = "Finish practice to see moves and grades without giving away an answer."
    var includesLab = true
    @Environment(\.savedPracticePresented) private var training

    var body: some View {
        EmptyPane(title, systemImage: "eye.slash", description: Text(explanation)) {
            HStack(alignment: .top, spacing: 24) {
                if library.practice.hasSavedSession {
                    PausedPractice(library: library, training: training)
                        .frame(width: 248)
                }
                if includesLab, library.standaloneLab != nil {
                    PausedPractice(library: library, training: training, labOnly: true,
                                   primary: !library.practice.hasSavedSession)
                        .frame(width: 248)
                }
            }
        }
    }
}

/// Keep the confirmation and save task mounted after dismissing the popover.
struct PausedPractice: View {
    let library: Library
    @Binding var training: Bool
    var openingLabel: String?
    var labOnly = false
    var primary = true
    @Environment(\.openLab) private var openLab
    @State private var showing = false
    @State private var confirming = false
    @State private var finishing = false
    @State private var failed = false

    private var daily: DailySession? { labOnly ? nil : library.practice.daily }
    private var set: PracticeSet? { !labOnly && daily == nil ? library.practice.active : nil }
    private var ending: LabRun? { daily == nil && set == nil ? library.standaloneLab : nil }
    private var complete: Bool {
        if let daily { return daily.finished }
        if set != nil { return library.practiceSetAnswered }
        return ending?.finished != nil && !library.labCheckPending
    }

    private var title: String {
        if ending != nil { return complete ? "Endgame complete" : "Endgame paused" }
        if complete { return "Session complete" }
        return daily != nil ? "Daily practice paused" : "Practice paused"
    }

    private var resumeTitle: String {
        if ending != nil { return complete ? "View endgame review" : "Resume endgame" }
        if !complete { return "Resume practice" }
        return set?.current == nil ? "View summary" : "View feedback"
    }

    private var reviewed: Int {
        (set?.cursor ?? 0) + (library.practicePositionAnswered ? 1 : 0)
    }

    private var detail: String {
        if let daily { return "\(Desk.count(daily.completed, "position")) completed" }
        if let set {
            if set.unlimited || set.ongoingPuzzles { return "\(Desk.count(set.reviewed, "decision")) reviewed" }
            return "\(reviewed) of \(set.items.count) reviewed"
        }
        return complete ? "Your ending is ready to review." : "Your board is saved."
    }

    var body: some View {
        Group {
            if let openingLabel {
                Button {
                    showing = true
                } label: {
                    Label(openingLabel, systemImage: "eye.slash")
                        .font(.callout).foregroundStyle(Desk.muted)
                        .frame(minHeight: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Why is the opening hidden?")
                .popover(isPresented: $showing) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("You have practice in progress. Opening names stay hidden so they can't give away an answer.")
                            .fixedSize(horizontal: false, vertical: true)
                        actions
                    }
                    .frame(width: 288).padding(16)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Label(title, systemImage: complete ? "checkmark.circle" : "pause.circle.fill")
                        .font(.trainingTitle)
                        .accessibilityAddTraits(.isHeader)
                    Text(detail).foregroundStyle(Desk.muted)
                    if let set, !set.unlimited, !set.ongoingPuzzles {
                        ProgressView(value: Double(reviewed), total: Double(max(1, set.items.count)))
                    }
                    actions
                }
            }
        }
        .disabled(finishing)
        .confirmSessionEnd(isPresented: $confirming, endgame: ending != nil,
                           pendingCheck: ending != nil ? library.labCheckPending : library.dailyLabCheckPending) {
            finishing = true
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
            if !failed, daily == nil { training = false }
            finishing = false
        }
        .alert("Session still open", isPresented: $failed) {
            Button("OK") {}
        } message: {
            Text("Resume practice to finish the current position or complete a pending check.")
        }
    }

    private var actions: some View {
        VStack(spacing: 8) {
            Button(resumeTitle) {
                showing = false
                if ending != nil && openingLabel == nil { openLab() }
                else if library.resumePractice() { training = true }
            }
            .buttonStyle(DeskButton(primary: primary, wide: true))
            .keyboardShortcut(primary && openingLabel == nil ? .defaultAction : nil)
            FinishSessionButton(complete: complete, endgame: ending != nil) {
                showing = false
                if complete { finishing = true } else { confirming = true }
            }
            .fontWeight(.medium)
            .foregroundStyle(Desk.muted)
        }
    }
}
