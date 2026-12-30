import SwiftUI
import TrainerCore

@MainActor struct TodayResources: DynamicProperty {
    @Environment(LocalEngine.self) private var engine: LocalEngine?
    @AppStorage("examples.lower") private var low = 1000
    @AppStorage("examples.upper") private var high = 1600
    @State var shelf = ReferenceShelf()

    var range: ClosedRange<Int> { min(low, high)...max(low, high) }
    var engineAvailable: Bool { engine?.url != nil }
    var linked: Set<String> { Set(shelf.sources.filter { (try? $0.checkFile()) != nil }.map(\.id)) }
}

struct TodayPractice: View {
    let library: Library
    let session: DailySession
    let close: () -> Void
    @State private var lookahead = DailyLookahead()
    // Reference turns save the first answer but no proof of a solution view.
    // A resumed session without that evidence keeps the card hidden.
    @State private var shownReferences = Set<UUID>()

    var body: some View {
        Group {
            if session.finished {
                DailyRecap(library: library, session: session, close: close, shownReferences: shownReferences)
            } else {
                TodayTurn(library: library, session: session, close: close, lookahead: lookahead, shownReferences: $shownReferences)
                    .id(session.nextID)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Desk.base)
        .navigationTitle("Daily practice")
        .onDisappear { lookahead.cancel() }
    }
}

private struct TodayTurn: View {
    let library: Library
    let session: DailySession
    let close: () -> Void
    let lookahead: DailyLookahead
    @Binding var shownReferences: Set<UUID>
    var resources = TodayResources()
    @AppStorage(TodayOptions.includeStudiesKey) private var includeStudies = true
    @State private var reference: DailyReference?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        if session.current != nil && !loading {
            DailyBoard(library: library, session: session, sources: resources.shelf.sources,
                       reference: reference, close: close, lookahead: lookahead, shownReferences: $shownReferences)
                .id(session.current)
        } else {
            VStack(spacing: 16) {
                if failed {
                    Text("Couldn’t open this position. Your earlier practice is saved.")
                    HStack {
                        Button("Try again") { failed = false; retry += 1 }
                        Button("Skip position") { library.advanceToday(session, seconds: 0, completed: false) }
                    }
                } else {
                    ProgressView("Choosing a position…")
                }
                Button("Pause", action: close).keyboardShortcut("p")
            }
            .task(id: retry) { await prepare() }
            .id(session.current)
        }
    }

    private var loading: Bool {
        if case .reference = session.current { return reference == nil }
        return false
    }

    private func prepare() async {
        resources.shelf.load()
        do {
            if case .reference(let id) = session.current {
                guard let saved = try await ReferencePuzzleStore.shared.dailyReference(id) else { throw LabError.changed }
                if !Task.isCancelled { reference = saved }
            } else {
                let ready = try await library.nextToday(session, linked: resources.linked, range: resources.range,
                                                        includeStudies: includeStudies, lookahead: lookahead)
                if !ready && !Task.isCancelled { failed = true }
            }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

/// The session clock includes feedback. The decision clock starts only
/// when input is possible, and continues across manual setup replays.
@MainActor
final class DecisionClock {
    private var active = false
    private var ready = false
    private var awaitingSync = false
    private var accumulated: Double = 0
    private var since: Double?
    private let uptime: () -> Double
    var recall: PuzzleRecall?
    private var now: Double { recall?.uptime(at: uptime()) ?? uptime() }
    var delta: Double { accumulated + (since.map { max(0, now - $0) } ?? 0) }

    init(uptime: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
    }

    func setReady(_ ready: Bool) {
        self.ready = ready
        if !ready { since = nil; accumulated = 0 }
        else if active && !awaitingSync && since == nil { since = now }
    }

    /// The same decision can survive several lifts or reconnections. Retain
    /// thinking time before each interruption until the next saved checkpoint.
    func setAwaitingSync(_ waiting: Bool) {
        guard awaitingSync != waiting else { return }
        awaitingSync = waiting
        accumulated = delta
        since = active && ready && !waiting ? now : nil
    }

    func checkpoint(active: Bool) {
        self.active = active
        accumulated = 0
        since = active && ready && !awaitingSync ? now : nil
    }
}

extension EnvironmentValues {
    @Entry var decisionClock: DecisionClock?
}

/// Keep one active clock for the whole turn, including feedback. Child
/// controls still own move latency and scoring. Loading runs outside this view.
private struct DailyBoard: View {
    let library: Library
    let session: DailySession
    let sources: [ReferenceSource]
    let reference: DailyReference?
    let close: () -> Void
    let lookahead: DailyLookahead
    @Binding var shownReferences: Set<UUID>
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var enabled
    @Environment(OnlinePlay.self) private var online: OnlinePlay?
    @Environment(\.analysisHold) private var hold
    @Environment(\.trainingBoard) private var trainingBoard
    @State private var clock = DecisionClock()
    @State private var started: TimeInterval?
    @State private var confirming = false
    @State private var referenceDone = false
    @State private var referenceChecking: Bool?
    @State private var retryingReference = false
    @State private var failed = false

    @Environment(\.puzzleRecall) private var recall
    private var uptime: TimeInterval { recall?.uptime() ?? ProcessInfo.processInfo.systemUptime }
    private var delta: Double { started.map { max(0, uptime - $0) } ?? 0 }
    private var mayFinish: Bool {
        !library.practiceCheckPending && (!library.practice.dailyOwnsLab || library.practice.labConfidencePrompt == nil) &&
            !(referenceChecking ?? (reference?.cursor.pending != nil))
    }

    private var complete: Bool {
        library.dailyTurnComplete(session, referenceAnswered: referenceDone || reference?.cursor.hasFirstAnswer == true)
    }

    // A saved first answer still counts in the recap while a retry is unfinished.
    private var answeredPosition: Bool {
        if case .personal = session.current { return library.practicePositionAnswered }
        return complete && !retryingReference
    }

    private var previewRequest: PracticeSnapshot? {
        guard phase == .active, enabled, online?.locked != true, hold == nil || hold == .unknown,
              answeredPosition, !timeUp, !failed else { return nil }
        return library.practiceSnapshot
    }

    private var timeUp: Bool { !session.unlimited && session.elapsed + delta >= Double(session.minutes * 60) }

    var body: some View {
        board
            .disabled(failed)
            .onChange(of: previewRequest, initial: true) { _, request in
                if request != nil { lookahead.prepare(library) }
                else { lookahead.cancel() }
            }
            .environment(\.blindMix, true)
            .environment(\.decisionClock, clock)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let clock = timeUp ? "  ·  Finish this position" : ""
                        let review = complete && session.isScheduledReview ? "  ·  Scheduled review" : ""
                        let current = session.results.count + 1
                        let estimate = session.unlimited || current > session.count ? "" : " of about \(session.count)"
                        let number = Text("\(current)").fontWeight(.semibold).foregroundStyle(Color.primary)
                        Text("Position \(number)\(estimate)\(review)\(clock)")
                            .font(.body.weight(.medium)).monospacedDigit()
                            .foregroundStyle(Desk.muted)
                    }
                }
                .boardToolbarStyle()
                TrainingToolbar(canFinish: mayFinish, complete: answeredPosition && timeUp, finish: {
                    if answeredPosition && timeUp { advance(finish: true) } else { confirming = true }
                }, togglePause: pause)
            }
            .confirmSessionEnd(isPresented: $confirming, pendingCheck: library.dailyLabCheckPending) { advance(finish: true) }
            .alert("Couldn’t save practice. Try again.", isPresented: $failed) { Button("OK") {} }
            .analysisHost("Back to practice")
            .onChange(of: trainingBoard?.awaitingSync == true, initial: true) { _, waiting in
                clock.setAwaitingSync(waiting)
            }
            .onChange(of: phase, initial: true) { _, value in
                clock.recall = recall
                if value == .active {
                    if started == nil { started = uptime; clock.checkpoint(active: true) }
                } else if saveTime() { started = nil }
            }
            .task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    if started != nil && recall?.opened == nil { _ = saveTime() }
                }
            }
    }

    @ViewBuilder private var board: some View {
        switch session.current {
        case .study:
            if let prompt = library.studyPrompt {
                StudyReviewBoard(library: library, session: session, prompt: prompt,
                                 answer: { answerStudy(prompt, move: $0) }, next: { advance() })
            } else {
                Button("Study unavailable · Skip") { advance() }
            }
        case .personal:
            if let set = library.practice.active {
                SessionView(library: library, session: set, mixNext: { advance() }, close: pause)
            }
        case .ending:
            if let run = library.lab.current {
                LabSession(library: library, run: run, dailyCheckpoint: saveTime, dailyNext: { advance() }, close: pause)
            }
        case .reference(let id):
            if let reference {
                ReferenceTurn(seed: reference.puzzle, sources: sources, remaining: 1, directed: false,
                              reason: session.reason, leave: pause, next: { advance(previous: $0) }, invitation: reference.invitation,
                              daily: reference, turnID: id, answered: { referenceDone = true },
                              checking: { referenceChecking = $0 }, retrying: { retryingReference = $0 },
                              solutionShown: { shownReferences.insert(id) })
            }
        case nil: EmptyView()
        }
    }

    private func saveTime() -> Bool {
        guard library.checkpointToday(session, seconds: delta, playableSeconds: clock.delta)
        else { failed = true; return false }
        resetTime()
        return true
    }

    // A recalled move can install a new turn immediately. Include the last
    // interval in that same save so it counts toward the session limit.
    private func answerStudy(_ prompt: StudyPrompt, move: Move?) -> Bool {
        guard library.answerStudy(prompt, move: move, session: session, context: trainingBoard?.interaction,
                                  seconds: delta, playableSeconds: clock.delta) else { return false }
        resetTime()
        return true
    }

    private func resetTime() {
        clock.checkpoint(active: phase == .active)
        started = phase == .active ? uptime : nil
    }

    private func pause() {
        guard saveTime() else { return }
        if case .ending = session.current, let run = library.lab.current, !library.leaveLab(run.token, end: false) { return }
        started = nil
        close()
    }

    private func advance(finish: Bool = false, previous: PreviousPuzzle? = nil) {
        guard !finish || mayFinish else { return }
        let reviewed: PreviousPuzzle?
        switch session.current {
        case .ending: reviewed = library.lab.current.flatMap { PreviousPuzzle(ending: $0) }
        case .study: reviewed = PreviousPuzzle(study: library)
        default: reviewed = previous
        }
        guard library.advanceToday(session, seconds: delta, completed: complete, finish: finish,
                                   abandonPendingLab: finish && library.dailyLabCheckPending, lookahead: lookahead) else {
            failed = true
            return
        }
        if !finish, let reviewed { recall?.previous = reviewed }
        started = nil
    }
}
