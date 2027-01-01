import SwiftUI
import TrainerCore

struct StartView: View {
    let library: Library
    @Binding var sync: SyncRequests
    let manual: Bool
    @Binding var training: Bool
    @Binding var page: Page?
    @Binding var focus: Focus
    var showLabSetup: () -> Void = {}
    let startCoordinates: (CoordinateRound) -> Void
    @AppStorage("unlimitedPractice") private var unlimited = false
    @AppStorage("minutes") private var preset = 10
    @AppStorage("customMinutes") private var customMinutes = 20
    @AppStorage(TodayOptions.includeStudiesKey) private var includeStudies = true
    private var minutes: Int { preset == 0 ? customMinutes : preset }
    @SceneStorage("practice.samples") private var samples = false
    @AppStorage("todayEmphasis") private var emphasis = DailyEmphasis.balanced
    @State private var showingOptions = false
    @State private var showingWaitingReviews = false
    @State private var available: Bool?
    @State private var now = Date.now

    enum Focus {
        case chooser, games, skills, saved, calculation, punish, coordinates
    }
    @State private var history = false
    @State private var latestPly = 0
    @State private var review: Review?

    private struct Review: Identifiable {
        let item: LibraryGame
        let ply: Int
        var move: Move?
        var id: String { item.id }
    }

    private var recent: LibraryGame? {
        guard !library.practice.hasSavedSession, let latest = library.games.max(by: {
            ($0.game.playedAt ?? $0.imported) < ($1.game.playedAt ?? $1.imported)
        }) else { return nil }
        return canReview(latest) ? latest : nil
    }

    // A game replay can reveal a paused ending even when it opens at another move.
    private func canReview(_ item: LibraryGame) -> Bool {
        guard let run = library.standaloneLab else { return true }
        return run.seed.source.gameID != item.id &&
            !item.game.positions.contains { $0.labEnding && !library.canPreviewLab($0) }
    }

    var body: some View {
        // Window geometry can be proposed repeatedly for the same games.
        let latest = recent
        GeometryReader { bounds in
            let width = min(460, max(344, bounds.size.width * 0.36))
            HStack(spacing: 0) {
                RecentBoard(item: latest, library: library, onSeek: { latestPly = $0 }) { item, ply, move in
                    review = Review(item: item, ply: ply, move: move)
                }
                .padding(.horizontal, 18).padding(.vertical, 22)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: manual ? 16 : 22) {
                        heading
                        if manual && library.practice.hasSavedSession {
                            Text("Open Today to return to your saved session.").foregroundStyle(Desk.muted)
                            Button("Go to Today") { page = .today }
                                .buttonStyle(DeskButton(primary: true, wide: true)).keyboardShortcut(.defaultAction)
                        } else if library.practice.hasSavedSession {
                            PausedPractice(library: library, training: $training)
                        } else if manual {
                            chooser
                        } else {
                            today
                            if let latest {
                                Spacer(minLength: 0)
                                latestGame(latest)
                            }
                        }
                    }
                    .padding(max(20, width * 0.075))
                    .frame(maxWidth: .infinity, minHeight: latest != nil || manual ? bounds.size.height : nil,
                           alignment: .topLeading)
                    .id(manual ? focus : nil)
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: width)
                .background(Desk.surface)
            }
        }
        .workspaceDestination(item: $review) { request in
            GameReview(item: request.item, library: library, startPly: request.ply, initialMove: request.move,
                       backTitle: manual ? "Practice" : "Today") { review = nil }
        }
        .workspaceDestination(isPresented: $history) {
            VStack(alignment: .leading, spacing: 0) {
                WorkspaceBackButton("Today") { history = false }.padding(16)
                Divider()
                HistoryView(library: library)
            }
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                now = .now
            }
        }
    }

    private var heading: some View {
        HStack {
            if manual {
                switch library.practice.hasSavedSession ? .chooser : focus {
                case .chooser: WorkspaceBackButton("Today") { page = .today }
                case .calculation, .coordinates: WorkspaceBackButton("Train a skill") { focus = .skills }
                case .punish: WorkspaceBackButton("My mistakes") { focus = .games }
                default: WorkspaceBackButton("Practice") { focus = .chooser }
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Today").font(.displayTitle).accessibilityAddTraits(.isHeader)
                    Text(now, format: .dateTime.weekday(.wide).month(.wide).day())
                        .foregroundStyle(Desk.muted)
                }
            }
            Spacer()
            TrainingInputMenu()
        }
    }

    @ViewBuilder private var today: some View {
        let options = TodayOptions(minutes: minutes, unlimited: unlimited, samples: samples, includeStudies: includeStudies,
                                   emphasis: samples ? .balanced : emphasis)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(unlimited ? "Unlimited" : Desk.count(minutes, "minute")).font(.trainingTitle)
                Spacer()
                Button("Practice options", systemImage: "slider.horizontal.3") { showingOptions = true }
                    .buttonStyle(QuietButton())
                    .help("Change session length and positions")
                    .popover(isPresented: $showingOptions) { practiceOptions }
            }
            if samples {
                HStack {
                    Text("Samples only").foregroundStyle(Desk.muted)
                    Spacer()
                    Button("Use automatic") { samples = false }
                        .buttonStyle(QuietButton())
                }.font(.callout)
            }
            TodayStart(library: library, sync: $sync, options: options, now: now, training: $training)
                .id(options)
                .disabled(showingOptions)
        }
        if !library.games.isEmpty { TodayHabit(library: library) }
        practiceLink
        if let last = library.practice.attempts.last {
            Button { history = true } label: {
                HStack {
                    Label("Practice history", systemImage: "clock.arrow.circlepath")
                    Spacer()
                    Text(last.submitted, format: .dateTime.month().day())
                }.font(.callout).foregroundStyle(Desk.muted).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    private func latestGame(_ item: LibraryGame) -> some View {
        let report = GameReport(item: item, analysis: library.analyses[item.id])
        let result = item.result == "1/2-1/2" ? "Draw" : item.result == (item.side == .white ? "1-0" : "0-1") ? "Win" : "Loss"
        return VStack(spacing: 15) {
            Divider()
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Latest game · \(result) · \(item.timeControl)").font(.headline)
                    Text(library.showsOpeningNames && report.hasReview ? Desk.count(report.turningPoints.count, "key moment") : item.date)
                        .font(.callout).foregroundStyle(Desk.muted)
                }.fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Review") {
                    review = Review(item: item, ply: min(latestPly, item.game.moves.count))
                }.buttonStyle(DeskButton()).accessibilityLabel("Review game")
            }
        }
    }

    var practiceLink: some View {
        Button { focus = .chooser; page = .train } label: {
            Text("Practice something else…").font(.headline)
                .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(QuietButton())
        .help("Puzzles, saved reviews and drills  \(Page.train.shortcut.commandLabel)")
    }

    var puzzleLink: some View {
        choice("Puzzles", Page.puzzles.icon, "Pick a skill or start a mix.", shortcut: Page.puzzles.shortcut.commandLabel) {
            page = .puzzles
        }
    }

    @ViewBuilder private var chooser: some View {
        switch focus {
        case .chooser:
            Text("Choose practice").font(.displayTitle).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                choice("My mistakes", "rectangle.stack", "Revisit decisions from your games.") { focus = .games }
                Divider()
                choice("Train a skill", "scope", "Puzzles, calculation and coordinates.") { focus = .skills }
                Divider()
                choice("Saved reviews", "bookmark", "Return to a saved position.") { focus = .saved }
            }
            Divider()
            choice("Endgame Lab", "flag.checkered", "Open in Play") { showLabSetup() }
        case .games:
            Group {
                if let available {
                    sessionPanel(personal: available, samplesOnly: !available || samples)
                } else {
                    ProgressView("Checking your games…").controlSize(.small)
                }
            }
            .task(id: "\(library.changeNumber)-\(now.timeIntervalSince1970)") {
                let found = await library.hasPersonalPractice()
                if !Task.isCancelled { available = found }
            }
            Divider()
            choice("Punish my mistakes", "arrow.left.arrow.right", "Find the reply or prevent the mistake.") { focus = .punish }
        case .skills:
            Text("Train a skill").font(.displayTitle).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                puzzleLink
                Divider()
                choice("Calculation", "hourglass", "Plan a line and predict the reply.") { focus = .calculation }
                Divider()
                choice("Coordinates", "square.grid.3x3", "Find squares and follow moves.") { focus = .coordinates }
            }
        case .saved:
            savedPanel
            ConfidentReview(library: library, training: $training)
        case .calculation: ThinkingLaunch(library: library, training: $training)
        case .punish: PairLaunch(library: library, training: $training, now: now)
        case .coordinates: CoordinateOptions(start: startCoordinates)
        }
    }

    private func choice(_ title: String, _ icon: String, _ detail: String, shortcut: String? = nil,
                        action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.title3).frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(detail).font(.callout).foregroundStyle(Desk.muted)
                }
                Spacer(minLength: 0)
                if let shortcut { Text(shortcut).foregroundStyle(Desk.muted) }
                Image(systemName: "chevron.forward").font(.caption.bold())
            }
            .padding(.vertical, 14).padding(.horizontal, 4)
        }
        .buttonStyle(BoardControlStyle())
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }

    @ViewBuilder private func sessionPanel(personal: Bool, samplesOnly: Bool) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label(personal ? "From my games" : "Sample practice", systemImage: "rectangle.stack").font(.trainingTitle)
                Spacer()
                if personal {
                    Menu {
                        Picker("Positions", selection: $samples) {
                            Text("My games").tag(false)
                            Text("Samples").tag(true)
                        }
                    } label: {
                        Text(samplesOnly ? "Samples" : "My games").foregroundStyle(Desk.accent)
                    }.menuStyle(.borderlessButton).fixedSize()
                } else {
                    Text("Offline").foregroundStyle(Desk.muted)
                }
            }
            Text(!personal ? "No eligible decisions yet. Practice a sample while you wait, or import a completed game." :
                 samplesOnly ? "Original positions with both colors." :
                 "Mix due reviews with new positions from your games.").foregroundStyle(Desk.muted)
            lengthOptions(samplesOnly: samplesOnly)
            Spacer(minLength: 0)
            Button {
                Task {
                    let started = unlimited
                        ? await library.beginUnlimited(samplesOnly ? .samples : .personal)
                        : await library.begin(personal: !samplesOnly, minutes: minutes)
                    if started { training = true }
                }
            } label: {
                Label("Start session", systemImage: "play.fill")
            }.buttonStyle(DeskButton(primary: true, wide: true)).keyboardShortcut(.defaultAction)
        }
    }

    private var practiceOptions: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Practice options").font(.trainingTitle)
                Spacer()
                Button("Done") { showingOptions = false }.keyboardShortcut(.defaultAction)
            }
            lengthOptions()
            Divider()
            SegmentedChoice(title: "Positions", selection: $samples,
                            options: [("Automatic", false), ("Samples only", true)])
                .labeled
            if !samples {
                SegmentedChoice(title: "New positions", selection: $emphasis,
                                options: [("Balanced", .balanced), ("My games", .games), ("Variety", .variety)])
                    .labeled
                Text("Due reviews come first. " + emphasis.detail)
                    .font(.callout).foregroundStyle(Desk.muted)
                Toggle("Include scheduled study lines", isOn: $includeStudies)
                    .help("Only lines you chose to review. Recall is separate from move quality.")
            }
        }
        .padding(20).frame(width: 350).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func lengthOptions(samplesOnly: Bool? = nil) -> some View {
        SegmentedChoice(title: "Length", selection: $unlimited,
                        options: [("Timed", false), ("Unlimited", true)])
            .labeled
        if unlimited {
            Text("Finish whenever you like. Repeats are unscored.").font(.callout).foregroundStyle(Desk.muted)
        } else {
            minuteOptions(samplesOnly: samplesOnly)
        }
    }

    @ViewBuilder private func minuteOptions(samplesOnly: Bool?) -> some View {
        VStack(spacing: 7) {
            HStack {
                Text("Minutes")
                Spacer()
                if let samplesOnly {
                    let count = library.practice.capacity(minutes: minutes, personal: !samplesOnly)
                    Text("Up to \(Desk.count(count, "position"))").monospacedDigit()
                }
            }.font(.callout).foregroundStyle(Desk.muted)
            HStack(spacing: 0) {
                ForEach(TodayOptions.presets + [0], id: \.self) { value in
                    Button { preset = value } label: {
                        if value == 0 { Image(systemName: "slider.horizontal.3") }
                        else { Text("\(value)") }
                    }
                    .buttonStyle(SegmentButton(selected: preset == value))
                    .accessibilityLabel(value == 0 ? "Custom duration" : "\(value) minutes")
                    .accessibilityAddTraits(preset == value ? .isSelected : [])
                    .help(value == 0 ? "Custom duration" : "\(value) minutes")
                }
            }.padding(2).background(Desk.base, in: RoundedRectangle(cornerRadius: 7))
        }
        if preset == 0 {
            Stepper(Desk.count(customMinutes, "minute"), value: $customMinutes, in: 1...180)
            Slider(value: Binding(get: { Double(customMinutes) }, set: { customMinutes = Int($0) }),
                   in: 1...180, step: 1).accessibilityLabel("Custom minutes")
        }
    }

    private var savedPanel: some View {
        let saved = library.practice.savedReviews(in: library.games, analyses: library.analyses, now: now)
        let reviews = saved.available
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Saved reviews", systemImage: "bookmark").font(.trainingTitle)
                if reviews.isEmpty && saved.waiting.isEmpty {
                    Text("Bookmark a decision to review it later.").foregroundStyle(.secondary)
                } else {
                    Text("\(saved.dueCount) due now  ·  \(reviews.count + saved.waiting.count) saved").foregroundStyle(.secondary)
                }
            }
            if !reviews.isEmpty {
                SegmentedChoice(title: "Length", selection: $unlimited,
                                options: [("\(minutes) min", false), ("Unlimited", true)])
                Button("Review saved decisions") {
                    if unlimited {
                        Task { if await library.beginUnlimited(.saved) { training = true } }
                    } else {
                        let count = library.practice.capacity(minutes: minutes, personal: true)
                        if library.beginDecisions(Array(reviews.prefix(count)), minutes: minutes) {
                            training = true
                        }
                    }
                }.buttonStyle(DeskButton(primary: true, wide: true)).disabled(library.practice.active != nil)
            }
            if !saved.waiting.isEmpty {
                DisclosureGroup("\(saved.waiting.count) waiting for a confirmed answer", isExpanded: $showingWaitingReviews) {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(saved.waiting, id: \.self) { exercise in
                            if let id = exercise.gameID, let item = library.gamesByID[id],
                               let decision = Decision(exercise, library: library.gamesByID) {
                                waitingReview(decision, in: item)
                            }
                        }
                    }.padding(.top, 6)
                }
            }
        }
    }

    private func waitingReview(_ decision: Decision, in item: LibraryGame) -> some View {
        let move = decision.position.fullmoveNumber
        let canOpen = canReview(item)
        return VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text("vs. \(item.opponent) · Move \(move)").font(.headline).lineLimit(2)
            Text(item.date).font(.caption).foregroundStyle(.secondary)
            Text(waitingReason(for: decision, in: item)).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open in game") { review = Review(item: item, ply: decision.ply) }
                    .disabled(!canOpen)
                Spacer()
                ReviewMenu(library: library, exercise: decision.exercise)
                    .fixedSize().help("Change the date or remove this review")
            }
            if !canOpen {
                Text("Finish the paused endgame to open this game.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func waitingReason(for decision: Decision, in item: LibraryGame) -> String {
        let job = library.analyses[item.id]
        if let assessment = job?.results[decision.ply]?.assessment {
            return assessment.stable && assessment.witness != nil
                ? "No confirmed answer is saved for this position."
                : "Stockfish didn’t settle on one best move."
        }
        switch job?.state {
        case .queued: return "Not analyzed yet · Queued"
        case .paused: return "Not analyzed yet · Analysis paused"
        default: return "Not analyzed yet"
        }
    }
}

private extension DailyEmphasis {
    var detail: String {
        switch self {
        case .games: "Favor your games and study lines when available."
        case .variety: "Give unfamiliar puzzles as much space as your games and study lines."
        default: "Mix your games and study lines with unfamiliar puzzles."
        }
    }
}
