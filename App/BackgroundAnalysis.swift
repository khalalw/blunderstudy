import AppKit
import Combine
import SwiftUI
import TrainerCore

struct QueueSummary: Sendable {
    var queued = [LibraryGame]()
    var paused = [LibraryGame]()
    var backfill = Library.Backfill()
    var remaining = GameAnalysis.Missing()
    var phase: AnalysisPhase?

    @MainActor func status(library: Library, engineAvailable: Bool, hold: AnalysisHold?) -> String? {
        if library.analysisProblem != nil { return "Analysis paused" }
        guard !queued.isEmpty else { return paused.isEmpty ? nil : "Analysis paused" }
        guard engineAvailable else { return "Analysis queued" }
        if let hold { return hold.rawValue }
        switch phase {
        case .recent: return "Checking the newest games"
        case .players: return "Checking your moves"
        case .replies: return "Checking opponent moves"
        case nil: return library.reportingGames.isEmpty ? "Waiting for a practice answer" : "Checking a game report"
        }
    }

    // A game generation spans multiple saves. Use publication revisions to
    // recount only games whose saved decisions or queue scope changed.
    private struct Entry: Sendable {
        let imported: Date
        let revision: Int?
        let missing: GameAnalysis.Missing
    }
    private var counts = [String: Entry]()

    func refreshed(games: [LibraryGame], analyses: [String: GameAnalysis], revisions: [String: Int],
                   reporting: Set<String>, reviewSources: [String: Set<Int>] = [:]) -> Self {
        var summary = Self()
        for item in games {
            if Task.isCancelled { return self }
            let job = analyses[item.id]
            let revision = job == nil ? nil : revisions[item.id, default: 0]
            let entry: Entry
            if let saved = counts[item.id], saved.imported == item.imported, saved.revision == revision {
                entry = saved
            } else {
                entry = Entry(imported: item.imported, revision: revision, missing: (job ?? GameAnalysis(item)).missing(in: item))
            }
            summary.counts[item.id] = entry
            if let job, job.state != .idle {
                if job.state == .queued { summary.queued.append(item) } else { summary.paused.append(item) }
                summary.remaining.player += entry.missing.player
                if job.analyzesBothSides { summary.remaining.opponent += entry.missing.opponent }
            }
            if !reporting.contains(item.id) {
                summary.backfill.add(item, job: job, missing: entry.missing)
            }
        }
        if !summary.queued.isEmpty {
            summary.phase = AnalysisPhase.current(games: games, analyses: analyses, reporting: reporting,
                                                  reviewSources: reviewSources)
        }
        return summary
    }
}

extension EnvironmentValues {
    @Entry var queueSummary = QueueSummary()
    @Entry var preparingPersonalPuzzle = false
    @Entry var analysisHold: AnalysisHold? = .unknown
}

extension CommandAccess {
    // A seek or local game starts from Play or a "Play this out" workspace.
    // Block from setup onward, including root games that set training.
    func allowsIdleAnalysis(on page: Page?) -> Bool { !locked && atRoot && page != .play }
}

/// Coalesce changes while a single low-priority pass drains its snapshot.
/// The owner outlives the training hierarchy so a rapid exit from online
/// play cannot restart inference until the canceled prediction returns.
@MainActor
final class IdleAnalysisQueue {
    private let priority: TaskPriority
    private var session: UUID?
    private var latest: Int?
    private var completed: Int?
    private var notBefore = ContinuousClock.now
    private(set) var task: Task<Void, Never>?

    init(priority: TaskPriority = .utility) { self.priority = priority }

    func stop() {
        latest = nil
        task?.cancel()
    }

    func unavailable() {
        stop()
        completed = nil
    }

    // Completions can arrive faster than one pass through a large library.
    // Finish assigning the open slots, then pick up all newly freed ones.
    func refill(restart: Bool, run: @escaping @MainActor () async -> Void) {
        if restart { unavailable() }
        update((latest ?? 0) + 1, run: run)
    }

    func update(_ revision: Int?, session: UUID? = nil, debounce: Duration = .zero,
                run: @escaping @MainActor () async -> Void) {
        guard let revision else { stop(); return }
        // A hold can resume the same snapshot. A replacement engine must
        // drain the old process and reconsider even a completed snapshot.
        if self.session != session {
            unavailable()
            self.session = session
        } else if session != nil, latest != revision {
            // A Murphy snapshot can contain a game that has been removed.
            // Ordinary analysis checkpoints only change the rank revision.
            stop()
        }
        latest = revision
        notBefore = .now + debounce
        guard revision != completed, task == nil || task?.isCancelled == true else { return }
        task = Task(priority: priority) { [previous = task] in
            await previous?.value
            while !Task.isCancelled, latest != completed {
                // Wait for a quiet spell, but make progress even during a long import.
                let deadline = ContinuousClock.now + .seconds(15)
                while ContinuousClock.now < min(notBefore, deadline) {
                    do { try await Task.sleep(until: min(notBefore, deadline), clock: .continuous) }
                    catch { return }
                }
                guard !Task.isCancelled, let requested = latest else { return }
                await run()
                guard !Task.isCancelled else { return }
                completed = requested
            }
            if !Task.isCancelled { task = nil }
        }
    }
}

/// Lives at the window root so changing pages does not abandon queued work.
struct BackgroundAnalysis: ViewModifier {
    let library: Library
    let ranks: IdleAnalysisQueue
    let murphy: IdleAnalysisQueue
    let canRunIdleAnalysis: Bool
    @State private var maiaAvailable = false
    @State private var murphyAvailable = false
    @State private var reportPractice = false
    @State private var installationCheck = 0
    @Environment(LocalEngine.self) private var engine
    @State private var hold: AnalysisHold? = .unknown
    @State private var sleeping = false
    @State private var thermals = AnalysisThermals()
    @State private var reduced = false

    @State private var summary = QueueSummary()
    @State private var pool = AnalysisPool()
    @State private var refills = IdleAnalysisQueue()
    @State private var scannedRevision: EndingScan?
    private struct SummaryRevision: Equatable {
        let revision: Int
        let reporting: Set<String>
    }
    private struct Schedule: Equatable {
        let revision, completions: Int
        let policy: Policy
    }
    private struct Policy: Equatable {
        let epoch: UUID?
        let queueRevision: Int
        let practice: Int
        let reporting: Set<String>
        let hold: AnalysisHold?
        let reduced: Bool
        let paused: [Bool]
        let problems: [String?]
        let ready: Bool
        let now: Date
    }
    @AppStorage("episodes.paused") private var episodesPaused = false
    @AppStorage("mixed.paused") private var mixedPaused = false
    @AppStorage("puzzles.paused") private var puzzlesPaused = false
    @State private var now = Date.now

    struct EndingScan: Equatable {
        let analysis: Int
        let installation: Int

        func permitted(hold: AnalysisHold?) -> Self? { hold == nil ? self : nil }

        // A scan can publish analyses of its own, but it cannot cover a
        // table selection that arrived while it was running.
        func completed(at revision: Int) -> Self {
            Self(analysis: revision, installation: installation)
        }
    }

    static func pendingEndingScan(_ library: Library, after scanned: EndingScan?,
                                  using tables: EndgameTables = .shared) -> EndingScan? {
        guard library.ready, library.busy == nil, !library.temporary, library.analysisProblem == nil,
              library.reportingGames.isEmpty else { return nil }
        let current = EndingScan(analysis: library.analysisChangeNumber, installation: tables.installationGeneration)
        return current == scanned ? nil : current
    }

    private var pendingEndings: EndingScan? {
        guard !library.gameAnalysisActive, !engine.interactiveAnalysisActive else { return nil }
        return Self.pendingEndingScan(library, after: scannedRevision)
    }

    struct MurphyPass: Equatable {
        let revision: Int
        let session: UUID
    }

    static func pendingMurphy(_ library: Library, enabled: Bool, reportPractice: Bool, hold: AnalysisHold?,
                              engine: String?, session: UUID?) -> MurphyPass? {
        guard enabled, !reportPractice, hold == nil, engine == "Stockfish 19", let session,
              library.ready, !library.temporary, !library.games.isEmpty else { return nil }
        return MurphyPass(revision: library.murphyRevision, session: session)
    }

    func body(content: Content) -> some View {
        let rankable = maiaAvailable && library.ready && !library.temporary && library.maiaRevision > 0 && !library.analyses.isEmpty
        let pending = pendingEndings
        let monitoring = engine.url != nil || pending != nil || rankable
        let rankRevision = rankable && canRunIdleAnalysis && hold == nil ? library.maiaRevision : nil
        let scoring = Self.pendingMurphy(library, enabled: murphyAvailable && canRunIdleAnalysis,
                                         reportPractice: reportPractice, hold: hold,
                                         engine: engine.name, session: engine.interactiveSession)
        let policy = Policy(epoch: engine.backgroundSession, queueRevision: library.queueRevision,
            practice: library.practiceChangeNumber, reporting: library.reportingGames, hold: hold, reduced: reduced,
            paused: [puzzlesPaused, mixedPaused, episodesPaused, !canRunIdleAnalysis, library.labBlocksBackgroundWork],
            problems: [library.busy, library.analysisProblem, library.episodeProblem, library.mixedProblem, library.puzzleProblem],
            ready: library.ready, now: now)
        let schedule = Schedule(revision: library.changeNumber, completions: pool.completions, policy: policy)
        let workspace = NSWorkspace.shared.notificationCenter
        let endingRevision = pending?.permitted(hold: hold)
        content
            .modifier(PuzzleRefillHost(library: library))
            .environment(\.analysisHold, hold)
            .environment(\.queueSummary, summary)
            .environment(\.preparingPersonalPuzzle, pool.preparingPersonalPuzzle)
            .task(id: SummaryRevision(revision: schedule.revision, reporting: policy.reporting)) {
                let worker = Task.detached(priority: .utility) {
                    [summary, games = library.games, analyses = library.analyses,
                     revisions = library.analysisRevisions, reporting = policy.reporting, sources = library.reviewSources] in
                    summary.refreshed(games: games, analyses: analyses, revisions: revisions, reporting: reporting,
                                      reviewSources: sources)
                }
                let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                if !Task.isCancelled { summary = result }
            }
            .task(id: installationCheck) {
                let available = await MaiaOpponent.verifiedInstallation()
                let verified = available ? await MurphyPredictor.verifiedInstallation() : false
                guard !Task.isCancelled else { return }
                maiaAvailable = available
                murphyAvailable = verified
                if !available {
                    ranks.unavailable()
                    library.clearMaiaRanks()
                }
                if !verified {
                    murphy.unavailable()
                    library.clearMurphyScores()
                }
            }
            .onChange(of: canRunIdleAnalysis) {
                if !canRunIdleAnalysis { pool.stopWitnessChecks() }
            }
            .onChange(of: rankRevision, initial: true) { _, revision in
                ranks.update(revision, debounce: library.gameAnalysisActive ? .seconds(3) : .zero) {
                    let available = await library.refreshMaiaRanks()
                    if !available && !Task.isCancelled {
                        maiaAvailable = false
                        murphyAvailable = false
                        library.clearMurphyScores()
                        ranks.unavailable()
                        murphy.unavailable()
                    }
                }
            }
            .onPreferenceChange(ReportPracticeKey.self) { reportPractice = $0 }
            .onChange(of: engine.interactiveSession) {
                library.clearMurphyScores()
            }
            .onChange(of: scoring, initial: true) { _, pass in
                murphy.update(pass?.revision, session: pass?.session,
                              debounce: library.gameAnalysisActive ? .seconds(3) : .zero) {
                    await library.refreshMurphy(using: engine)
                }
            }
            .onReceive(workspace.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                ranks.stop()
                murphy.stop()
                refills.unavailable()
                pool.stop()
                sleeping = true
                hold = .sleeping
                engine.updatePool(hold: hold, reduced: reduced)
            }
            .onReceive(workspace.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                sleeping = false
                refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                installationCheck += 1
                // A table installation may have finished while the app was inactive.
                scannedRevision = nil
                library.retryTables()
            }
            .task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    now = .now
                }
            }
            .onChange(of: schedule, initial: true) { previous, current in
                if monitoring { refresh() }
                refills.refill(restart: previous.policy != current.policy) {
                    await pool.update(library: library, engine: engine, hold: hold, reduced: reduced, puzzles: !puzzlesPaused,
                                      mixed: !mixedPaused, episodes: !episodesPaused, recheckWitnesses: canRunIdleAnalysis)
                }
            }
            .onDisappear {
                ranks.stop()
                murphy.stop()
                refills.unavailable()
                pool.stop()
            }
            .task(id: endingRevision, priority: .utility) {
                guard let endingRevision else { return }
                while !Task.isCancelled {
                    refresh()
                    guard pendingEndings?.permitted(hold: hold) == endingRevision else { return }
                    if let revision = await library.refreshEndings() {
                        guard !Task.isCancelled else { return }
                        scannedRevision = endingRevision.completed(at: revision)
                        return
                    }
                    // Retry transient disk problems without a busy loop.
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
            .task(id: monitoring) {
                guard monitoring else { hold = .unknown; return }
                while !Task.isCancelled {
                    refresh()
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                }
            }
    }

    private func refresh() {
        let info = ProcessInfo.processInfo
        let thermal = info.thermalState
        let state = thermals.update(warm: thermal == .fair, hot: thermal == .serious || thermal == .critical,
                                    uptime: info.systemUptime)
        reduced = state.reduced
        hold = AnalysisHold.reason(lowPower: info.isLowPowerModeEnabled,
                                   hot: state.hold, sleeping: sleeping)
    }
}

struct AnalysisBar: View {
    let library: Library
    @Environment(LocalEngine.self) private var engine
    @Environment(EngineConnection.self) private var connection: EngineConnection?
    @Environment(\.analysisHold) private var hold
    @Environment(\.queueSummary) private var summary

    private var activity: String {
        let local = "Mac · \(engine.localRunning) active"
        if engine.remoteScreening && !library.temporary {
            return local + "    Private worker · \(engine.workerRunning) active"
        }
        return local
    }

    var body: some View {
        let queued = summary.queued, paused = summary.paused
        let hasQueue = !queued.isEmpty || !paused.isEmpty || library.analysisProblem != nil
        let needsPermission = !library.temporary && connection?.workerNeedsPermission == true
        if hasQueue || needsPermission {
            HStack(spacing: 12) {
                Image(systemName: "cpu").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    if hasQueue {
                        let games = Desk.count(queued.count + paused.count, "game")
                        let moves = summary.remaining
                        Text(summary.status(library: library, engineAvailable: engine.url != nil, hold: hold) ?? "Analysis")
                            .font(.headline)
                        Text("\(games) left  ·  Your moves \(moves.player)  ·  Opponent moves \(moves.opponent)")
                            .monospacedDigit()
                            .accessibilityLabel("\(games) left, \(moves.player) of your moves and \(moves.opponent) opponent moves remaining")
                    }
                    if let issue = library.analysisProblem {
                        Text(issue).font(.callout)
                    } else if !queued.isEmpty {
                        if engine.url == nil {
                            AnalysisSettingsLink { Text("Connect Stockfish to continue") }
                        } else if hold == nil && library.gameAnalysisActive {
                            Text(activity + (paused.isEmpty ? "" : "    \(paused.count) paused"))
                                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    if needsPermission {
                        HStack(spacing: 6) {
                            Text("Your private worker needs permission to check both sides.")
                            AnalysisSettingsLink(topic: .worker) { Text("Review in Settings") }.buttonStyle(.link)
                        }.font(.callout)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if engine.remoteScreening && !library.temporary {
                    Button("Use local") {
                        engine.useLocalAnalysis()
                        library.retryAnalysis()
                    }
                }
                if library.analysisProblem != nil {
                    Button("Retry") { library.retryAnalysis() }
                }
                if !queued.isEmpty {
                    Button("Pause all") { library.setAnalysis(.paused, for: queued) }
                } else if !paused.isEmpty {
                    Button("Resume all") { library.setAnalysis(.queued, for: paused) }
                }
            }
            .padding(12)
            .background(Desk.surface, in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

struct GameAnalysisActions: View {
    var primary = false
    let item: LibraryGame
    let library: Library

    var body: some View {
        let job = library.analyses[item.id]
        let remaining = job?.pendingAnalysis(in: item).count ?? item.game.moves.count
        if remaining > 0 {
            if job?.state == .queued {
                Button("Pause analysis") { library.setAnalysis(.paused, for: [item]) }
                    .buttonStyle(DeskButton())
            } else {
                let title = job?.state == .paused ? "Resume analysis" :
                    (remaining < item.game.moves.count ? "Analyze missing moves" : "Analyze game")
                Button(title) {
                    library.setAnalysis(.queued, for: [item])
                }.buttonStyle(DeskButton(primary: primary))
            }
            if job?.state == .queued || job?.state == .paused {
                Button("Remove from queue", systemImage: "xmark.circle") { library.setAnalysis(.idle, for: [item]) }
                    .buttonStyle(DeskButton(inset: 8)).labelStyle(.iconOnly).help("Remove from queue")
            }
        }
    }
}

extension GameAnalysis {
    var queueStatus: String {
        switch state {
        case .queued: "  ·  Queued"
        case .paused: "  ·  Paused"
        case .idle: ""
        }
    }

    func analysisTotal(in item: LibraryGame) -> Int {
        analyzesBothSides ? item.game.moves.count : item.playerPlies.count
    }

    func progress(in item: LibraryGame) -> String {
        let total = analysisTotal(in: item)
        return "\(total - pendingAnalysis(in: item).count)/\(total) moves checked" + queueStatus
    }

    func materialProgress(in item: LibraryGame) -> String {
        let plies = item.playerPlies
        let screened = plies.count { results[$0]?.assessment.material?.current == true }
        return "\(screened)/\(plies.count) moves screened" + queueStatus
    }
}
