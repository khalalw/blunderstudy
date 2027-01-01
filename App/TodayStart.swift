import SwiftUI
import TrainerCore

struct TodayOptions: Hashable {
    static let presets = [5, 10, 15, 30, 45]
    static let includeStudiesKey = "todayIncludeStudyReviews"
    let minutes: Int
    let unlimited: Bool
    let samples: Bool
    var includeStudies = true
    var emphasis = DailyEmphasis.balanced
}

extension EnvironmentValues {
    @Entry var startToday: Binding<Bool> = .constant(false)
}

struct TodayStart: View {
    let library: Library
    @Binding var sync: SyncRequests
    let options: TodayOptions
    let now: Date
    @Binding var training: Bool
    @Environment(\.startToday) private var startToday
    @Environment(EngineConnection.self) private var connection: EngineConnection?
    @Environment(\.analysisHold) private var hold
    @Environment(\.reviewBadge) private var badge
    var resources = TodayResources()
    var store = ReferencePuzzleStore.shared
    var linkedCollections: @MainActor () async -> Set<String> = { await ReferenceShelf.linkedCollections() }
    @State private var plan: TodayPlan?
    @State private var preparingPreview: Request?
    @Environment(\.isEnabled) private var enabled
    @State private var launch: Launch?
    @State private var round: DuePuzzleRound?
    @State private var notice: String?
    private var starting: Bool { launch != nil }

    private enum Launch: Equatable {
        case daily, catchUp
        case review(TodayActivity)
    }

    private enum Request: Equatable {
        case preview(Date, games: Int, reviewRevision: Int)
        case start(Launch)
    }

    private struct Inputs: Equatable {
        let request: Request
        let range: ClosedRange<Int>
    }

    var body: some View {
        // Return queues a start behind the current preview. Both have the same
        // view lifetime, so leaving Today still cancels the only owner.
        // Freeze just the preview trigger while Return waits. Sync batches
        // must not keep restarting it. The start rechecks the live revision.
        let waiting = launch == .daily ? preparingPreview : nil
        let request = waiting ?? launch.map(Request.start)
            ?? .preview(now, games: library.games.count, reviewRevision: badge.previewRevision)
        let inputs = Inputs(request: request, range: resources.range)
        VStack(alignment: .leading, spacing: 13) {
            TodayReviews(badge: badge, estimate: plan.map(summary) ?? "Checking available positions…",
                         catchUp: options.samples ? nil : { notice = nil; launch = .catchUp }) {
                notice = nil
                launch = .review($0)
            }
            .disabled(starting)
            if let notice {
                Text(notice).font(.callout).foregroundStyle(Desk.muted)
            }
            if case .review = launch {
                Button("Cancel practice check") { launch = nil }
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
            if library.games.isEmpty && !library.temporary && !badge.hasChoices {
                let empty = library.chessAccounts.isEmpty && library.lichessAccounts.isEmpty
                VStack(alignment: .leading, spacing: 7) {
                    Text(empty ? "Add your games to practice the moves you missed." :
                         "Try an included puzzle, import a completed game or check your sync in Accounts.")
                        .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                    AddGamesMenu(library: library, sync: $sync).disabled(starting)
                }
                .padding(14).background(Desk.inset, in: RoundedRectangle(cornerRadius: 9))
            } else if !options.samples && !library.games.isEmpty && !library.games.contains(where: \.automaticPractice) {
                Text("Synced games enter automatic practice at rated rapid or blitz. Review all your games in Games.")
                    .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            } else if !options.samples && !library.games.isEmpty && !resources.engineAvailable && connection?.checking != true {
                AnalysisSettingsLink {
                    Label("Connect Stockfish to check new moves", systemImage: "cpu")
                        .font(.callout)
                }.buttonStyle(QuietButton()).disabled(starting)
            }
            if resources.engineAvailable, hold == nil, library.analysisProblem == nil, library.gameAnalysisActive {
                Text("Stockfish is checking your moves. Start now or come back as more positions are ready.")
                    .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: startToday.wrappedValue, initial: true) {
            if startToday.wrappedValue {
                startToday.wrappedValue = false
                launch = .daily
            }
        }
        .onChange(of: enabled) {
            // Today stays mounted when the player opens a game over it.
            if !enabled, launch != .daily { launch = nil }
        }
        .workspaceDestination(item: $round) { DuePuzzlePlayer(round: $0) }
        // Refresh periodically without starving the request on every analysis write.
        // Return while loading must resolve the saved preference before choosing a pool.
        .task(id: inputs) {
            if case .start(.review(let activity)) = request {
                preparingPreview = nil
                await startReview(activity)
                if !Task.isCancelled { launch = nil }
                return
            }
            if case .preview = request { preparingPreview = request }
            let linked = await linkedCollections()
            guard !Task.isCancelled else { return }
            let selection = await library.todayPlan(minutes: options.minutes, unlimited: options.unlimited,
                                                    samples: options.samples, linked: linked,
                                                    range: inputs.range, store: store, includeStudies: options.includeStudies,
                                                    firstOnly: options.unlimited && launch != .catchUp,
                                                    emphasis: launch == .catchUp ? .catchUp : options.emphasis, previous: plan)
            guard !Task.isCancelled else { return }
            preparingPreview = nil
            plan = selection
            if request == .start(.daily) || request == .start(.catchUp) {
                if enabled, request == launch.map(Request.start), let selection, selection.count > 0,
                   await library.beginToday(selection), !Task.isCancelled {
                    training = true
                } else if !Task.isCancelled {
                    if launch == .catchUp { notice = "No reviews available right now." }
                    launch = nil
                }
            }
        }
    }

    private var canStartReview: Bool {
        !Task.isCancelled && enabled && library.ready && library.busy == nil && library.pending == nil &&
            !library.practice.hasSavedSession
    }

    private func startReview(_ activity: TodayActivity) async {
        guard canStartReview else { return }
        do {
            switch activity {
            case .study(let group):
                if library.beginStudyReviews(minutes: options.unlimited ? 0 : options.minutes, group: group) {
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
            case .puzzles:
                if !library.temporary, let next = try await DuePuzzleRound.load(library: library, store: store), canStartReview {
                    round = next
                    return
                }
            }
            notice = "No positions available in this group right now."
        } catch {
            if !Task.isCancelled { notice = error.localizedDescription }
        }
    }

    private func summary(_ plan: TodayPlan) -> String {
        guard plan.count > 0 else { return "No positions ready. Check your practice options or return later." }
        var text = plan.unlimited ? "Finish when you like" : "About \(Desk.count(plan.count, "position"))"
        if !plan.unlimited && plan.due > 0 {
            text += " · \(plan.due) due"
        } else if let estimate = plan.estimatedMinutes {
            text += " · about \(estimate) min"
        }
        return text
    }
}
