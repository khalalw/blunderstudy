import SwiftUI
import TrainerCore

struct TodayOptions: Hashable {
    static let presets = [5, 10, 15, 30, 45]
    static let includeStudiesKey = "todayIncludeStudyReviews"
    static let includeEndgamesKey = "todayIncludeEndgames"
    let minutes: Int
    let unlimited: Bool
    let samples: Bool
    var includeEndgames = false
    var includeStudies = true
}

struct TodayStart: View {
    let library: Library
    let options: TodayOptions
    let now: Date
    @Binding var training: Bool
    @Binding var duration: Int?
    @Environment(\.reviewBadge) private var badge
    @Environment(\.showSettingsPage) private var showSettings
    var resources = TodayResources()
    var store = ReferencePuzzleStore.shared
    @State private var plan: TodayPlan?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.openLab) private var openLab
    @State private var launch: Launch?
    @State private var round: DuePuzzleRound?
    @State private var notice: String?
    private var starting: Bool { launch != nil }

    private enum Launch: Equatable {
        case daily
        case review(DueActivity)
    }

    private enum Request: Equatable {
        case preview(Date, games: Int, reviews: Int)
        case start(Launch)
    }

    var body: some View {
        let request = launch.map(Request.start) ?? .preview(now, games: library.games.count, reviews: badge.count)
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(options.unlimited ? "Unlimited" : Desk.count(options.minutes, "minute")).font(.trainingTitle)
                Spacer()
                Menu {
                    Picker("Session length", selection: $duration) {
                        ForEach(TodayOptions.presets, id: \.self) { minutes in
                            Text("\(minutes) minutes").tag(Optional(minutes))
                        }
                        Text("Custom…").tag(Optional(0))
                        Text("Unlimited").tag(Int?.none)
                    }.pickerStyle(.inline)
                } label: {
                    Text("Change").foregroundStyle(Desk.accent)
                }
                .menuStyle(.borderlessButton).fixedSize().disabled(starting)
                .accessibilityLabel("Session length")
                .accessibilityValue(options.unlimited ? "Unlimited" : Desk.count(options.minutes, "minute"))
                .help("Change session length")
            }
            TodayReviews(badge: badge, estimate: plan.map(summary) ?? "Checking available positions…") {
                notice = nil
                launch = .review($0)
            }
            .disabled(starting)
            if let notice {
                Text(notice).font(.callout).foregroundStyle(Desk.muted)
            }
            if case .review = launch {
                Button("Cancel review check") { launch = nil }
                    .buttonStyle(DeskButton(wide: true)).keyboardShortcut(.cancelAction)
            } else {
                Button {
                    notice = nil
                    launch = .daily
                } label: {
                    HStack(spacing: 8) {
                        Text(starting ? "Starting…" : "Start practice")
                        if !starting { Image(systemName: "return").font(.callout).accessibilityHidden(true) }
                    }
                }
                .buttonStyle(DeskButton(primary: true, wide: true))
                .keyboardShortcut(.defaultAction)
                .disabled(starting || plan?.count == 0)
            }
            if library.games.isEmpty && !library.temporary && badge.count == 0 {
                let empty = library.chessAccounts.isEmpty && library.lichessAccounts.isEmpty
                VStack(alignment: .leading, spacing: 7) {
                    Text(empty ? "Start with the included puzzles or bring your own games. Import a PGN offline or add a Chess.com or Lichess username." :
                         "Try an included puzzle, import a completed game or check your sync in Accounts.")
                        .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 18) {
                        Button(empty ? "Add username" : "Accounts", systemImage: "person.crop.circle") {
                            showSettings(.accounts)
                        }
                        Button("Import games…", systemImage: "square.and.arrow.down") { library.chooseFile() }
                            .help("Import a PGN or Chess.com archive  ⌘O")
                    }
                    .buttonStyle(.plain).foregroundStyle(Desk.accent).disabled(starting)
                }
                .padding(14).background(Desk.inset, in: RoundedRectangle(cornerRadius: 9))
            } else if !options.samples && !library.games.isEmpty && !library.games.contains(where: \.automaticPractice) {
                Text("Synced games enter automatic practice at rated rapid or blitz. Review all your games in Games.")
                    .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            } else if !options.samples && !library.games.isEmpty && !resources.engineAvailable {
                AnalysisSettingsLink {
                    Label("Set up Stockfish to check new moves", systemImage: "cpu")
                        .font(.callout).foregroundStyle(Desk.accent)
                }.buttonStyle(.plain).disabled(starting)
            }
        }
        .onChange(of: enabled) {
            // Today stays mounted when the player opens a game over it.
            if !enabled, case .review = launch { launch = nil }
        }
        .workspaceDestination(item: $round) { DuePuzzlePlayer(round: $0) }
        // Refresh periodically without starving the request on every analysis write.
        // Return while loading must resolve the saved preference before choosing a pool.
        .task(id: request) {
            if case .start(.review(let activity)) = request {
                await startReview(activity)
                if !Task.isCancelled { launch = nil }
                return
            }
            // A collection, the engine or the rating range can change in Settings.
            // Refresh at Start even when the preview count itself has not expired.
            resources.shelf.load()
            let selection = await library.todayPlan(minutes: options.minutes, unlimited: options.unlimited,
                                                    samples: options.samples, linked: resources.linked,
                                                    engineAvailable: resources.engineAvailable, range: resources.range,
                                                    settings: resources.lab.settings, store: store,
                                                    includeEndgames: options.includeEndgames, includeStudies: options.includeStudies)
            guard !Task.isCancelled else { return }
            plan = selection
            if request == .start(.daily) {
                if let selection, await library.beginToday(selection), !Task.isCancelled {
                    training = true
                } else {
                    launch = nil
                }
            }
        }
    }

    private var canStartReview: Bool {
        !Task.isCancelled && enabled && library.ready && library.busy == nil && library.pending == nil &&
            library.practice.active == nil && library.practice.daily == nil && library.lab.current == nil
    }

    private func startReview(_ activity: DueActivity) async {
        guard canStartReview else { return }
        do {
            switch activity {
            case .studies:
                if library.beginStudyReviews(minutes: options.unlimited ? 0 : options.minutes) {
                    training = true
                    return
                }
            case .decisions:
                let saved = library.edit {
                    $0.startDueReviews(minutes: options.unlimited ? 0 : options.minutes,
                                       games: library.games, analyses: library.analyses)
                }
                if saved, library.practice.active?.current != nil {
                    training = true
                    return
                }
            case .endings:
                try await library.startReviewedEnding(settings: resources.lab.settings) { resources.engineAvailable }
                openLab()
                return
            case .puzzles:
                if !library.temporary, let next = try await DuePuzzleRound.load(library: library, store: store), canStartReview {
                    round = next
                    return
                }
            }
            notice = "No reviews available in this group right now."
        } catch {
            if !Task.isCancelled { notice = error.localizedDescription }
        }
    }

    private func summary(_ plan: TodayPlan) -> String {
        guard plan.count > 0 else { return "No positions ready. Check your practice options or return later." }
        var text = plan.unlimited ? "Finish when you like" : "About \(Desk.count(plan.count, "position"))"
        if !plan.unlimited && plan.due > 0 {
            text += " · \(plan.due) due"
        }
        if let estimate = plan.estimatedMinutes { text += " · about \(estimate) min" }
        return text
    }
}
