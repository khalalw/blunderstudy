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
    var page: Binding<Page?>?
    @Environment(\.startToday) private var startToday
    @Environment(EngineConnection.self) private var connection: EngineConnection?
    @Environment(\.analysisHold) private var hold
    @Environment(\.queueSummary) private var queue
    @Environment(\.reviewBadge) private var badge
    var resources = TodayResources()
    var store = ReferencePuzzleStore.shared
    var linkedCollections: @MainActor () async -> Set<String> = { await ReferenceShelf.linkedCollections() }
    @State private var plan: TodayPlan?
    @State private var nextReview: Date?
    @State private var previewAnalysis: Int?
    @State private var refresh = 0
    @State private var preparingPreview: Request?
    @Environment(\.isEnabled) private var enabled
    @State private var launch: Launch?
    @State private var round: DuePuzzleRound?
    @State private var notice: String?
    private var starting: Bool { launch != nil }
    private var checkingReview: Bool {
        if case .review = launch { return true }
        return false
    }

    private enum Launch: Equatable {
        case daily, fiveMinutes, catchUp
        case review(TodayActivity)
    }

    private enum Request: Equatable {
        case preview(Date, games: Int, reviewRevision: Int, refresh: Int)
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
            ?? .preview(now, games: library.gamesChangeNumber, reviewRevision: badge.previewRevision, refresh: refresh)
        let inputs = Inputs(request: request, range: resources.range)
        let needsRefresh = enabled && !starting && preparingPreview == nil && !options.samples &&
            !library.games.isEmpty && plan?.personal == false && previewAnalysis != library.analysisChangeNumber
        VStack(alignment: .leading, spacing: 12) {
            TodayReviews(badge: badge, estimate: plan.map(summary) ?? "Checking available positions…") {
                notice = nil
                launch = .review($0)
            }
            .disabled(starting)
            if let plan, plan.count > 0 {
                Text(reason(plan)).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                if !options.samples, badge.count == 0, plan.due == 0, let nextReview, nextReview > now {
                    Text("Next review \(nextReview.formatted(.dateTime.weekday().month().day().hour().minute()))")
                        .font(.callout).foregroundStyle(Desk.muted)
                }
            }
            if let notice {
                Text(notice).font(.callout).foregroundStyle(Desk.muted)
            }
            if checkingReview {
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
                if plan?.count != 0 && (options.minutes > 5 || options.unlimited || canCatchUp) {
                    ViewThatFits(in: .horizontal) {
                        HStack { shortcuts }.fixedSize()
                        VStack(alignment: .leading) { shortcuts }
                    }
                    .buttonStyle(QuietButton()).disabled(starting)
                }
            }
            if library.games.isEmpty && !library.temporary && !badge.hasChoices {
                let empty = library.chessAccounts.isEmpty && library.lichessAccounts.isEmpty
                VStack(alignment: .leading, spacing: 7) {
                    Text(empty ? "Add your games to practice the moves you missed." :
                         "Import a completed game or check your sync in Accounts.")
                        .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                    AddGamesMenu(library: library, sync: $sync).disabled(starting)
                }
                .padding(14).background(Desk.inset, in: RoundedRectangle(cornerRadius: 9))
            } else if !options.samples && !library.games.isEmpty {
                gameStatus
                    .font(.callout).foregroundStyle(Desk.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .disabled(starting)
            }
        }
        // Throttle analysis writes without cancelling a draw or delaying Return.
        .task(id: needsRefresh) {
            guard needsRefresh else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            refresh += 1
        }
        .onChange(of: startToday.wrappedValue, initial: true) {
            if startToday.wrappedValue {
                startToday.wrappedValue = false
                launch = .daily
            }
        }
        .onChange(of: enabled) {
            // A covered Today stays mounted. A daily start can also disable
            // itself while beginToday redraws a stale plan, including shortcuts.
            if !enabled, checkingReview || library.busy == nil { launch = nil }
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
            let analysis = library.analysisChangeNumber
            let short = request == .start(.fiveMinutes)
            let unlimited = options.unlimited && !short
            let selection = await library.todayPlan(minutes: short ? 5 : options.minutes, unlimited: unlimited,
                                                    samples: options.samples, linked: linked,
                                                    range: inputs.range, store: store, includeStudies: options.includeStudies,
                                                    firstOnly: unlimited && launch != .catchUp,
                                                    emphasis: launch == .catchUp ? .catchUp : options.emphasis, previous: plan)
            guard !Task.isCancelled else { return }
            preparingPreview = nil
            if case .preview = request {
                previewAnalysis = analysis
                plan = selection
                if !options.samples, launch == nil, badge.count == 0, selection?.due == 0 {
                    let date = await library.practice.nextTodayReview(games: library.gamesByID, analyses: library.analyses,
                        linked: linked, store: store, includeStudies: options.includeStudies)
                    if !Task.isCancelled { nextReview = date }
                } else {
                    nextReview = nil
                }
            } else {
                if enabled, request == launch.map(Request.start), let selection, selection.count > 0,
                   await library.beginToday(selection), !Task.isCancelled {
                    training = true
                } else if !Task.isCancelled {
                    notice = launch == .catchUp ? "No reviews available right now." :
                        "Couldn’t start practice. Check your options and try again."
                    launch = nil
                }
            }
        }
    }

    private var canCatchUp: Bool { !options.samples && badge.count > 3 }

    @ViewBuilder private var shortcuts: some View {
        if options.unlimited || options.minutes > 5 {
            Button("5 minutes today") { notice = nil; launch = .fiveMinutes }
                .help("Start a five-minute session without changing your usual length")
        }
        if canCatchUp {
            Button("Review up to three") { notice = nil; launch = .catchUp }
                .help("Start with the oldest reviews. The rest keep their dates.")
        }
    }

    private func reason(_ plan: TodayPlan) -> String {
        if plan.due > 0 {
            return badge.count > 1 ? "Oldest reviews first. See what you can still solve without a hint." :
                "Try the review without a hint. Can you find the move again?"
        }
        if options.samples || (library.games.isEmpty && !badge.hasChoices) {
            return "Try an included position. Choose a move, then compare it with the solution."
        }
        return "Before you play your move, look for your opponent’s strongest reply."
    }

    @ViewBuilder private var gameStatus: some View {
        let ready = plan?.personal == true
        let status = queue.status(library: library, engineAvailable: resources.engineAvailable, hold: hold)
        let hasWork = queue.backfill.moves.player > 0 || !queue.queued.isEmpty || !queue.paused.isEmpty
        VStack(alignment: .leading, spacing: 7) {
            if ready {
                Label("A position from your games is ready.", systemImage: "checkmark.circle")
                    .foregroundStyle(.primary)
            }
            if !library.games.contains(where: \.automaticPractice) {
                Text("Only rated rapid and blitz games from sync enter automatic practice. Review other games in Games.")
            } else if library.analysisProblem != nil {
                Text("Analysis paused. Open Games to see what happened and retry.")
            } else if !queue.paused.isEmpty && queue.queued.isEmpty {
                Text("Analysis paused. Resume in Games when you’re ready.")
            } else if hasWork && !resources.engineAvailable {
                if connection?.checking == true {
                    Text("Checking Stockfish before analysis starts…")
                } else {
                    Text(connection?.message ?? "Stockfish is disconnected.")
                    AnalysisSettingsLink { Label("Check Stockfish settings", systemImage: "cpu") }
                        .buttonStyle(QuietButton())
                }
            } else if let status {
                let count = Desk.count(queue.queued.count + queue.paused.count, "game")
                Text("\(status) · \(count) left" + (queue.paused.isEmpty ? "" : " · \(queue.paused.count) paused"))
                if !ready, let plan, plan.count > 0 { Text("You can practice while you wait.") }
            } else if queue.backfill.moves.player > 0 {
                Text("Some of your moves haven’t been checked. Start analysis in Games.")
            } else if !ready, let plan, plan.count > 0, plan.due == 0, nextReview == nil {
                Text("No new positions from your games right now. You can still practice.")
            }
            if let page, hasWork || library.analysisProblem != nil {
                Button("Open Games") { page.wrappedValue = .games }.buttonStyle(.link)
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
        if let estimate = plan.estimatedMinutes {
            text += " · about \(estimate) min"
        }
        return text
    }
}
