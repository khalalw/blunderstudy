import SwiftUI
import TrainerCore

struct StartView: View {
    let library: Library
    let manual: Bool
    @Binding var training: Bool
    @Binding var page: Page?
    let startCoordinates: (CoordinateRound) -> Void
    @AppStorage("unlimitedPractice") private var unlimited = false
    @AppStorage("minutes") private var preset = 10
    @AppStorage("customMinutes") private var customMinutes = 20
    @AppStorage(TodayOptions.includeStudiesKey) private var includeStudies = true
    @AppStorage(TodayOptions.includeEndgamesKey) private var includeEndgames = false
    private var minutes: Int { preset == 0 ? customMinutes : preset }
    @SceneStorage("practice.samples") private var samples = false
    @State private var showingOptions = false
    @State private var available: Bool?
    @State private var now = Date.now
    @State private var confirmEnd = false
    @Environment(\.openLab) private var openLab

    private enum Focus: String {
        case games = "From my games", saved = "Saved reviews", calculation = "Calculation"
        case punish = "Punish my mistakes", endings = "Endgame Lab", coordinates = "Coordinates"
    }
    @SceneStorage("practice.focus") private var focus = Focus.games
    @State private var history = false
    @State private var latestPly = 0
    @State private var review: LibraryGame?

    var body: some View {
        GeometryReader { bounds in
            let width = min(460, max(344, bounds.size.width * 0.36))
            let latest = manual ? nil : recent
            HStack(spacing: 0) {
                if !manual {
                    RecentBoard(item: latest, library: library) { latestPly = $0 }
                        .padding(.horizontal, 18).padding(.vertical, 22)
                    Divider()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        HStack(spacing: 14) {
                            if manual { WorkspaceBackButton("Today") { page = .today } }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(manual ? "Choose practice" : "Today").font(.displayTitle).accessibilityAddTraits(.isHeader)
                                if !manual {
                                    Text(now, format: .dateTime.weekday(.wide).month(.wide).day())
                                        .foregroundStyle(Desk.muted)
                                }
                            }
                            Spacer()
                            TrainingInputMenu()
                        }
                        if let daily = library.practice.daily {
                            VStack(alignment: .leading, spacing: 14) {
                                Text(daily.finished ? "Session complete" : "Daily practice").font(.trainingTitle)
                                Text("\(Desk.count(daily.completed, "position")) completed").foregroundStyle(Desk.muted)
                                Button(daily.finished ? "View summary" : "Resume practice") { training = true }
                                    .keyboardShortcut(.defaultAction).buttonStyle(DeskButton(primary: true, wide: true))
                            }
                        } else if manual, library.practice.active == nil {
                            chooser
                        } else {
                            today
                            if let latest {
                                Spacer(minLength: 0)
                                latestGame(latest)
                            }
                        }
                    }
                    .padding(manual ? 26 : max(20, width * 0.075))
                    .frame(minHeight: latest == nil ? nil : bounds.size.height, alignment: .topLeading)
                    .frame(maxWidth: manual && library.practice.active == nil && library.practice.daily == nil ? 960 : width)
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: manual ? bounds.size.width : width)
                .background(manual ? Desk.base : Desk.surface)
            }
        }
        .workspaceDestination(item: $review) { item in
            GameReview(item: item, library: library, startPly: min(latestPly, item.game.moves.count),
                       backTitle: "Today") { review = nil }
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
        .task(id: manual ? "\(library.changeNumber)-\(now.timeIntervalSince1970)" : nil) {
            guard manual, library.practice.daily == nil, library.practice.active == nil else { return }
            let found = await library.hasPersonalPractice()
            if !Task.isCancelled {
                available = found || library.practice.availableReviews(in: library.games, analyses: library.analyses, dueOnly: true)
                    .contains { $0.gameID != nil }
            }
        }
        .alert("End this session?", isPresented: $confirmEnd) {
            Button("Keep practicing", role: .cancel) {}
            Button("End session", role: .destructive) { library.edit { $0.finish() } }
        } message: {
            Text(library.practice.active?.run == nil ? "Submitted moves will stay in your history." :
                    "Completed puzzles stay in history. Ending now discards the unfinished puzzle.")
        }
    }

    @ViewBuilder private var today: some View {
        if let set = library.practice.active {
            resumePanel(set)
            if let run = library.lab.current {
                Button(run.finished == nil ? "Resume endgame" : "View endgame review", action: openLab)
                    .buttonStyle(DeskButton(wide: true))
            }
        } else if let run = library.lab.current {
            Text(run.finished == nil ? "Your board is saved." : "Your last ending is ready to review.")
            Button(run.finished == nil ? "Resume endgame" : "View endgame review", action: openLab)
                .buttonStyle(DeskButton(primary: true, wide: true)).keyboardShortcut(.defaultAction)
        } else {
            if !library.games.isEmpty { TodayHabit(library: library) }
            let options = TodayOptions(minutes: minutes, unlimited: unlimited, samples: samples,
                                       includeEndgames: includeEndgames, includeStudies: includeStudies)
            TodayStart(library: library, options: options, now: now, training: $training, duration: duration)
                .id(options)
            practiceLink
            if samples && !library.games.isEmpty {
                HStack {
                    Text("Samples only").foregroundStyle(Desk.muted)
                    Spacer()
                    Button("Use automatic") { samples = false }
                        .buttonStyle(.plain).foregroundStyle(Desk.accent)
                }.font(.callout)
            }
            DisclosureGroup("Practice options", isExpanded: $showingOptions) {
                VStack(alignment: .leading, spacing: 13) {
                    lengthOptions()
                    Picker("Positions", selection: $samples) {
                        Text("Automatic").tag(false)
                        Text("Samples only").tag(true)
                    }
                    if !samples {
                        Text("Reviews come first. Today saves room for new positions based on your games and fills gaps from the available puzzles.")
                            .font(.callout).foregroundStyle(Desk.muted)
                        VStack(alignment: .leading, spacing: 5) {
                            Toggle("Include scheduled study lines", isOn: $includeStudies)
                            Text("Only lines you choose to review. Recall is separate from move quality.")
                                .font(.callout).foregroundStyle(Desk.muted)
                            Toggle("Include Endgame Lab", isOn: $includeEndgames)
                            Text("Add full play-outs to practice and count due endings on Today and the Dock. Review them anytime in Choose practice → Endgame Lab.")
                                .font(.callout).foregroundStyle(Desk.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.padding(.top, 10)
            }
        }
        if library.practice.active == nil {
            if library.lab.current != nil { practiceLink }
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
    }

    private var recent: LibraryGame? {
        guard library.practice.daily == nil, library.practice.active == nil, library.lab.current == nil else { return nil }
        return library.games.max { ($0.game.playedAt ?? $0.imported) < ($1.game.playedAt ?? $1.imported) }
    }

    private func latestGame(_ item: LibraryGame) -> some View {
        let report = GameReport(item: item, analysis: library.analyses[item.id])
        let result = item.result == "1/2-1/2" ? "Draw" : item.result == (item.side == .white ? "1-0" : "0-1") ? "Win" : "Loss"
        return VStack(spacing: 15) {
            Divider()
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Latest game · \(result) · \(item.timeControl)").font(.headline)
                    Text(report.measured > 0 ? Desk.count(report.turningPoints.count, "key moment") : item.date)
                        .font(.callout).foregroundStyle(Desk.muted)
                }.fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Review") { review = item }.buttonStyle(DeskButton())
                    .accessibilityLabel("Review game")
            }
        }
    }

    var practiceLink: some View {
        Button { page = .train } label: {
            Text("Practice something else…").font(.headline)
                .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(Desk.accent)
        .help("Puzzles, saved reviews and drills  \(Page.train.shortcut.commandLabel)")
    }

    var puzzleLink: some View {
        Button { page = .puzzles } label: {
            HStack(spacing: 12) {
                Image(systemName: Page.puzzles.icon).font(.title2).foregroundStyle(Desk.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Puzzles").font(.trainingTitle)
                    Text("Start a mix, pick a skill or solve positions from your games.").foregroundStyle(Desk.muted)
                }
                Spacer()
                Text(Page.puzzles.shortcut.commandLabel).foregroundStyle(Desk.muted).accessibilityHidden(true)
                Image(systemName: "chevron.right").foregroundStyle(Desk.accent)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).deskPanel(16)
    }

    private var chooser: some View {
        return VStack(alignment: .leading, spacing: 20) {
            puzzleLink
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Review").font(.headline).foregroundStyle(Desk.muted).padding(6)
                    choice(.games, "rectangle.stack")
                    choice(.saved, "bookmark")
                    Text("Training").font(.headline).foregroundStyle(Desk.muted).padding(6).padding(.top, 10)
                    choice(.calculation, "hourglass")
                    choice(.punish, "arrow.left.arrow.right")
                    choice(.endings, "flag.checkered")
                    choice(.coordinates, "square.grid.3x3")
                }.frame(width: 210)
                VStack(alignment: .leading, spacing: 14) {
                    switch focus {
                    case .games:
                        if let available {
                            sessionPanel(personal: available, samplesOnly: !available || samples)
                        } else {
                            ProgressView("Checking your games…").controlSize(.small)
                        }
                    case .saved:
                        savedPanel
                        ConfidentReview(library: library, training: $training)
                    case .calculation: ThinkingLaunch(library: library, training: $training)
                    case .punish: PairLaunch(library: library, training: $training, now: now)
                    case .endings: LabLaunch(library: library, inTrain: true)
                    case .coordinates: CoordinateOptions(start: startCoordinates)
                    }
                }.deskPanel(22)
            }
        }
    }

    private func choice(_ item: Focus, _ icon: String) -> some View {
        Button { focus = item } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 18)
                Text(item.rawValue).fontWeight(item == focus ? .semibold : .regular)
                Spacer(minLength: 0)
            }
            .foregroundStyle(item == focus ? Desk.accent : Color.primary)
            .padding(.horizontal, 10).frame(height: 36)
            .background(item == focus ? Desk.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(item == focus ? .isSelected : [])
    }

    private func sessionTitle(_ set: PracticeSet) -> String {
        if set.current == nil && !set.needsMore { return "Session complete" }
        if set.unlimited { return "Unlimited review" }
        if set.thinking != nil { return "Thinking practice" }
        if set.mixed != nil { return "Practice" }
        return set.puzzleSet == nil ? "Practice" : "Puzzle set"
    }

    private func resumePanel(_ set: PracticeSet) -> some View {
        let finished = set.current == nil && !set.needsMore
        return VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label(manual ? sessionTitle(set) : finished ? "Session complete" : "Practice paused",
                      systemImage: "play.circle").font(.trainingTitle)
                if manual {
                    Spacer()
                    endSession
                }
            }
            if set.unlimited || set.ongoingPuzzles {
                Text("\(Desk.count(set.reviewed, "decision")) reviewed")
            } else {
                Text("\(set.cursor) of \(set.items.count) \(manual && set.puzzleSet != nil ? "puzzles" : "decisions") reviewed")
                ProgressView(value: Double(set.cursor), total: Double(max(1, set.items.count)))
            }
            if manual { Spacer(minLength: 0) }
            Button(finished ? "View summary" : "Continue session") { training = true }
                .buttonStyle(DeskButton(primary: true, wide: true)).keyboardShortcut(.defaultAction)
            if !manual { endSession }
        }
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

    // The Today menu and the expanded controls share the same saved duration.
    private var duration: Binding<Int?> {
        Binding(get: { unlimited ? nil : preset }, set: { value in
            unlimited = value == nil
            guard let value else { return }
            preset = value
            if value == 0 { showingOptions = true }
        })
    }

    @ViewBuilder private func lengthOptions(samplesOnly: Bool? = nil) -> some View {
        Picker("Length", selection: $unlimited) {
            Text("Timed").tag(false)
            Text("Unlimited").tag(true)
        }.deskSegments()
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
            HStack(spacing: 2) {
                ForEach(TodayOptions.presets + [0], id: \.self) { value in
                    Button { preset = value } label: {
                        Group {
                            if value == 0 { Image(systemName: "slider.horizontal.3") }
                            else { Text("\(value)") }
                        }
                        .fontWeight(preset == value ? .semibold : .regular)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(preset == value ? Desk.surface : .clear, in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityLabel(value == 0 ? "Custom duration" : "\(value) minutes")
                    .accessibilityAddTraits(preset == value ? .isSelected : [])
                    .help(value == 0 ? "Custom duration" : "\(value) minutes")
                }
            }.padding(3).background(Desk.inset, in: RoundedRectangle(cornerRadius: 6))
        }
        if preset == 0 {
            Stepper(Desk.count(customMinutes, "minute"), value: $customMinutes, in: 1...180)
            Slider(value: Binding(get: { Double(customMinutes) }, set: { customMinutes = Int($0) }),
                   in: 1...180, step: 1).accessibilityLabel("Custom minutes")
        }
    }

    private var endSession: some View {
        Button("End session…") { confirmEnd = true }.buttonStyle(.plain).foregroundStyle(.secondary)
    }

    private var savedPanel: some View {
        let reviews = library.practice.availableReviews(in: library.games, analyses: library.analyses)
        let due = library.practice.availableReviews(in: library.games, analyses: library.analyses, dueOnly: true)
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Saved reviews", systemImage: "bookmark").font(.trainingTitle)
                if reviews.isEmpty {
                    Text("Bookmark a decision to review it later. Verified misses return on their schedule.").foregroundStyle(.secondary)
                } else {
                    Text("\(due.count) due now  ·  \(reviews.count) saved").foregroundStyle(.secondary)
                }
            }
            if !reviews.isEmpty {
                Picker("Length", selection: $unlimited) {
                    Text("\(minutes) min").tag(false)
                    Text("Unlimited").tag(true)
                }.deskSegments().labelsHidden().fixedSize()
                Button("Review saved decisions") {
                    if unlimited {
                        Task { if await library.beginUnlimited(.saved) { training = true } }
                    } else {
                        let count = library.practice.capacity(minutes: minutes, personal: true)
                        if library.edit({ $0.start(items: Array(reviews.prefix(count)), minutes: minutes,
                                                   games: library.games, analyses: library.analyses) }) {
                            training = true
                        }
                    }
                }.buttonStyle(DeskButton(primary: true, wide: true)).disabled(library.practice.active != nil)
            }
        }
    }

}
