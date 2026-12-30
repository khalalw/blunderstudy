import AppKit
import Combine
import SwiftUI
import TrainerCore

struct QueueSummary: Sendable {
    var queued = [LibraryGame]()
    var paused = [LibraryGame]()
    var backfill = Library.Backfill()
}

extension EnvironmentValues {
    @Entry var queueSummary = QueueSummary()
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
    @State private var reportPractice = false
    @State private var installationCheck = 0
    @Environment(LocalEngine.self) private var engine
    @State private var hold: AnalysisHold? = .unknown
    @State private var sleeping = false
    @State private var thermals = AnalysisThermals()
    @State private var reduced = false

    @State private var summary = QueueSummary()
    @State private var pool = AnalysisPool()
    @State private var scannedRevision: EndingScan?
    private struct SummaryRevision: Equatable {
        let revision: Int
        let reporting: Set<String>
    }
    private struct Schedule: Equatable {
        let epoch: UUID?
        let revision, completions: Int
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
        guard summary.queued.isEmpty, !engine.interactiveAnalysisActive else { return nil }
        return Self.pendingEndingScan(library, after: scannedRevision)
    }

    struct MurphyPass: Equatable {
        let revision: Int
        let session: UUID
    }

    static func pendingMurphy(_ library: Library, enabled: Bool, reportPractice: Bool, hold: AnalysisHold?,
                              engine: String?, session: UUID?) -> MurphyPass? {
        guard library.murphyWatchEnabled, enabled, !reportPractice, hold == nil, engine == "Stockfish 19", let session,
              library.ready, !library.temporary, !library.games.isEmpty else { return nil }
        return MurphyPass(revision: library.murphyRevision, session: session)
    }

    func body(content: Content) -> some View {
        let rankable = maiaAvailable && library.ready && !library.temporary && library.maiaRevision > 0 && !library.analyses.isEmpty
        let pending = pendingEndings
        let monitoring = engine.url != nil || pending != nil || rankable
        let rankRevision = rankable && canRunIdleAnalysis && hold == nil ? library.maiaRevision : nil
        let watch = Self.pendingMurphy(library, enabled: maiaAvailable && canRunIdleAnalysis,
                                       reportPractice: reportPractice, hold: hold,
                                       engine: engine.name, session: engine.interactiveSession)
        let schedule = Schedule(epoch: engine.backgroundSession, revision: library.changeNumber,
            completions: pool.completions, reporting: library.reportingGames, hold: hold, reduced: reduced,
            paused: [puzzlesPaused, mixedPaused, episodesPaused, !canRunIdleAnalysis],
            problems: [library.busy, library.analysisProblem, library.episodeProblem, library.mixedProblem, library.puzzleProblem],
            ready: library.ready, now: now)
        let workspace = NSWorkspace.shared.notificationCenter
        let endingRevision = pending?.permitted(hold: hold)
        content
            .modifier(PuzzleRefillHost(library: library, screening: !summary.queued.isEmpty))
            .environment(\.analysisHold, hold)
            .environment(\.queueSummary, summary)
            .task(id: SummaryRevision(revision: schedule.revision, reporting: schedule.reporting)) {
                let worker = Task.detached(priority: .utility) { [games = library.games, analyses = library.analyses, reporting = schedule.reporting] in
                    var summary = QueueSummary()
                    for item in games {
                        let job = analyses[item.id]
                        if job?.state == .paused { summary.paused.append(item); continue }
                        if job?.state == .queued {
                            summary.queued.append(item)
                            if job?.analyzesBothSides == true { continue }
                        }
                        if !reporting.contains(item.id) {
                            summary.backfill.add(item, job: job, missing: (job ?? GameAnalysis(item)).missing(in: item))
                        }
                    }
                    return summary
                }
                let result = await worker.value
                if !Task.isCancelled { summary = result }
            }
            .task(id: installationCheck) {
                let available = await MaiaOpponent.verifiedInstallation()
                guard !Task.isCancelled else { return }
                maiaAvailable = available
                if !available {
                    ranks.unavailable()
                    murphy.unavailable()
                    library.clearMaiaRanks()
                }
            }
            .onChange(of: canRunIdleAnalysis) {
                if !canRunIdleAnalysis { pool.stopWitnessChecks() }
            }
            .onChange(of: rankRevision, initial: true) { _, revision in
                ranks.update(revision, debounce: library.hasQueuedAnalysis ? .seconds(3) : .zero) {
                    let available = await library.refreshMaiaRanks()
                    if !available && !Task.isCancelled {
                        maiaAvailable = false
                        ranks.unavailable()
                        murphy.unavailable()
                    }
                }
            }
            .onPreferenceChange(ReportPracticeKey.self) { reportPractice = $0 }
            .onChange(of: watch, initial: true) { _, pass in
                murphy.update(pass?.revision, session: pass?.session,
                              debounce: library.hasQueuedAnalysis ? .seconds(3) : .zero) {
                    await library.refreshMurphy(using: engine)
                }
            }
            .onReceive(workspace.publisher(for: NSWorkspace.willSleepNotification)) { _ in
                ranks.stop()
                murphy.stop()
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
            .task(id: schedule, priority: .utility) {
                if monitoring { refresh() }
                await pool.update(library: library, engine: engine, hold: hold, reduced: reduced, puzzles: !puzzlesPaused,
                            mixed: !mixedPaused, episodes: !episodesPaused, recheckWitnesses: canRunIdleAnalysis)
            }
            .onDisappear {
                ranks.stop()
                murphy.stop()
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
    @Environment(\.analysisHold) private var hold
    @Environment(\.queueSummary) private var summary

    var body: some View {
        let queued = summary.queued, paused = summary.paused
        if !queued.isEmpty || !paused.isEmpty || library.analysisProblem != nil {
            HStack(spacing: 12) {
                Image(systemName: "cpu").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    let route = engine.remoteScreening && !library.temporary ? "Local analysis + private worker" : "Local analysis"
                    Text("\(route)  ·  \(queued.count) queued  ·  \(paused.count) paused")
                        .font(.headline)
                    if let issue = library.analysisProblem {
                        Text(issue).font(.callout)
                    } else if !queued.isEmpty {
                        if engine.url == nil {
                            AnalysisSettingsLink { Text("Connect Stockfish to continue") }
                        } else {
                            Text(hold?.rawValue ?? "\(engine.automatic.preset.rawValue) · Newest games first")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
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
