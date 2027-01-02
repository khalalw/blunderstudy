import SwiftUI
import TrainerCore
import UniformTypeIdentifiers

struct ExampleSettings: View {
    @AppStorage("examples.lower") private var low = 1000
    @AppStorage("examples.upper") private var high = 1600
    @State private var minimum = ""
    @State private var maximum = ""
    private enum Bound { case low, high }
    @FocusState private var editing: Bound?
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Lichess puzzle range").font(.title3.bold())
                Spacer()
                rating("Minimum rating", text: $minimum).focused($editing, equals: .low)
                Text("to").foregroundStyle(Desk.muted)
                rating("Maximum rating", text: $maximum).focused($editing, equals: .high)
                Button("Reset") {
                    minimum = "1000"
                    maximum = "1600"
                    apply()
                    editing = nil
                }.buttonStyle(QuietButton())
            }
            if invalid {
                Text("Enter a range from 0 to 5000, with the lower number first.").foregroundStyle(Desk.accent)
            }
            Text("First attempts adjust difficulty. To go beyond the imported range, widen it here and reimport the CSV.")
                .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { minimum = String(low); maximum = String(high) }
        .onChange(of: editing) { if editing == nil { apply() } }
        .onDisappear { if editing != nil { apply() } }
    }

    private func rating(_ label: String, text: Binding<String>) -> some View {
        TextField(label, text: text)
            .textFieldStyle(.plain).multilineTextAlignment(.center).monospacedDigit()
            .frame(width: 62, height: 28)
            .background(Desk.inset, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Desk.rule))
            .accessibilityLabel(label)
            .onSubmit { apply(); if !invalid { editing = nil } }
    }

    private func apply() {
        guard let a = Int(minimum), let b = Int(maximum), a >= 0, a <= b, b <= 5000 else {
            invalid = true
            return
        }
        invalid = false
        low = a
        high = b
    }
}

struct ExampleResults: View {
    var standalone = false
    var store = ReferencePuzzleStore.shared
    @State private var report: ExampleSummary?
    @State private var failed = false

    var body: some View {
        Group {
            if let report, report.unreadable == 0, report.previousFirstMoves == 0,
               report.results.values.allSatisfy({ $0.attempted == 0 }) {
                if standalone {
                    EmptyPane("No graded examples yet", systemImage: "scope",
                        description: Text("Try an unfamiliar puzzle in Puzzles or import completed games to see your decision profile."))
                }
            } else {
                scores
            }
        }
        .task {
            do { report = try await store.savedExampleResults() }
            catch { if !Task.isCancelled { failed = true } }
        }
    }

    private var scores: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Unfamiliar examples").font(.headline)
            Text("First tries · All groups · All time · Hints count as misses")
                .foregroundStyle(Desk.muted)
            if let report {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 114), spacing: 16)], spacing: 12) {
                    ForEach(ExampleSkill.allCases.filter { report.results[$0]?.attempted ?? 0 > 0 }) { item in
                        let row = report.results[item]
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.rawValue).foregroundStyle(Desk.muted)
                            Text("\(row?.solved ?? 0) / \(row?.attempted ?? 0)").font(.title3.monospacedDigit())
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(item.rawValue), \(row?.solved ?? 0) of \(row?.attempted ?? 0) solved")
                    }
                }
                if report.previousFirstMoves > 0 {
                    Text("Includes \(Desk.count(report.previousFirstMoves, "single decision")). Imported combinations now require the full line.")
                        .font(.caption).foregroundStyle(Desk.muted)
                }
                if report.unreadable > 0 { Text("Some saved records could not be read.") }
            } else if failed { Text("Couldn’t load local results.") }
            else { ProgressView().controlSize(.small) }
        }.deskPanel(14)
    }
}

/// A supply revision can arrive with the end of a batch. Give that result one
/// final draw without letting unrelated background updates restart the wait.
enum PuzzleWait: Equatable {
    case idle, waiting(Int), finalDraw

    enum Action { case none, draw, exhausted }

    mutating func update(revision: Int, requested: Bool) -> Action {
        switch self {
        case .idle: return .none
        case .waiting(let previous) where previous != revision:
            self = requested ? .waiting(revision) : .finalDraw
            return .draw
        case .waiting where requested: return .none
        default:
            self = .idle
            return .exhausted
        }
    }
}

private enum FocusedPractice: String, CaseIterable {
    case mix = "Mix everything"
    case skill = "By skill"
    case mixed = "Mixed decisions"
    case personal = "Personal puzzles"
}

struct PuzzleSetup<BySkill: View>: View {
    let library: Library
    let busy: Bool
    let startMix: () -> Void
    let startPersonal: () -> Void
    let startSet: (Int, Bool) -> Void
    var backToPractice: (@MainActor () -> Void)?
    @ViewBuilder let bySkill: () -> BySkill
    @State private var choice = FocusedPractice.mix

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                if let backToPractice { WorkspaceBackButton("Practice", action: backToPractice).disabled(busy) }
                Text("Puzzles").font(.displayTitle)
                Spacer()
                TrainingInputMenu()
            }
            SegmentedChoice(title: "Puzzle mode", selection: $choice,
                            options: FocusedPractice.allCases.map { ($0.rawValue, $0) })
                .disabled(busy)
            if choice == .skill {
                bySkill()
            } else if library.practice.active != nil {
                PracticeHold(library: library, title: "Practice in progress",
                             explanation: "Finish practice before starting a new set. You can still try unfamiliar puzzles by skill.",
                             includesLab: false)
                    .padding(.top, 20)
            } else if choice == .mix {
                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Find your move", systemImage: "shuffle").font(.trainingTitle)
                        Text(library.games.isEmpty
                             ? "Try unfamiliar positions from the included puzzles or your local collections. No setup needed."
                             : "Mix eligible decisions from your games with unfamiliar puzzles. You won’t know the goal in advance.")
                            .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Start mix") {
                        guard !busy, !library.practice.hasSavedSession else { return }
                        startMix()
                    }
                    .buttonStyle(DeskButton(primary: true)).disabled(busy)
                    .keyboardShortcut(.defaultAction)
                }.deskPanel()
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { clock in
                    if choice == .mixed {
                        MixedLaunch(library: library, now: clock.date, start: startPersonal)
                    } else {
                        PuzzleCard(library: library, now: clock.date, start: startSet)
                    }
                }
                .disabled(busy).deskPanel()
            }
        }.padding(.horizontal, 24).padding(.vertical, 16)
    }
}

struct ExampleHub: View {
    @Environment(\.puzzleRecall) private var recall
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var enabled
    @Environment(OnlinePlay.self) private var online: OnlinePlay?
    let library: Library
    let playing: (Bool) -> Void
    let startPersonal: () -> Void
    var todayExclusions: [Exercise]? = nil
    var backToPractice: (@MainActor () -> Void)?
    @Environment(\.analysisHold) private var hold
    @Environment(LocalEngine.self) private var engine
    @Environment(PuzzleRefill.self) private var refill
    @AppStorage("examples.lower") private var low = 1000
    @AppStorage("examples.upper") private var high = 1600
    @State private var source: ExampleSource? = .all
    @State private var skill: ExampleSkill?
    @AppStorage("examples.combinations") private var combinations = false
    private var combinationsOnly: Bool { combinations && source != .collection }
    @State private var focus: ExampleFocus?
    @State private var counts = [ExampleSkill: Int]()
    @State private var shelf = ReferenceShelf()
    @State private var answeredMix: UUID?
    @State private var upcomingMix: MixPreview?
    @State private var waitingForMix: UUID?
    @State private var mixing = false
    @State private var previous = [Exercise]()
    @State private var personal: UUID?
    @State private var selected: ExampleInvitation?
    @State private var upcomingExample: (request: ExampleRequest, task: Task<ExamplePreview?, Never>)?
    @State private var reason = ""
    @State private var job: Task<Void, Never>?
    @State private var wait = PuzzleWait.idle
    @State private var checking = false
    @State private var notice: String?
    @State private var recovered = false
    @State private var imported = 0
    @State private var partial = false
    @State private var hasFiles = false
    @State private var confirm = false
    @State private var ending = false
    private let store = ReferencePuzzleStore.shared
    private var range: ClosedRange<Int> { min(low, high)...max(low, high) }
    private var blocked: Bool {
        hold != nil || (source == .collection && engine.url == nil) || library.gameAnalysisActive ||
            library.practice.hasSavedSession || library.labBlocksOtherPractice
    }
    private var canPrepare: Bool {
        guard let source else { return false }
        return refill.canRequest(skill, source: source, combinationsOnly: combinationsOnly)
    }
    private var busy: Bool { job != nil || wait != .idle }

    private typealias ExamplePreview = (history: ReferenceExposure, pool: ExampleCandidates?)

    private struct ExampleRequest: Equatable {
        let turn: UUID
        let snapshot: PracticeSnapshot
        let range: ClosedRange<Int>
    }

    private var exampleRequest: ExampleRequest? {
        guard !mixing, let selected, enabled, phase == .active, online?.locked != true,
              hold == nil || hold == .unknown else { return nil }
        return ExampleRequest(turn: selected.id, snapshot: library.practiceSnapshot, range: range)
    }

    private func prepareExample() async {
        guard !Task.isCancelled else { return }
        upcomingExample = nil
        guard let request = exampleRequest else { return }
        // An early Next can join this read. The view still owns cancellation.
        let task = Task(priority: .utility) { [games = library.games, practice = library.practice, store] () -> ExamplePreview? in
            guard let history = try? await store.exposure(games: games, practice: practice),
                  !Task.isCancelled else { return nil }
            let pool = try? await store.prepareExamples(excluding: history, range: request.range)
            return Task.isCancelled ? nil : (history, pool)
        }
        upcomingExample = (request, task)
        _ = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private var mixRequest: MixPreview.Request? {
        guard mixing, !busy, enabled, phase == .active, online?.locked != true, hold == nil || hold == .unknown,
              !library.practiceCheckPending else { return nil }
        if let personal {
            guard let set = library.practice.active, (set.puzzleSet ?? set.mixed) == personal,
                  library.practice.answer != nil else { return nil }
        } else {
            guard let selected, answeredMix == selected.id else { return nil }
        }
        return library.mixRequest(excluding: previous, range: range, store: store)
    }

    private func prepareMix() async {
        guard !Task.isCancelled else { return }
        upcomingMix = nil
        if waitingForMix == nil, let request = mixRequest {
            let preview = await library.prepareMix(request, store: store)
            guard !Task.isCancelled else { return }
            if request == mixRequest { upcomingMix = preview }
        }
        guard let waitingForMix else { return }
        self.waitingForMix = nil
        guard waitingForMix == (personal ?? selected?.id), phase == .active, enabled, online?.locked != true,
              !library.practiceCheckPending, !busy else { return }
        // SessionView's synchronous Next returned before this draw finished.
        let last = PreviousPuzzle(personal: library)
        advanceMix()
        if let last, personal == nil { recall?.previous = last }
    }

    private var waitAction: (() -> Void)? {
        guard wait != .idle else { return nil }
        return { if job == nil { cancelWait() } }
    }

    var body: some View {
        Group {
            if let personal, let set = library.practice.active, (set.puzzleSet ?? set.mixed) == personal {
                SessionView(library: library, session: set, mixNext: nextMix, close: finish)
                    .id(personal)
                    .disabled(waitingForMix != nil)
            } else if let selected {
                ReferenceTurn(seed: selected.example.puzzle, sources: shelf.sources, remaining: 1, directed: false,
                              reason: reason, leave: finish, next: advance, invitation: selected,
                              cancelWait: waitAction, nextNotice: notice,
                              answered: { if mixing { answeredMix = selected.id } })
                    .id(selected.id)
                    .disabled(job != nil || waitingForMix != nil)
                    .task(id: exampleRequest, priority: .utility) { await prepareExample() }
            } else if mixing || todayExclusions != nil {
                VStack(spacing: 14) {
                    if busy {
                        ProgressView(wait == .idle ? "Choosing a position…" : "Preparing more positions…")
                    } else {
                        Text(notice ?? "No more positions ready.").foregroundStyle(Desk.muted)
                        Button("Try again", action: start)
                    }
                    FinishSessionButton(complete: !busy) {
                        if busy { ending = true } else { finish() }
                    }
                    .disabled(job != nil).keyboardShortcut(.cancelAction)
                }.buttonStyle(DeskButton()).deskPanel()
                    .confirmSessionEnd(isPresented: $ending, finish: finish)
            } else if let daily = library.practice.daily {
                PracticeHold(library: library, title: "Puzzles",
                             explanation: daily.finished ? "Close the session summary to start puzzles." :
                                "Finish your daily session before starting puzzles.", includesLab: false)
            } else {
                picker
            }
        }
        .environment(\.blindMix, mixing)
        .background(Desk.base)
        .analysisHost("Back to puzzles")
        .onAppear {
            shelf.load()
            if let todayExclusions, !mixing {
                previous = todayExclusions
                mixing = true
                start()
            }
        }
        .onChange(of: blocked) { if checking && blocked { job?.cancel() } }
        .onChange(of: refill.revision) { checkWait() }
        .onChange(of: refill.requested) { checkWait() }
        .onChange(of: range) { cancelWait(); notice = nil }
        .task(id: mixRequest, priority: .utility) { await prepareMix() }
        .onChange(of: combinationsOnly) { notice = nil }
        .onDisappear {
            waitingForMix = nil
            upcomingMix = nil
            cancelWait()
            job?.cancel()
        }
    }

    private var picker: some View {
        ScrollView {
            PuzzleSetup(library: library, busy: busy, startMix: {
                mixing = true
                playing(true)
                start()
            }, startPersonal: startPersonal, startSet: { count, multi in
                run {
                    if await library.beginPuzzles(count: count, combinationsOnly: multi) {
                        startPersonal()
                    }
                }
            }, backToPractice: backToPractice, bySkill: { skills })
            .frame(maxWidth: 1040).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var skills: some View {
        VStack(alignment: .leading, spacing: 14) {
            DisclosureGroup {
                HStack(spacing: 16) {
                    let sources = ExampleSource.allCases.map {
                        ($0 == .all ? "All unfamiliar" : $0.rawValue, Optional($0))
                    }
                    SegmentedChoice(title: "Source", selection: $source,
                                    options: sources + [("My games", nil)])
                        .disabled(busy)
                        .onChange(of: source) { notice = nil }
                    if source != .collection {
                        Toggle("Multi-move only", isOn: $combinations).disabled(busy)
                            .help("Require at least two moves from you. Applies to Lichess and your personal puzzles.")
                    }
                }.padding(.top, 8)
            } label: {
                HStack {
                    Text("Match options").fontWeight(.medium)
                    Spacer()
                    Text((source == .all ? "All unfamiliar" : source?.rawValue ?? "My games") +
                         (combinationsOnly ? " · Multi-move only" : "")).foregroundStyle(Desk.muted)
                }
            }
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(source == nil ? "Personal puzzles" : "Unfamiliar examples").font(.title3.bold())
                    Text((focus?.games ?? 0) > 0 ? "Misses / chances · last \(focus?.games ?? 0) eligible games" : "Misses / chances").foregroundStyle(Desk.muted)
                    VStack(spacing: 3) {
                        row(nil)
                        ForEach(ExampleSkill.allCases) { row($0) }
                    }.disabled(busy)
                    if skill == nil, let focus, focus.ranked.isEmpty {
                        Text(focus.emptyMessage)
                    }
                    if source == nil && library.practice.active != nil {
                        Text("End your current session before starting personal puzzles.").foregroundStyle(Desk.muted)
                    }
                    Button(!ready && canPrepare ? "Prepare and start" : "Start puzzles", action: start)
                        .buttonStyle(DeskButton(primary: true, wide: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(busy || focus == nil || (!ready && !canPrepare) || (source == nil && library.practice.active != nil))
                    if skill == nil {
                        DisclosureGroup("How Match my misses works") {
                            Text("A skill gets priority when its miss rate is higher than for your other graded moves and the gap is unlikely to occur by chance. In your last 60 eligible games, it needs 10 chances and 4 misses across at least 3 games, including one in the last 20. Otherwise, you get a varied mix.")
                                .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.deskPanel()
                VStack(alignment: .leading, spacing: 16) {
                    if let source {
                        DisclosureGroup(partial && source != .collection ? "Puzzle sources · Import paused" : "Puzzle sources") {
                            VStack(alignment: .leading, spacing: 12) {
                                if source != .collection { csvPanel }
                                if source != .lichess && !combinationsOnly {
                                    Text("Game databases").font(.headline)
                                    Text("Use Puzzles in Reference games to scan a page. Check candidates here to sort saved puzzles by skill.")
                                        .foregroundStyle(Desk.muted)
                                    ReferenceLink().disabled(busy)
                                }
                            }
                            .padding(.top, 8)
                        }
                        Divider()
                        if wait != .idle {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("Preparing a puzzle…")
                                Button("Cancel", action: cancelWait).keyboardShortcut(.cancelAction).disabled(job != nil)
                            }
                            Text("Checking up to 15 candidates with your current filters.").foregroundStyle(Desk.muted)
                        } else if job == nil {
                            Text(refill.status).foregroundStyle(Desk.muted)
                            Button("Check up to 15 candidates", action: verify).disabled(blocked)
                        }
                    } else {
                        Text("From your games").font(.headline)
                        Text("Keep going until you finish or run out of eligible puzzles. Your usual review schedule applies.")
                    }
                    if job != nil && wait == .idle {
                        HStack {
                            ProgressView().controlSize(.small)
                            Button("Cancel") { job?.cancel() }
                        }
                    }
                    if let notice { Text(notice).foregroundStyle(Desk.accent) }
                    Spacer()
                }.frame(maxWidth: .infinity, alignment: .leading).buttonStyle(DeskButton()).deskPanel()
            }
        }
        .task(id: library.changeNumber) {
            focus = nil
            let worker = Task.detached(priority: .utility) { [items = library.games, analyses = library.analyses, practice = library.practice] in
                ExampleFocus(games: items, analyses: analyses, practice: practice)
            }
            let current = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { focus = current }
        }
        .task(id: "\(library.changeNumber)-\(source?.rawValue ?? "personal")-\(range)-\(combinationsOnly)-\(source == nil ? 0 : refill.revision)") {
            await load()
        }
    }

    private var ready: Bool {
        if let skill { return counts[skill, default: 0] > 0 }
        return counts.values.contains { $0 > 0 }
    }

    private func row(_ item: ExampleSkill?) -> some View {
        Button {
            notice = nil
            skill = item
        } label: {
            HStack(spacing: 10) {
                Image(systemName: skill == item ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(skill == item ? Desk.accent : Desk.muted)
                Text(item?.rawValue ?? "Match my misses").font(.headline)
                Spacer()
                if let item {
                    Text("\(focus?.misses[item] ?? 0) / \(focus?.chances[item] ?? 0)")
                        .monospacedDigit().foregroundStyle(Desk.muted)
                    Text("\(counts[item] ?? 0) ready").monospacedDigit().frame(minWidth: 60, alignment: .trailing)
                }
            }
            .padding(.horizontal, 10).frame(minHeight: 36)
            .background(skill == item ? Desk.inset : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(skill == item ? .isSelected : [])
    }

    private var csvPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Local Lichess puzzles").font(.headline)
            Text(partial ? "Paused · select the same export and range to resume." :
                 imported > 0 ? "\(Desk.count(imported, "candidate")) imported" : "Starter puzzles are included. To add more, import a .csv.zst or .csv file.")
                .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            if imported > 0 {
                Text("Difficulty adapts to first attempts within your Training range.")
                    .foregroundStyle(Desk.muted)
            }
            HStack {
                Button("Import or resume…", action: chooseFile)
                if hasFiles { Button("Remove…") { confirm = true } }
            }.disabled(busy)
            .alert("Remove imported Lichess puzzles?", isPresented: $confirm) {
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) {
                    run(manual: true) {
                        try await store.removeImports()
                        notice = "Removed local copies. Scores and exposure history are preserved."
                    }
                }
            } message: { Text("Keeps the starter puzzles, your original file, first attempts and exposure history.") }
        }
    }

    private func load() async {
        do {
            var available = [ExampleSkill: Int]()
            if let source {
                if source != .collection && !recovered {
                    try await store.recoverSolutions()
                    recovered = true
                }
                let exposure = try await store.exposure(games: library.games, practice: library.practice)
                let summary = try await store.exampleSummary(excluding: exposure, source: source, range: range, combinationsOnly: combinationsOnly)
                available = summary.available
                if summary.unreadable > 0 { notice = "Some puzzles lack a valid saved line and have been withheld." }
                let inventory = try await PuzzleImport.shared.inventory()
                try Task.checkCancellation()
                (imported, partial, hasFiles) = inventory
            } else {
                for item in ExampleSkill.allCases {
                    try Task.checkCancellation()
                    available[item] = await library.personalPuzzles(combinationsOnly: combinationsOnly, skill: item).ready
                }
            }
            try Task.checkCancellation()
            counts = available
        } catch {
            if !Task.isCancelled { notice = error.localizedDescription }
        }
    }

    private func run(manual: Bool = false, _ action: @escaping @MainActor () async throws -> Void) {
        guard job == nil else { return }
        job = Task {
            defer {
                job = nil
                checking = false
                if manual { refill.resumeAfterManualWork() }
                checkWait()
            }
            if manual { await refill.pauseForManualWork() }
            do {
                try Task.checkCancellation()
                try await action()
            }
            catch is CancellationError {
                cancelWait()
                if checking, !Task.isCancelled, let message = engine.workerNotice {
                    notice = "\(message) Check again to resume with the unfinished puzzle."
                } else if manual { notice = "Stopped. Completed work is saved." }
            }
            catch {
                cancelWait()
                notice = error.localizedDescription
            }
        }
    }

    private func advance(_ puzzle: PreviousPuzzle?) {
        if let puzzle { recall?.previous = puzzle }
        if mixing { nextMix() } else { start() }
    }

    private func nextMix() {
        guard job == nil, waitingForMix == nil else { return }
        if mixRequest != nil, upcomingMix == nil {
            waitingForMix = personal ?? selected?.id
            return
        }
        advanceMix()
    }

    private func advanceMix() {
        var prepared = upcomingMix
        if let personal, !library.finishMixTurn(personal, prepared: &prepared) { return }
        upcomingMix = nil
        answeredMix = nil
        personal = nil
        selected = nil
        notice = nil
        run { [prepared] in try await drawMix(prepared: prepared) }
    }

    private func drawMix(prepared: MixPreview? = nil) async throws {
        let supply = refill.revision
        if !recovered {
            // A failed legacy CSV repair must not block personal practice.
            // The selector already excludes any row without a validated line.
            do {
                try await store.recoverSolutions()
                recovered = true
            } catch { try Task.checkCancellation() }
        }
        guard let turn = try await library.drawMix(excluding: previous, range: range, prepared: prepared) else {
            if wait == .idle {
                if refill.canRequest(nil, source: .all, combinationsOnly: false) {
                    wait = .waiting(supply)
                    refill.request(nil, source: .all, combinationsOnly: false)
                } else {
                    notice = recovered ? "No more positions ready. " + refill.status
                        : "Couldn’t restore older puzzle solutions. Check the local import and try again."
                }
            }
            return
        }
        if wait != .idle {
            wait = .idle
            refill.cancelRequest()
        }
        switch turn {
        case .personal(let id, let exercise):
            previous.append(exercise)
            personal = id
        case .unfamiliar(let invitation):
            refill.consumed()
            reason = "\(invitation.skill.rawValue) · Mixed practice"
            selected = invitation
        }
    }

    private func start() {
        if mixing {
            notice = nil
            run { try await drawMix() }
            return
        }
        guard let focus, job == nil else { return }
        notice = nil
        run {
            let snapshot = library.practiceSnapshot
            if let source {
                let supply = refill.revision
                let prepared = upcomingExample?.request == exampleRequest ? await upcomingExample?.task.value : nil
                try Task.checkCancellation()
                let history: ReferenceExposure
                if let prepared { history = prepared.history }
                else { history = try await store.exposure(games: library.games, practice: library.practice) }
                try Task.checkCancellation()
                guard snapshot == library.practiceSnapshot else {
                    cancelWait()
                    notice = "The available puzzles changed. Choose again."
                    return
                }
                let turn = try await store.invite(skill, focus: focus, excluding: history, source: source,
                                                  range: range, combinationsOnly: combinationsOnly, prepared: prepared?.pool)
                try Task.checkCancellation()
                guard snapshot == library.practiceSnapshot else {
                    cancelWait()
                    notice = "The available puzzles changed. Choose again."
                    return
                }
                guard let turn else {
                    if wait == .idle {
                        guard canPrepare else {
                            notice = "No more ready puzzles for these filters. \(refill.status)"
                            return
                        }
                        wait = .waiting(supply)
                        refill.request(skill, source: source, combinationsOnly: combinationsOnly)
                    }
                    return
                }
                if wait != .idle {
                    wait = .idle
                    refill.cancelRequest()
                }
                refill.consumed()
                let label = turn.skill
                if skill != nil {
                    reason = "\(label.rawValue) · chosen directly"
                } else {
                    reason = focus.reason(for: label) ?? "\(label.rawValue) · drawn evenly from the ready skills."
                }
                selected = turn
                playing(true)
            } else if await library.beginSkillPuzzles(skill: skill, combinationsOnly: combinationsOnly) {
                startPersonal()
            } else { notice = "No personal puzzles ready for this skill." }
        }
    }

    // Work can finish while invite() is still reading the store. Recheck after
    // each draw as well as on notifications, including a batch's final proof.
    private func checkWait() {
        guard job == nil else { return }
        switch wait.update(revision: refill.revision, requested: refill.requested) {
        case .none: break
        case .draw: start()
        case .exhausted:
            notice = mixing ? "No more positions ready. Try again later." : "No match yet. Try again or change your filters."
        }
    }

    private func cancelWait() {
        guard wait != .idle else { return }
        wait = .idle
        job?.cancel()
        refill.cancelRequest()
    }

    private func finish() {
        // The short invitation transaction must finish before leaving. A
        // background check never holds this lock, even while we wait for it.
        guard job == nil else { return }
        if let personal, (library.practice.active?.puzzleSet ?? library.practice.active?.mixed) == personal,
           !library.finishMixTurn(personal) { return }
        personal = nil
        answeredMix = nil
        upcomingMix = nil
        waitingForMix = nil
        previous = []
        mixing = false
        cancelWait()
        selected = nil
        upcomingExample = nil
        playing(false)
        notice = nil
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["csv", "zst"].compactMap { UTType(filenameExtension: $0) }
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let file = panel.url else { return }
        notice = "Checking file…"
        run(manual: true) {
            let report = try await PuzzleImport.shared.read(file, range: range) { stats in
                if stats.rows.isMultiple(of: 20000) {
                    Task { @MainActor in notice = "\(stats.rows.formatted()) rows read" }
                }
            }
            notice = "\(Desk.count(report.accepted, "candidate")) · \(report.filtered) filtered · \(report.missingHistory) missing history · \(Desk.count(report.duplicates, "duplicate")) · \(report.rejected) invalid"
        }
    }

    private func verify() {
        guard let source, !blocked else { return }
        notice = "Checking the first candidate…"
        checking = true
        run(manual: true) {
            guard !blocked else { throw CancellationError() }
            let batch = try await store.prepareExamples(skill: skill, source: source, range: range, engine: engine,
                                                        combinationsOnly: combinationsOnly) { progress in
                Task { @MainActor in if checking && !blocked { notice = "\(progress.checked) checked" } }
            }
            try Task.checkCancellation()
            notice = batch.checked == 0 ? "No unchecked candidates. Import a CSV or scan more games." :
                "\(batch.checked) checked. Ready counts exclude previously seen positions."
            if batch.unavailable > 0 { notice = "\(batch.checked) checked · \(batch.unavailable) withheld for missing table evidence." }
        }
    }
}
