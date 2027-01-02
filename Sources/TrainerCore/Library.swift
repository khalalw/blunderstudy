import Foundation
import Observation
import Synchronization

public struct ImportBatch: Sendable, Identifiable {
    public let id = UUID()
    public let games: [Game]
    public let issues: [String]
    public let duplicates: Int

    public let names: [String]

    private static func playerNames(in games: [Game]) -> [String] {
        var counts = [String: Int]()
        for game in games {
            for key in ["White", "Black"] {
                if let name = game.tags[key], !name.isEmpty, name != "?" {
                    counts[name, default: 0] += 1
                }
            }
        }
        return counts.keys.sorted {
            counts[$0] == counts[$1] ? $0 < $1 : counts[$0, default: 0] > counts[$1, default: 0]
        }
    }

    public func matching(_ name: String, fallback: BoardPerspective) -> [LibraryGame] {
        let now = Date.now
        return games.compactMap { game in
            let side: BoardPerspective
            if name.isEmpty {
                guard !game.fromArchive else { return nil }
                side = fallback
            } else {
                let white = game.tags["White"]?.caseInsensitiveCompare(name) == .orderedSame
                let black = game.tags["Black"]?.caseInsensitiveCompare(name) == .orderedSame
                guard white != black else { return nil }
                side = white ? .white : .black
            }
            return LibraryGame(game: game, side: side, imported: now)
        }
    }

    public init(game: Game, existing: [LibraryGame]) {
        self.init(report: PGNReport(games: [game], errors: []), existing: existing)
    }

    public init(report: PGNReport, existing: [LibraryGame]) {
        var known = Dictionary(existing.map { ($0.game.id, $0.game) }, uniquingKeysWith: { first, _ in first })
        var games = [Game]()
        var issues = report.errors
        var duplicates = 0
        for (index, game) in report.games.enumerated() {
            if let previous = known[game.id], previous.sync?.hasFile != false {
                if let a = previous.archive, let b = game.archive, a != b {
                    issues.append("Record \(index + 1) has conflicting archive metadata. The original was kept.")
                } else if previous.raw.reversed().drop(while: { $0 <= 32 }).elementsEqual(
                    game.raw.reversed().drop(while: { $0 <= 32 })
                ) {
                    duplicates += 1
                } else {
                    issues.append("Record \(index + 1) conflicts with a game using the same identifier. The original was kept.")
                }
            } else {
                known[game.id] = game
                games.append(game)
            }
        }
        self.games = games
        self.names = Self.playerNames(in: games)
        self.issues = issues
        self.duplicates = duplicates
    }
}

/// UI mutations are published only after the corresponding SQLite commit succeeds.
/// PGN replay and queue selection run on the cooperative executor.
@MainActor @Observable
public final class Library {
    public internal(set) var lichessProgress: String?
    public internal(set) var syncProgress: String?
    var accounts = SyncAccounts()
    public internal(set) var games: [LibraryGame] = [] {
        didSet {
            gamesByID = games.indexed
            gamesChangeNumber += 1
            analysisSchedule.gamesChanged()
            #if os(macOS)
            clearMurphyScores()
            observedPlies.removeAll()
            #endif
        }
    }
    package private(set) var gamesChangeNumber = 0
    public private(set) var gamesByID: [String: LibraryGame] = [:]
    /// View lifetime only. Restoring a saved run never puts it on screen.
    package var labOnScreen = false
    public private(set) var practice = Practice() {
        didSet {
            if labOnScreen && practice.lab.current == nil { labOnScreen = false }
            // Replay saves share the unchanged arrays. Only issued exercises
            // and deferred attempts can change which reviews are protected.
            if oldValue.active?.items != practice.active?.items || oldValue.attempts != practice.attempts {
                reviewSources = practice.reviewSources
            }
            practiceChangeNumber += 1
        }
    }
    /// Practice observers need not restart on every background analysis checkpoint.
    public private(set) var practiceChangeNumber = 0
    package private(set) var reviewSources = [String: Set<Int>]()
    public internal(set) var analyses: [String: GameAnalysis] = [:] {
        didSet { analysisChangeNumber += 1 }
    }
    /// Ending scans depend on published analyses, independent of practice saves.
    public private(set) var analysisChangeNumber = 0
    /// Adding or resuming work can move the scheduler back to an earlier
    /// phase. Ordinary saves within a game leave the current refill valid.
    package private(set) var queueRevision = 0
    /// Idle results include finished games, rechecks and saved puzzle proofs.
    /// Individual moves in a running job cannot unlock a personal puzzle.
    private(set) var puzzleInputsRevision = 0
    // A job generation can span several screening results and opponent replies.
    // Track publication separately so unrelated checkpoints leave review alone.
    package private(set) var analysisRevisions = [String: Int]()
    @ObservationIgnored private(set) var dailyReportCache = DailyReports.Cache()

    private func resetAnalysisVersions() {
        analysisRevisions.removeAll()
        drafts.removeAll()
        // An older planner may still finish after a reload. Retire its cache too.
        dailyReportCache = DailyReports.Cache()
    }

    public func analysisVersion(for id: String) -> Int? {
        analyses[id] == nil ? nil : analysisRevisions[id, default: 0]
    }

    let analysisSchedule = AnalysisSchedule()
    public var analysisProblem: String? { analysisSchedule.analysisProblem }
    public var mixedProblem: String? { analysisSchedule.mixedProblem }
    public var puzzleProblem: String? { analysisSchedule.puzzleProblem }
    public var episodeProblem: String? { analysisSchedule.episodeProblem }
    var drafts = [String: BackgroundDraft]()

    public func draftScores(for item: LibraryGame, using engine: LocalEngine) -> [Int: Double] {
        guard let draft = drafts[item.id], draft.session == engine.backgroundSession,
              analyses[item.id]?.generation == draft.generation else { return [:] }
        return draft.scores
    }

    enum ReviewInProgress: LocalizedError {
        case report, move

        var errorDescription: String? {
            switch self {
            case .report: "A report is running for this game. Wait for it to finish or cancel it first."
            case .move: "A move is already being checked in this game."
            }
        }
    }

    @MainActor private final class ReviewRequest {
        let kind: ReviewInProgress
        // Cancellation is synchronous, even when the engine is still draining.
        nonisolated let stopping = Mutex(false)
        var waiters = [CheckedContinuation<Bool, Never>]()

        init(_ kind: ReviewInProgress) { self.kind = kind }
    }

    private var reportRequests = [String: ReviewRequest]()
    public var reportingGames: Set<String> { Set(reportRequests.keys) }
    /// A restored game can share an ID with a different revision of the same game.
    package private(set) var restoreGeneration = 0
    public private(set) var ready = false {
        didSet { if !ready { insightReports.invalidate() } }
    }
    public internal(set) var busy: String?
    public var problem: String?
    public var pending: ImportBatch?
    #if os(macOS)
    public private(set) var maiaRevision = 0
    @ObservationIgnored var maiaCache: MaiaScoreCache?
    @ObservationIgnored var maiaScores = [Exercise: MaiaScore]()
    private var murphyInputs = 0
    @ObservationIgnored private(set) var pickWrite: Task<Void, Never>?
    @ObservationIgnored private var murphyScannedEngine: String?
    @ObservationIgnored private var observedPlies = [String: Set<Int>]()
    public var murphyRevision: Int { murphyInputs + practiceChangeNumber }

    package func clearMurphyScores() {
        murphyScores.removeAll()
        murphyScannedEngine = nil
        murphyInputs += 1
    }

    package func refreshMurphy(using engine: LocalEngine) async {
        await refreshMurphy(using: engine, fastModel: MurphyFast.location)
    }

    func refreshMurphy(using engine: LocalEngine, fastModel: URL) async {
        guard ready, !temporary, let store, !games.isEmpty, !Task.isCancelled else { return }
        let file = MurphyCache.location(for: store.file)
        let revision = murphyRevision
        do {
            await pickWrite?.value
            try Task.checkCancellation()
            let worker = try await engine.murphyEngine()
            guard revision == murphyRevision else { return }
            let stats = try await MurphyScoring.run(games: games, engine: worker, fastModel: fastModel, file: file,
                practice: practice, analyses: analyses, scan: worker.digest != murphyScannedEngine,
                publish: { scores in
                    guard !Task.isCancelled, revision == self.murphyRevision else { return }
                    self.murphyScores.merge(scores) { _, new in new }
                }, observed: { plies in
                    guard !Task.isCancelled, revision == self.murphyRevision else { return }
                    self.observedPlies = plies
                })
            if !Task.isCancelled, revision == murphyRevision, stats.failed.isEmpty {
                murphyScannedEngine = worker.digest
            }
        } catch {
            // A missing or unusable forecast never blocks normal practice.
        }
    }
    #endif
    @ObservationIgnored private(set) var murphyScores = [Exercise: MurphyForecast]() {
        didSet { murphyGeneration += 1 }
    }
    @ObservationIgnored private(set) var murphyGeneration = 0

    func recordMurphyPicks(_ picks: [Exercise: MurphyPick]) {
        #if os(macOS)
        guard !picks.isEmpty, let store, let set = practice.active, let log = practice.measurements else { return }
        var records = [UUID: MurphyPick]()
        for (exercise, pick) in picks {
            if let i = log.index(set.observationID, .exercise(exercise)) { records[log.records[i].id] = pick }
        }
        guard !records.isEmpty else { return }
        let file = MurphyCache.location(for: store.file)
        // Never suspend the start action after publishing the active session.
        pickWrite = Task.detached(priority: .utility) { [previous = pickWrite, records] in
            await previous?.value
            try? MurphyCache.record(records, file: file)
        }
        #endif
    }

    @ObservationIgnored private var store: LocalStore?
    private let writer = DispatchQueue(label: "Blunderstudy.Library.writer", qos: .userInitiated)
    private var pendingWrite: (write: LibraryWrite, jobs: [GameAnalysis])?
    package let insightReports = InsightReportCache()
    private var revision = 0 {
        didSet { insightReports.removeAll() }
    }
    public var changeNumber: Int { revision }
    @ObservationIgnored private var memoryOnly = false

    public init() {}

    public func open(file: URL) async {
        guard !ready, busy == nil else { return }
        busy = "Opening your library…"
        defer { busy = nil }
        do {
            let (storage, games, practice, revision, analyses, sync, notice) = try await Self.restore(file)
            try Task.checkCancellation()
            self.accounts = sync
            self.analyses = analyses
            resetAnalysisVersions()
            #if os(macOS)
            if !analyses.isEmpty { maiaRevision += 1 }
            #endif
            self.revision = revision
            self.games = games
            self.practice = practice
            store = storage
            memoryOnly = storage == nil
            ready = true
            let batch = analysisBatch
            let upgrades = games.compactMap { item -> GameAnalysis? in
                guard var job = analyses[item.id], job.queueUpgrade(in: item, batch: batch) else { return nil }
                return job
            }
            await checkpoint { upgrades }
            if let notice { problem = [notice, problem].compactMap { $0 }.joined(separator: "\n") }
        } catch is CancellationError {
            return
        } catch {
            problem = "Couldn’t open the library. Your saved data has been left intact. \(error.localizedDescription)"
        }
    }

    public var canCompactHistory: Bool {
        ready && !memoryOnly && busy == nil && pending == nil && pendingWrite == nil &&
            syncProgress == nil && lichessProgress == nil && reportRequests.isEmpty
    }

    public func compactHistory() async throws -> HistoryCleanup.Result {
        try Task.checkCancellation()
        guard canCompactHistory, let storage = store else {
            throw StorageError("Wait until the saved library is idle before cleaning up.")
        }
        // LocalStore opens connections only inside transactions. The only
        // asynchronous writer is pendingWrite. Detach before yielding so even
        // a delayed checkpoint or provider retry cannot open the database.
        busy = "Compacting history…"
        ready = false
        store = nil
        defer { busy = nil }

        // Once pruning starts, finish verification and reload even if the
        // Settings view closes. VACUUM can fail after the revision changed.
        let file = storage.file
        let (outcome, reopened) = await Task.detached(priority: .userInitiated) { [revision] in
            let outcome = Result { try HistoryCleanup.compact(file, expectedRevision: revision) }
            return (outcome, Result { try HistoryCleanup.checked(file) })
        }.value
        guard case .success(let state) = reopened else {
            let reason: String
            if case .failure(let error) = outcome { reason = error.localizedDescription }
            else { reason = "Could not verify the reopened library." }
            let message = "\(reason) Keep the library and its backups. Saving is disabled."
            problem = message
            throw StorageError(message)
        }
        games = state.games
        practice = state.practice
        accounts = state.accounts
        analyses = state.analyses
        resetAnalysisVersions()
        revision = state.report.revision
        store = storage
        ready = true
        return try outcome.get()
    }

    public func useTemporaryLibrary() {
        guard !ready, busy == nil else { return }
        memoryOnly = true
        ready = true
    }

    public var temporary: Bool { memoryOnly }

    private nonisolated static func restore(_ file: URL) async throws
        -> (LocalStore?, [LibraryGame], Practice, Int, [String: GameAnalysis], SyncAccounts, String?) {
        try Task.checkCancellation()
        let store = try LocalStore(file: file)
        var data = try store.snapshot(recover: true)
        let (games, practice, analyses, sync) = try validated(&data)
        if !data.protected.isEmpty {
            let reason = "Couldn’t read " + data.protected.joined(separator: " and ") + "."
            guard !games.isEmpty else { throw StorageError(reason) }
            return (nil, games, practice, data.revision, analyses, sync,
                    reason + " Verified games are open in a temporary library. Changes won’t be saved. The original is intact.")
        }
        if !data.permitsIsolation {
            let count = data.failureCount == 1 ? "1 record" : "\(data.failureCount) records"
            let warning = "Recovery paused because \(count) failed validation. " +
                "This can happen after an app update. Nothing was removed. " +
                "This session is temporary. Changes won’t be saved."
            return (nil, games, practice, data.revision, analyses, sync, warning)
        }
        var notice: String?
        if data.failureCount > 0 {
            try Task.checkCancellation()
            let backup = try store.isolate(data, keeping: practice)
            data.revision += 1
            var counts = data.skipped
            if !data.damagedGames.isEmpty { counts["games"] = data.damagedGames.count }
            if !data.damagedAnalyses.isEmpty { counts["analyses"] = data.damagedAnalyses.count }
            let details = counts.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" }.joined(separator: ", ")
            notice = "Some records couldn’t be verified. Set aside \(details) and dependent history. " +
                "All original records are in \(backup.lastPathComponent) beside your library."
        }
        return (store, games, practice, data.revision, analyses, sync, notice)
    }

    nonisolated static var validationWorkers: Int {
        max(1, min(6, ProcessInfo.processInfo.activeProcessorCount))
    }

    // Cleanup validates inside a synchronous SQLite transaction. Keep each
    // batch bounded and join it before checking cancellation on the caller.
    nonisolated static func validationMap<Input: Sendable, Output: Sendable>(
        _ records: [Input], workers: Int, transform: @Sendable (Input) -> Output
    ) throws -> [Output] {
        let width = max(1, min(workers, records.count))
        if width == 1 {
            return try records.map { record in
                try Task.checkCancellation()
                return transform(record)
            }
        }
        var results = [Output]()
        results.reserveCapacity(records.count)
        for start in stride(from: 0, to: records.count, by: width * 8) {
            try Task.checkCancellation()
            let end = min(start + width * 8, records.count)
            let count = min(width, end - start)
            let chunks = Mutex(Array(repeating: [Output](), count: count))
            DispatchQueue.concurrentPerform(iterations: count) { i in
                let lower = start + (end - start) * i / count
                let upper = start + (end - start) * (i + 1) / count
                let values = records[lower..<upper].map(transform)
                chunks.withLock { $0[i] = values }
            }
            try Task.checkCancellation()
            chunks.withLock { for chunk in $0 { results.append(contentsOf: chunk) } }
        }
        return results
    }

    /// Validation only. The caller decides whether to isolate failures or refuse maintenance.
    nonisolated static func validated(_ snapshot: inout LocalStore.Snapshot,
                                      workers: Int = validationWorkers) throws
        -> ([LibraryGame], Practice, [String: GameAnalysis], SyncAccounts) {
        try Task.checkCancellation()
        var data = snapshot
        var sync = SyncAccounts()
        if let bytes = data.sync {
            do { sync = try SyncAccounts.read(bytes) }
            catch { data.protected.append("sync settings") }
        }
        let defaultUsername = sync.lichess.first?.username
        @Sendable func replay(_ entry: StoredGame) throws -> LibraryGame {
            let result = PGN.parse(entry.raw)
            guard result.games.count == 1, result.errors.isEmpty,
                  var game = result.games.first else {
                throw StorageError("A saved game could not be replayed.")
            }
            if game.id != entry.id {
                guard game.id.hasPrefix("chesscom-") || game.id.hasPrefix("lichess-"), entry.id == game.legacyFingerprint else {
                    throw StorageError("A saved game identity could not be verified.")
                }
                game.legacyKey = entry.id
            }
            try entry.archive?.validate(game, now: entry.imported)
            game.archive = entry.archive
            if let link = entry.sync {
                try link.validate(game, primary: result)
                if let export = link.lichess {
                    guard let name = link.username ?? defaultUsername,
                          try export.side(for: name) == entry.side else {
                        throw SyncFailure.conflict
                    }
                }
                game.sync = link
            }
            return LibraryGame(game: game, side: entry.side, imported: entry.imported)
        }
        var games = [LibraryGame]()
        var index = [String: LibraryGame]()
        let replayed = try validationMap(data.games, workers: workers) { try? replay($0) }
        for (entry, item) in zip(data.games, replayed) {
            guard let item, item.id == entry.id, index[item.id] == nil else {
                data.damagedGames.insert(entry.id)
                continue
            }
            index[item.id] = item
            games.append(item)
        }
        var analyses = [String: GameAnalysis]()
        let valid = try validationMap(data.analyses, workers: workers) { [index] analysis in
            guard let item = index[analysis.gameID] else { return false }
            return analysis.validate(in: item)
        }
        for (analysis, accepted) in zip(data.analyses, valid) {
            guard accepted else {
                data.damagedAnalyses.insert(analysis.gameID)
                continue
            }
            analyses[analysis.gameID] = analysis
        }
        var practice = data.practice ?? Practice()
        if data.practice != nil {
            for id in data.damagedGames { practice.removeGame(id) }
        }
        let hadNotebook = !practice.studies.isEmpty
        practice.isolateInvalid(in: index, skipped: &data.skipped)
        if hadNotebook && practice.studies.isEmpty { data.protected.append("the study notebook") }
        if !practice.validStudyReturn(in: index) {
            practice.daily?.clearSlot()
            data.skipped["study turns", default: 0] += 1
        }
        if !practice.validDaily {
            practice.daily = nil
            data.skipped["daily sessions", default: 0] += 1
        }
        try Task.checkCancellation()
        snapshot = data
        return (games, practice, analyses, sync)
    }

    public func reviewImport(_ url: URL) async {
        await reviewImport {
            guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { throw CocoaError(.fileReadUnknown) }
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            let bytes = try input.read(upToCount: PGN.maximumBytes + 1) ?? Data()
            return url.pathExtension.lowercased() == "json" ? try ChessArchive.parse(bytes) : PGN.parse(bytes)
        }
    }

    public func reviewImport(_ bytes: Data) async {
        await reviewImport { PGN.parse(bytes) }
    }

    private func reviewImport(_ read: @Sendable () throws -> PGNReport) async {
        guard ready, busy == nil, pending == nil, !Task.isCancelled else { return }
        busy = "Checking completed games…"
        defer { busy = nil }
        do {
            let batch = try await Self.parseImport(read, existing: games)
            if !Task.isCancelled { pending = batch }
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private nonisolated static func parseImport(_ read: @Sendable () throws -> PGNReport,
                                                existing: [LibraryGame]) async throws -> ImportBatch {
        try Task.checkCancellation()
        let report = try read()
        try Task.checkCancellation()
        return ImportBatch(report: report, existing: existing)
    }

    public func confirmImport(_ selection: [LibraryGame], analyze: Bool = false) {
        guard !selection.isEmpty else { return }
        do {
            try merge(selection, fromSync: false, analyze: analyze, state: accounts)
        } catch {
            problem = error.localizedDescription
            return
        }
        pending = nil
    }

    /// Preview the same cascade that will be committed, including reviews and
    /// opening preparations shared by more than one game.
    package struct GameDeletion {
        package let item: LibraryGame
        fileprivate let owner: ObjectIdentifier
        fileprivate let gamesRevision: Int
        fileprivate let before: Practice
        fileprivate let after: Practice

        package var attempts: Int {
            before.attempts.count - after.attempts.count +
                (before.thinkingHistory?.count ?? 0) - (after.thinkingHistory?.count ?? 0)
        }
        package var studies: Int { before.studies.count - after.studies.count }
        package var reviews: Int {
            let scheduled = before.schedule.count - after.schedule.count
            let studyCards = (before.studyCards?.count ?? 0) - (after.studyCards?.count ?? 0)
            let endgames = before.lab.cards.count - after.lab.cards.count
            return scheduled + studyCards + endgames
        }
        package var preparations: Int { (before.repertoire?.count ?? 0) - (after.repertoire?.count ?? 0) }
        package var endings: Int {
            (before.lab.catalog?.entries.count ?? 0) - (after.lab.catalog?.entries.count ?? 0)
        }
        package var endgameRuns: Int { before.lab.history.count - after.lab.history.count }
        package var endsSet: Bool { before.daily == nil && before.active != nil && after.active == nil }
        package var endsLab: Bool { !before.dailyOwnsLab && before.lab.current != nil && after.lab.current == nil }
        package var replansToday: Bool { before.daily?.current != nil && after.daily?.current == nil }
        package var suppressesSync: Bool { item.game.id.hasPrefix("chesscom-") || item.game.id.hasPrefix("lichess-") }
    }

    package func deletion(of item: LibraryGame) -> GameDeletion {
        var next = practice
        next.removeGame(item.id)
        next.pruneRepertoire(in: games.filter { $0.id != item.id })
        return GameDeletion(item: item, owner: ObjectIdentifier(self), gamesRevision: gamesChangeNumber,
                            before: practice, after: next)
    }

    public func remove(_ item: LibraryGame) {
        remove(deletion(of: item))
    }

    package func remove(_ deletion: GameDeletion) {
        let item = deletion.item
        guard deletion.owner == ObjectIdentifier(self), deletion.gamesRevision == gamesChangeNumber,
              gamesByID[item.id] != nil, deletion.before == practice else {
            problem = "The game or its linked practice changed. Review the deletion again."
            return
        }
        var state = accounts
        if deletion.suppressesSync { state.deleted.insert(item.game.id) }
        guard save(deletion.after, removing: [item.id], state: state) else { return }
        games.removeAll { $0.id == item.id }
        clearAnalysis(for: [item.id])
    }

    func clearAnalysis(for deleted: Set<String>) {
        for id in deleted {
            reportRequests[id] = nil
            #if os(macOS)
            updateMaia(id, replacing: analyses[id], with: nil)
            #endif
            if analyses[id] != nil { analyses[id] = nil }
            analysisRevisions[id] = nil
            drafts[id] = nil
        }
        analysisSchedule.remove(deleted)
        if !hasQueuedAnalysis { retryAnalysis() }
    }

    @discardableResult
    public func edit(context: TrainingContext? = nil, _ change: (inout Practice) -> Void) -> Bool {
        finishPendingWrite()
        var next = practice
        change(&next)
        guard next.validDaily else { return false }
        next.trackChanges(from: practice, games: gamesByID, analyses: analyses, context: context)
        return save(next)
    }

    func save(_ next: Practice, adding: [LibraryGame] = [], removing: [String] = [], jobs: [GameAnalysis] = [],
              updating: [LibraryGame] = [], state: SyncAccounts? = nil, providerDelayOnly: Bool = false) -> Bool {
        // A 429 can arrive during file parsing or practice selection. Record
        // that deadline without changing the inputs of the ongoing work.
        guard ready, busy == nil || providerDelayOnly else { return false }
        finishPendingWrite()
        var next = providerDelayOnly ? practice : next
        if case .study = next.daily?.current {
            // An edit may not invalidate the answers already on screen. A
            // source removal or pool change replans just this turn instead.
            var index = gamesByID
            for id in removing { index[id] = nil }
            for item in updating + adding { index[item.id] = item }
            if !next.validStudyReturn(in: index) {
                guard !removing.isEmpty || !updating.isEmpty else { return false }
                next.daily?.clearSlot()
            }
        }
        do {
            if let store {
                let history = PracticeHistory(old: practice, new: next)
                try LibraryWrite(on: writer) { [revision] in
                    try store.save(adding: adding.map(\.record), removing: removing,
                                   revision: revision, analyses: jobs, updating: updating.map(\.record),
                                   sync: try state?.encoded(), history: history.write)
                }.finish()
            } else if !memoryOnly { return false }
            revision += 1
            publishAnalyses(jobs)
            #if os(macOS)
            // A matching file import can supply a different PGN rating.
            for item in updating {
                if let old = gamesByID[item.id], MaiaMistake.level(for: old) != MaiaMistake.level(for: item) {
                    updateMaia(item.id, replacing: analyses[item.id], with: nil)
                }
            }
            #endif
            if let state { accounts = state }
            if !providerDelayOnly { practice = next }
            return true
        } catch {
            problem = "Couldn’t save the change. \(error.localizedDescription)"
            return false
        }
    }

    public func hasPersonalPractice() async -> Bool {
        await !Self.select(practice, games: games, analyses: analyses, personal: true, minutes: 10, recommend: false).isEmpty
    }

    /// Revalidate a paused set at resume so opening a library or restoring
    /// a backup never edits practice history. Close removed observations normally.
    package func resumePractice() -> Bool {
        finishPendingWrite()
        var next = practice
        next.recheckDecisionAnswers(in: gamesByID, analyses: analyses)
        guard next.active?.items != practice.active?.items else { return true }
        guard edit({ $0 = next }) else { return false }
        if !next.hasSavedSession {
            problem = "No verified answers remain in this session. Your saved review dates are unchanged."
        }
        return next.hasSavedSession
    }

    public func beginToday(_ plan: TodayPlan) async -> Bool {
        guard ready, busy == nil, !practice.hasSavedSession, !Task.isCancelled, plan.library == ObjectIdentifier(self)
        else { return false }
        finishPendingWrite()
        if let preview = plan.daily { return await beginMixedToday(plan, preview: preview) }
        var current = plan
        let now = Date.now
        if plan.revision != revision || now < plan.prepared || now >= plan.expires {
            // Use the ordinary start gate for one refresh. Constant background
            // commits must not force the player to keep pressing Start.
            busy = "Choosing positions…"
            let latest = await todayPlan(minutes: plan.minutes, unlimited: plan.unlimited, samples: plan.samples, now: now)
            busy = nil
            guard !Task.isCancelled, let latest else { return false }
            current = latest
        }
        guard !Task.isCancelled, practice.active == nil else { return false }
        guard current.revision == revision, current.personal == plan.personal, let set = current.set else {
            problem = "The available positions changed. Check Today and start again."
            return false
        }
        return installDecisions(set)
    }

    public func beginPuzzles(count: Int, now: Date = .now, combinationsOnly: Bool = false, skill: ExampleSkill? = nil) async -> Bool {
        guard ready, busy == nil, practice.active == nil, (1...10).contains(count) else { return false }
        busy = "Choosing puzzles…"
        let deck = await personalPuzzles(now: now, combinationsOnly: combinationsOnly, skill: skill)
        busy = nil
        guard !Task.isCancelled, practice.active == nil, !deck.items.isEmpty else { return false }
        return edit { $0.startPuzzles(deck, count: count) }
    }

    public func begin(personal: Bool, minutes: Int) async -> Bool {
        guard ready, busy == nil, practice.active == nil, (1...180).contains(minutes) else { return false }
        busy = "Choosing positions…"
        let items: [Exercise]
        var picks = [Exercise: MurphyPick]()
        if personal && !murphyScores.isEmpty {
            let draw = await practice.personalDraw(games: games, analyses: analyses, minutes: minutes, scores: murphyScores)
            items = draw.0?.items ?? []
            picks = draw.1
        } else {
            items = await Self.select(practice, games: games, analyses: analyses, personal: personal, minutes: minutes)
        }
        busy = nil
        guard !Task.isCancelled else { return false }
        guard !items.isEmpty else {
            problem = "No eligible decisions right now. Marked positions return when due. Practice needs a choice of legal moves."
            return false
        }
        let saved = beginDecisions(items, minutes: minutes)
        if saved { recordMurphyPicks(picks) }
        return saved
    }

    /// Direct starts (saved cards, studies and reports) share the same check as
    /// automatic selection. Re-read after pending analysis writes have landed.
    package func beginDecisions(_ items: [Exercise], minutes: Int, fromInsights: Bool = false) -> Bool {
        finishPendingWrite()
        guard !practice.hasSavedSession, (0...180).contains(minutes) else { return false }
        var draft = practice
        draft.start(items: items, minutes: minutes, games: games, analyses: analyses, fromInsights: fromInsights)
        guard let set = draft.active else { return false }
        return installDecisions(set)
    }

    private func installDecisions(_ set: PracticeSet, picks: [Exercise: MurphyPick] = [:]) -> Bool {
        finishPendingWrite()
        var draft = practice
        draft.active = set
        draft.recheckDecisionAnswers(in: gamesByID, analyses: analyses)
        guard let checked = draft.active, checked.current != nil else { return false }
        let saved = edit { $0.active = checked }
        if saved { recordMurphyPicks(picks) }
        return saved
    }

    public func personalPickReason(showingSolution: Bool = false) -> String? {
        guard let set = practice.active, let reason = set.weaknessReason,
              set.retry == nil || showingSolution, let answer = practice.answer,
              answer.exercise == set.current, answer.score != nil, answer.hint == nil,
              !isDisputed(answer.exercise), !practice.mixedDisputed(answer.exercise) else { return nil }
        return reason
    }

    public func beginSkillPuzzles(skill: ExampleSkill?, combinationsOnly: Bool) async -> Bool {
        guard practice.active == nil else { return false }
        return await loadSkillPuzzle(skill: skill, combinationsOnly: combinationsOnly)
    }

    public func continueSkillPuzzles() async -> Bool {
        guard let set = practice.active, set.needsMore, let selection = set.skillSession else { return false }
        return await loadSkillPuzzle(skill: selection.skill, combinationsOnly: set.combinationsOnly == true)
    }

    private func loadSkillPuzzle(skill: ExampleSkill?, combinationsOnly: Bool) async -> Bool {
        guard ready, busy == nil, !Task.isCancelled else { return false }
        busy = "Choosing a puzzle…"
        let session = practice.active?.puzzleSet
        let worker = Task.detached(priority: .utility) { [games, analyses, practice] in
            PersonalPuzzles.nextSkillPuzzle(skill: skill, combinationsOnly: combinationsOnly,
                                            games: games, analyses: analyses, practice: practice)
        }
        let next = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        busy = nil
        guard !Task.isCancelled, practice.active?.puzzleSet == session,
              practice.active == nil || practice.active?.needsMore == true else { return false }
        guard let next else {
            guard session != nil else { return false }
            return edit { $0.finishSkillPuzzles() }
        }
        return edit {
            $0.addSkillPuzzle(next.exercise, skill: skill, combinationsOnly: combinationsOnly)
            $0.active?.weaknessReason = next.reason
        }
    }

    public func beginUnlimited(_ pool: ReviewPool) async -> Bool {
        guard practice.active == nil else { return false }
        return await loadReviewBatch(pool)
    }

    public func continueUnlimited() async -> Bool {
        guard let set = practice.active, set.needsMore, let pool = set.continuous?.pool else { return false }
        return await loadReviewBatch(pool)
    }

    private func loadReviewBatch(_ pool: ReviewPool) async -> Bool {
        guard ready, busy == nil, !Task.isCancelled else { return false }
        busy = "Choosing positions…"
        let (set, picks): (PracticeSet?, [Exercise: MurphyPick])
        if pool == .personal && !murphyScores.isEmpty {
            (set, picks) = await practice.personalDraw(games: games, analyses: analyses, minutes: 0, scores: murphyScores)
        } else {
            (set, picks) = (await practice.reviewBatch(pool, games: games, analyses: analyses), [:])
        }
        busy = nil
        guard !Task.isCancelled else { return false }
        guard let set else {
            if practice.active == nil {
                problem = "No eligible decisions right now. Try sample positions or import another completed game."
                return false
            }
            return edit { $0.finishUnlimited() }
        }
        return installDecisions(set, picks: picks)
    }

    nonisolated static func select(_ practice: Practice, games: [LibraryGame], analyses: [String: GameAnalysis],
                                   personal: Bool, minutes: Int, now: Date = .now, recommend: Bool = true) async -> [Exercise] {
        let exact = personal && recommend ? await EndgameTables.shared.confirmedChoices(items: games, analyses: analyses) : []
        return practice.queue(personal: personal, library: games, minutes: minutes, now: now, analyses: analyses,
                              recommend: recommend, confirmedEndings: exact)
    }
}

extension Library {
    public var hasQueuedAnalysis: Bool { analyses.values.contains { $0.state == .queued } }

    func needsReviewSource(_ gameID: String, ply: Int) -> Bool {
        reviewSources[gameID]?.contains(ply) == true
    }

    /// Reports and manual move checks also reserve the engines ahead of puzzle preparation.
    package var gameAnalysisActive: Bool {
        if !reportRequests.isEmpty { return true }
        if reviewSources.isEmpty { return hasQueuedAnalysis }
        return analyses.values.contains { job in
            guard job.state == .queued, let item = gamesByID[job.gameID] else { return false }
            return job.hasScreenableMoves(in: item, protecting: reviewSources[item.id])
        }
    }

    // Imports can arrive in pages. Add them to the active batch until it
    // drains, including across a pause or restart.
    var analysisBatch: UUID {
        analyses.values.first { $0.state != .idle && $0.queueBatch != nil }?.queueBatch ?? UUID()
    }

    /// The confirmation covers only new work. An ongoing player-only job can
    /// gain replies without being interrupted. Paused jobs keep their scope.
    package struct Backfill: Sendable {
        fileprivate var imports = [String: Date]()
        package var count: Int { imports.count }
        package private(set) var moves = GameAnalysis.Missing()

        package init() {}

        package mutating func add(_ item: LibraryGame, job: GameAnalysis?, missing: GameAnalysis.Missing) {
            guard job?.state != .paused, job?.state != .queued || job?.analyzesBothSides == false else { return }
            let player = job?.state == .queued ? 0 : missing.player
            guard player + missing.opponent > 0 else { return }
            imports[item.id] = item.imported
            moves.player += player
            moves.opponent += missing.opponent
        }
    }

    package func queueMissingMoves(_ request: Backfill) async {
        await checkpoint {
            guard ready, busy == nil else { return [] }
            let batch = analysisBatch
            return games.compactMap { item in
                guard request.imports[item.id] == item.imported, reportRequests[item.id] == nil else { return nil }
                var job = analyses[item.id] ?? GameAnalysis(item)
                switch job.state {
                case .idle:
                    guard !job.pendingAnalysis(in: item).isEmpty else { return nil }
                    job.set(.queued, batch: batch)
                case .queued:
                    guard !job.analyzesBothSides, job.missing(in: item).opponent > 0 else { return nil }
                    job.includeReplies()
                case .paused: return nil
                }
                return job
            }
        }
    }

    /// Progress reports count the player's decisions. Missing replies alone
    /// never qualify, and a bulk request must not change a paused job's scope.
    package func canQueuePlayerMoves(in item: LibraryGame) -> Bool {
        guard let job = analyses[item.id] else { return !item.playerPlies.isEmpty }
        return job.state == .idle && job.needsPlayerMoves(in: item)
    }

    package func queuePlayerMoves(for items: [LibraryGame]) {
        setAnalysis(.queued, for: items, playerOnly: true)
    }

    /// A manual check and a background check update the same record. Replacing its generation
    /// invalidates outstanding work, including after deletion and re-import of the same PGN.
    public func setAnalysis(_ state: GameAnalysis.State, for items: [LibraryGame]) {
        setAnalysis(state, for: items, playerOnly: false)
    }

    private func setAnalysis(_ state: GameAnalysis.State, for items: [LibraryGame], playerOnly: Bool) {
        guard ready, busy == nil else { return }
        finishPendingWrite()
        let ids = Set(items.map(\.id))
        let batch = state == .queued ? analysisBatch : nil
        let changes = games.compactMap { item -> GameAnalysis? in
            guard ids.contains(item.id) else { return nil }
            var job = analyses[item.id] ?? GameAnalysis(item)
            guard job.state != state, state != .paused || job.state == .queued else { return nil }
            if playerOnly {
                guard canQueuePlayerMoves(in: item) else { return nil }
                job.set(.queued, playerOnly: true, batch: batch)
            } else if job.pendingAnalysis(in: item).isEmpty {
                guard job.state == .paused else { return nil }
                job.set(.idle)
            } else {
                job.set(state, batch: batch)
            }
            return job
        }
        checkpoint(changes)
    }

    public func toggleDispute(gameID: String, ply: Int) {
        finishPendingWrite()
        guard var job = analyses[gameID] else { return }
        let wasDisputed = job.disputed(ply)
        job.toggleDispute(ply)
        guard job.disputed(ply) != wasDisputed else { return }
        if let item = gamesByID[gameID] {
            if job.state == .queued && job.pendingAnalysis(in: item).isEmpty { job.set(.idle) }
            if !job.disputed(ply), job.state == .idle, job.results[ply]?.stale == true,
               item.playerPlies.allSatisfy({ job.results[$0] != nil }) {
                job.set(.queued, playerOnly: true, batch: analysisBatch)
            }
        }
        checkpoint([job])
    }

    public func retryMixed() { analysisSchedule.mixedProblem = nil }
    public func retryPuzzles() { analysisSchedule.puzzleProblem = nil }
    public func retryEpisodes() { analysisSchedule.episodeProblem = nil }
    public func retryTables() {
        if needsPracticeTables { puzzleInputsRevision += 1 }
        analysisSchedule.retryTables()
    }
    public var needsPracticeTables: Bool { !analysisSchedule.waitingForTables.isEmpty }

    func validWitnessCheck(_ ticket: AnalysisTicket, _ engine: LocalEngine) -> Bool {
        analysisSchedule.validWitnessCheck(ticket, engine, in: self)
    }

    func validPreparation(_ ticket: AnalysisTicket, _ engine: LocalEngine?, puzzle: Bool = false) -> Bool {
        analysisSchedule.validPreparation(ticket, engine, in: self, puzzle: puzzle)
    }

    public func nextEpisode(engine: LocalEngine, now: Date = .now, skipping: Set<String> = []) -> AnalysisTicket? {
        analysisSchedule.next(.episode, in: self, engine: engine, now: now, skipping: skipping)
    }

    public func prepareEpisode(_ ticket: AnalysisTicket, using engine: LocalEngine) async {
        await analysisJobs.prepareEpisode(ticket, using: engine)
    }

    public func nextPuzzle(engine: LocalEngine, now: Date = .now, skipping: Set<String> = []) -> AnalysisTicket? {
        analysisSchedule.next(.puzzle, in: self, engine: engine, now: now, skipping: skipping)
    }

    public func preparePuzzle(_ ticket: AnalysisTicket, using engine: LocalEngine) async {
        await analysisJobs.preparePuzzle(ticket, using: engine)
    }

    public func nextMixed(engine: LocalEngine, now: Date = .now, skipping: Set<String> = []) -> AnalysisTicket? {
        analysisSchedule.next(.mixed, in: self, engine: engine, now: now, skipping: skipping)
    }

    public func prepareMixed(_ ticket: AnalysisTicket, using engine: LocalEngine) async {
        await analysisJobs.prepareMixed(ticket, using: engine)
    }

    func prepareMixed(_ ticket: AnalysisTicket, name: String, engine: LocalEngine? = nil,
                      detect: (LabLine) async throws -> MixedProof?) async {
        await analysisJobs.prepareMixed(ticket, name: name, engine: engine, detect: detect)
    }

    @discardableResult
    public func checkMoment(_ exercise: Exercise, using engine: LocalEngine) async throws -> MomentStudy {
        try await analysisJobs.checkMoment(exercise, using: engine)
    }

    public func retryAnalysis() { analysisSchedule.analysisProblem = nil }

    private var analysisJobs: AnalysisJobs { AnalysisJobs(library: self) }

    /// Prepare from committed state, without a suspension between checking
    /// the ticket, reading sibling results and submitting the new snapshot.
    @discardableResult
    func checkpoint(_ prepare: () throws -> [GameAnalysis]) async rethrows -> Bool {
        while let pendingWrite {
            await pendingWrite.write.wait()
            finish(pendingWrite.write)
        }
        guard !Task.isCancelled else { return false }
        let changes = try prepare()
        guard !changes.isEmpty else { return false }
        guard let write = submit(changes) else { return memoryOnly }
        await write.wait()
        return finish(write)
    }

    /// Explicit queue edits and disputes have synchronous callers.
    func checkpoint(_ changes: [GameAnalysis]) {
        guard !changes.isEmpty else { return }
        finishPendingWrite()
        if let write = submit(changes) { finish(write) }
    }

    private func submit(_ changes: [GameAnalysis]) -> LibraryWrite? {
        guard let store else {
            if memoryOnly { publish(changes) }
            return nil
        }
        let write = LibraryWrite(on: writer) { [revision] in
            try store.checkpoint(changes, revision: revision)
        }
        pendingWrite = (write, changes)
        return write
    }

    public func finishPendingWrite() {
        if let pendingWrite { finish(pendingWrite.write) }
    }

    @discardableResult
    private func finish(_ write: LibraryWrite) -> Bool {
        do {
            try write.finish()
            if let pendingWrite, pendingWrite.write === write {
                self.pendingWrite = nil
                publish(pendingWrite.jobs)
            }
            return true
        } catch {
            if pendingWrite?.write === write {
                pendingWrite = nil
                analysisSchedule.analysisProblem = "Couldn’t save analysis. \(error.localizedDescription)"
                problem = analysisProblem
            }
            return false
        }
    }

    private func publish(_ changes: [GameAnalysis]) {
        revision += 1
        publishAnalyses(changes)
        if !hasQueuedAnalysis { retryAnalysis() }
    }

    private func publishAnalyses(_ changes: [GameAnalysis]) {
        if changes.contains(where: { job in
            guard job.state == .queued else { return false }
            let prior = analyses[job.gameID]
            return prior?.generation != job.generation || prior?.analyzesBothSides != job.analyzesBothSides
        }) { queueRevision += 1 }
        for job in changes {
            if job.state == .idle { puzzleInputsRevision += 1 }
            #if os(macOS)
            if observedPlies[job.gameID]?.contains(where: {
                analyses[job.gameID]?.grade(at: $0) != job.grade(at: $0)
            }) == true { murphyInputs += 1 }
            updateMaia(job.gameID, replacing: analyses[job.gameID], with: job)
            #endif
            // Older games can keep their drafts until all player moves
            // finish. Invalidate only the changed game, including on bulk pause.
            if let draft = drafts[job.gameID], draft.generation != job.generation {
                drafts[job.gameID] = nil
            }
            analyses[job.gameID] = job
            analysisRevisions[job.gameID] = revision
        }
    }

    #if os(macOS)
    // Check only the changed game. A new exact review or dispute can
    // change the grade even when the original assessment is untouched.
    private func updateMaia(_ id: String, replacing old: GameAnalysis?, with new: GameAnalysis?) {
        let before = old?.maiaSolutions ?? [:]
        let after = new?.maiaSolutions ?? [:]
        guard before != after else { return }
        for (ply, best) in before where after[ply] != best {
            maiaScores[.game(id, ply)] = nil
        }
        maiaRevision += 1
    }
    #endif

    public func nextAnalysis(engine: LocalEngine, hold: AnalysisHold?) -> AnalysisTicket? {
        guard hold == nil, let session = engine.backgroundSession else { return nil }
        return nextAnalysis(session: session)
    }

    func nextAnalysis(session: UUID, excluding: Set<Exercise> = []) -> AnalysisTicket? {
        guard analysisSchedule.canStart(.screen, in: self), hasQueuedAnalysis else { return nil }
        return candidates(session: session, now: .now).screen(excluding: excluding)
    }

    func candidates(session: UUID, now: Date) -> AnalysisCandidates {
        AnalysisCandidates(games: games, reporting: reportingGames, analyses: analyses, drafts: drafts, practice: practice,
                           reviewSources: reviewSources, gameAnalysisActive: gameAnalysisActive,
                           waitingForTables: analysisSchedule.waitingForTables, session: session, now: now)
    }

    public func analyze(_ ticket: AnalysisTicket, using engine: LocalEngine) async {
        guard let item = gamesByID[ticket.gameID] else { return }
        let remote = !temporary && engine.remoteName(for: item) != nil
        await analysisJobs.analyze(ticket, using: engine, remote: remote)
    }

    func validScreen(_ ticket: AnalysisTicket, _ engine: LocalEngine?) -> Bool {
        reportRequests[ticket.gameID] == nil && analysisSchedule.validScreen(ticket, engine, in: self)
    }

    func analyze(_ ticket: AnalysisTicket, engineName: String, engine: LocalEngine? = nil,
                 remote: Bool = false, evaluate: (Decision) async throws -> Assessment) async {
        await analysisJobs.analyze(ticket, engineName: engineName, engine: engine, remote: remote, evaluate: evaluate)
    }

    /// Reserve this game against screening and preparation until the report ends.
    /// The parent owns all callbacks and writes. Other games can keep saving.
    public func buildReport(for item: LibraryGame, using engine: LocalEngine,
                            onVerifying: () -> Void = {},
                            draft: ((Int, Double) -> Void)? = nil) async throws {
        try await withReview(.report, item, using: engine) { current, ownsReservation in
            try await analysisJobs.buildReport(for: current, using: engine, ownsReservation: ownsReservation,
                                               onVerifying: onVerifying, draft: draft)
        }
    }

    public func checkMove(_ ply: Int, in item: LibraryGame, using engine: LocalEngine) async throws {
        try await withReview(.move, item, using: engine) { current, ownsReservation in
            try await analysisJobs.checkMove(ply, in: current, using: engine, ownsReservation: ownsReservation)
        }
    }

    private func withReview(_ kind: ReviewInProgress, _ item: LibraryGame, using engine: LocalEngine,
                            run: (LibraryGame, @escaping @MainActor @Sendable () -> Bool) async throws -> Void) async throws {
        try Task.checkCancellation()
        while let prior = reportRequests[item.id] {
            guard prior.stopping.withLock({ $0 }) else { throw prior.kind }
            // Keep the old reservation until its searches and writes have drained.
            let released = await withCheckedContinuation { prior.waiters.append($0) }
            guard released else { throw CancellationError() }
            try Task.checkCancellation()
        }
        guard engine.backgroundSession != nil else { throw EngineProbe.Failure.invalidRequest }
        finishPendingWrite()
        guard let current = gamesByID[item.id], current.imported == item.imported else { throw CancellationError() }
        let request = ReviewRequest(kind)
        reportRequests[item.id] = request
        defer {
            // A deletion invalidates this reservation and any checks waiting on it.
            let owned = reportRequests[item.id] === request
            if owned { reportRequests[item.id] = nil }
            for waiter in request.waiters { waiter.resume(returning: owned) }
        }
        try await withTaskCancellationHandler {
            try await run(current) { [self] in
                reportRequests[item.id] === request && !request.stopping.withLock { $0 }
            }
        } onCancel: {
            request.stopping.withLock { $0 = true }
        }
    }
}

#if os(macOS)
extension Library {
    @discardableResult
    public func exportBackup(to url: URL, password: String, includeReferenceCollections: Bool = true) async throws -> URL {
        try await backupTask("Creating backup…") { file, _ in
            try LibraryBackup.export(file, to: url, password: password,
                                     includeReferenceCollections: includeReferenceCollections)
        }
    }

    public func previewBackup(from url: URL, password: String) async throws -> LibraryBackupPreview {
        try await backupTask("Checking backup…") { file, revision in
            try LibraryBackup.preview(url, password: password, destination: file, revision: revision)
        }
    }

    public func restoreBackup(_ preview: LibraryBackupPreview) async throws {
        _ = try await backupTask("Restoring library…", publish: publishRestoredLibrary) { file, revision in
            try LibraryBackup.restore(preview, to: file, revision: revision)
        }
    }

    private func publishRestoredLibrary(_ saved: HistoryCleanup.CheckedLibrary) {
        games = saved.games
        practice = saved.practice
        analyses = saved.analyses
        accounts = saved.accounts
        revision = saved.report.revision
        resetAnalysisVersions()
        queueRevision += 1
        puzzleInputsRevision += 1
        maiaScores.removeAll()
        maiaRevision += 1
        observedPlies.removeAll()
        retryAnalysis()
        retryMixed()
        retryPuzzles()
        retryEpisodes()
        analysisSchedule.retryTables()
        problem = nil
        restoreGeneration += 1
    }

    private func backupTask<Result: Sendable>(_ message: String, publish: ((Result) -> Void)? = nil,
        operation: @escaping @Sendable (URL, Int) throws -> Result) async throws -> Result {
        try Task.checkCancellation()
        guard canCompactHistory, let current = store else {
            throw StorageError("Wait until your saved library is idle and try again.")
        }
        busy = message
        // Detach through publication so a delayed save cannot write old state
        // and the watcher cannot compare answers across libraries.
        if publish != nil {
            ready = false
            store = nil
        }
        defer {
            if publish != nil {
                store = current
                ready = true
            }
            busy = nil
        }
        let task = Task.detached(priority: .userInitiated) { [revision] in
            try operation(current.file, revision)
        }
        let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        // Publish a committed restore even if the view has since closed.
        publish?(result)
        return result
    }
}
#endif
