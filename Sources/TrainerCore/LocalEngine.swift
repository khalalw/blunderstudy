import Foundation
import Observation

@MainActor @Observable
public final class LocalEngine {
    private let preferences: UserDefaults
    public static var workerLimit: Int { max(1, ProcessInfo.processInfo.activeProcessorCount) }
    public static var defaultWorkers: Int { max(1, workerLimit - 2) }
    private var limit: Int
    public var workerCount: Int {
        get { limit }
        set {
            guard (1...Self.workerLimit).contains(newValue), limit != newValue else { return }
            limit = newValue
            preferences.set(limit, forKey: "analysis.workers")
            resetPools()
        }
    }

    private var profile: AnalysisProfile
    public var automatic: AnalysisProfile {
        get { profile }
        set {
            var next = newValue
            next.threads = 1
            guard next.valid, next.lines == 1, next != profile else { return }
            profile = next
            profile.save(preferences, key: "analysis.automatic")
            if remoteScreening {
                useLocalAnalysis()
            } else {
                if workerNotice != nil { useLocalAnalysis() }
                resetPools()
            }
        }
    }
    public var interactive: AnalysisProfile {
        didSet { interactive.save(preferences, key: "analysis.interactive") }
    }

    public init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        let count = preferences.integer(forKey: "analysis.workers")
        let capacity = (1...Self.workerLimit).contains(count) ? count : Self.defaultWorkers
        limit = capacity
        workers = AnalysisWorkers(limit: capacity)
        var saved = AnalysisProfile.load(preferences, key: "analysis.automatic", interactive: false)
        saved.threads = 1
        profile = saved
        interactive = .load(preferences, key: "analysis.interactive", interactive: true)
    }

    public private(set) var url: URL?
    public private(set) var name: String?
    private var signature: Signature?
    private struct SmallNet {
        let file: URL
        let signature: Signature
        let misses: PracticeMissCache
        // A worker owns a live UCI process. Switching its executable would
        // restart the full engine every time the player left a puzzle.
        let worker = EngineWorker()
        let puzzleWorker = EngineWorker()
    }
    private var smallNet: SmallNet?
    public var usesSmallNet: Bool { smallNet != nil }
    // Keep the short-lived comparison cache inside this engine connection.
    @ObservationIgnored private var checks = EngineAnalysis.Cache()
    // Cache verdicts only. Which threats are new depends on the previous board.
    @ObservationIgnored private var threatChecks: [(fen: String, verdicts: [Move: ThreatVerdict])] = []
    @ObservationIgnored var misses = PracticeMissCache()
    @ObservationIgnored private var worker = EngineWorker()
    @ObservationIgnored private var puzzleWorker = EngineWorker()
    @ObservationIgnored private var opponent = EngineWorker()
    private var session = UUID()
    private var queueEpoch = UUID()
    private var foregroundChecks = 0
    private let workers: AnalysisWorkers
    private var batchPool: AnalysisWorkers?
    private var hold: AnalysisHold?
    private var reduced = false

    public var remoteScreening: Bool { batchPool != nil }
    public var workerHold: AnalysisHold? { hold }
    private var plan: BatchPlan?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    public private(set) var workerNotice: String?
    public private(set) var localRunning = 0
    public private(set) var workerRunning = 0
    public private(set) var workerReturned = 0
    public private(set) var workerVerified = 0
    public private(set) var remotePuzzles = false
    public private(set) var workerPuzzleRunning = false
    public private(set) var workerPuzzlesReturned = 0
    private var puzzleID = UUID()
    private var batchID = UUID()
    @ObservationIgnored var workerStopped: ((Bool) -> Void)?
    var workerAsleep: Bool { hold == .sleeping }
    var localCapacity: Int { workers.capacity }
    var remoteCapacity: Int { batchPool?.capacity ?? 0 }
    var remoteAvailable: Int { batchPool?.available ?? 0 }

    var screeningWorker: (plan: BatchPlan, slots: Int)? {
        guard let plan, let batch = batchPool?.batch else { return nil }
        return (plan, batch.limit)
    }

    func remoteName(for item: LibraryGame) -> String? {
        guard let plan else { return nil }
        guard plan.permitsWork(at: .now) else {
            useLocalAnalysis(reason: "The worker time limit was reached. Analysis continues on this Mac.")
            return nil
        }
        guard plan.permits(item) else { return nil }
        return batchPool?.batch?.provenance
    }

    func acceptedRemoteMove() { workerVerified += 1 }

    @ObservationIgnored private(set) var reviewCache = ReviewSearchCache()
    @ObservationIgnored private(set) var remoteReviewCache = ReviewSearchCache(remote: true)

    private func resetPools() {
        reviewCache = ReviewSearchCache()
        remoteReviewCache = ReviewSearchCache(remote: true)
        workers.reset(limit: limit)
        if let batch = batchPool?.batch { batchPool?.reset(limit: batch.limit) }
        queueEpoch = UUID()
    }

    /// A route change invalidates outstanding tickets before another result
    /// can commit. Local jobs never borrow an SSH process, even when idle.
    func useBatchWorker(_ batch: BatchWorker, plan: BatchPlan, publicPuzzles: Bool = false) {
        guard url != nil, batchPool == nil, profile == AnalysisProfile(.standard),
              plan.permitsWork(at: .now) else { return }
        self.plan = plan
        workerNotice = nil
        workerReturned = 0
        workerVerified = 0
        workerPuzzlesReturned = 0
        batchPool = AnalysisWorkers(limit: batch.limit, batch: batch)
        setPublicPuzzles(publicPuzzles)
        batchPool?.update(hold: hold, reduced: reduced)
        resetPools()
        guard let stopAt = plan.stopAt else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, stopAt.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.useLocalAnalysis(reason: "The worker time limit was reached. Analysis continues on this Mac.")
        }
    }

    func setPublicPuzzles(_ enabled: Bool) {
        guard batchPool != nil, remotePuzzles != enabled else { return }
        remotePuzzles = enabled
        puzzleID = UUID()
        workerPuzzleRunning = false
        if !enabled { batchPool?.cancelOpportunistic() }
    }

    public func useLocalAnalysis() {
        workerNotice = nil
        useLocalAnalysis(reason: nil)
    }

    /// A remote ticket may have failed after the private search succeeded.
    /// Return false to let its caller handle an independent Mac failure.
    @discardableResult
    func workerFailed(_ error: Error) -> Bool {
        guard !(error is LocalConfirmationFailure) else { return false }
        let failure = error as? EngineProbe.Failure
        let retry = plan?.persistent == true && (failure == .timedOut || failure == .disconnected)
        useLocalAnalysis(reason: retry
            ? "Analysis continues on this Mac while the worker reconnects. If the worker is on your network, check System Settings → Privacy & Security → Local Network."
            : "Worker unavailable or result invalid. Analysis continues locally.", retry: retry)
        return true
    }

    private func useLocalAnalysis(reason: String?, retry: Bool = false) {
        guard batchPool != nil else {
            // Explicit opt-out must cancel a pending reconnect even between sessions.
            if reason == nil { workerStopped?(false) }
            return
        }
        setPublicPuzzles(false)
        expiry?.cancel()
        expiry = nil
        plan = nil
        batchID = UUID()
        workerRunning = 0
        workerNotice = reason
        resetPools()
        batchPool = nil
        workerStopped?(retry)
    }

    public func updatePool(hold: AnalysisHold?, reduced: Bool) {
        if hold == .sleeping, self.hold != .sleeping {
            if plan?.persistent == true {
                // Retire all SSH sessions and reservations. The next eligible
                // job after wake starts a fresh, pinned connection.
                resetPools()
            } else {
                useLocalAnalysis(reason: "The worker disconnected for sleep. Analysis will resume locally.")
            }
        }
        self.hold = hold
        self.reduced = reduced
        workers.update(hold: hold, reduced: reduced)
        batchPool?.update(hold: hold, reduced: reduced)
    }

    private func pooled<T: Sendable>(_ priority: AnalysisWorkers.Priority, pool: AnalysisWorkers? = nil,
                                     _ search: @escaping @MainActor (URL, EngineWorker) async throws -> T) async throws -> T {
        guard let epoch = backgroundSession else { throw EngineProbe.Failure.disconnected }
        let started = session
        let result = try await (pool ?? workers).run(priority) { [self] worker in
            guard epoch == backgroundSession else { throw CancellationError() }
            let value = try await search(verify(started), worker)
            try verify(started)
            return value
        }
        guard epoch == backgroundSession else { throw CancellationError() }
        return result
    }

    public var interactiveAnalysisActive: Bool { foregroundChecks > 0 }

    public var interactiveSession: UUID? { url == nil ? nil : session }

    public var backgroundSession: UUID? {
        url != nil ? queueEpoch : nil
    }

    /// Lightweight replacement check for each search within a connection.
    struct Signature: Equatable {
        let inode: UInt64?
        let modified: Date?
        let size: UInt64?
        init(_ file: URL) throws {
            let info = try FileManager.default.attributesOfItem(atPath: file.path)
            inode = info[.systemFileNumber] as? UInt64
            modified = info[.modificationDate] as? Date
            size = info[.size] as? UInt64
        }
    }

    #if os(macOS)
    // A watch pass may only fork the currently trusted engine. A failed
    // background check must never change the user's connection.
    func murphyEngine() async throws -> MurphyEngine {
        guard name == "Stockfish 19", let url, let signature else { throw EngineProbe.Failure.wrongEngine }
        let started = session
        let engine = try await MurphyEngine(executable: url, trusted: signature)
        try Task.checkCancellation()
        guard session == started else { throw CancellationError() }
        return engine
    }
    #endif

    public func connect(_ selection: URL) async throws {
        try await connectResolved(selection.resolvingSymlinksInPath()) {}
    }

    private func probe<T: Sendable>(_ file: URL, smallNet: Bool,
                                    validate: () async throws -> T) async throws -> (String, Signature, T) {
        let started = session
        let initial = try Signature(file)
        let verified = try await validate()
        try Task.checkCancellation()
        guard session == started, file.resolvingSymlinksInPath() == file,
              try Signature(file) == initial else { throw EngineProbe.Failure.invalidFile }
        let engine = try await EngineProbe.check(file, smallNet: smallNet)
        try Task.checkCancellation()
        guard session == started, try Signature(file) == initial else { throw EngineProbe.Failure.invalidFile }
        return (engine, initial, verified)
    }

    func connectResolved(_ file: URL, validate: () async throws -> Void) async throws {
        let (engine, initial, _) = try await probe(file, smallNet: false, validate: validate)
        guard engine != EngineProbe.smallNetName else { throw EngineProbe.Failure.wrongEngine }
        disconnect()
        signature = initial
        url = file
        name = engine
    }

    func connectSmallNet(_ file: URL, validate: () async throws -> PracticeMissCache) async throws {
        guard url != nil else { throw EngineProbe.Failure.disconnected }
        let (_, signature, cache) = try await probe(file, smallNet: true, validate: validate)
        smallNet = SmallNet(file: file, signature: signature, misses: cache)
    }

    public func disconnect() {
        if remoteScreening { useLocalAnalysis() } else { resetPools() }
        worker = EngineWorker()
        puzzleWorker = EngineWorker()
        opponent = EngineWorker()
        session = UUID()
        name = nil
        url = nil
        signature = nil
        smallNet = nil
        checks = EngineAnalysis.Cache()
        threatChecks.removeAll()
        misses = PracticeMissCache()
    }

    public func evaluate(position: Position, initial: String, prefix: [String], move: Move,
                         refresh: Bool = false, puzzleSolution: String? = nil) async throws -> Assessment {
        try await evaluate(position: position, initial: initial, prefix: prefix, move: move,
                           refresh: refresh, puzzleSolution: puzzleSolution, helper: nil)
    }

    private func evaluate(position: Position, initial: String, prefix: [String], move: Move,
                          refresh: Bool, puzzleSolution: String?, helper: SmallNet?) async throws -> Assessment {
        try await practiceCheck(position, initial: initial, prefix: prefix, move: move,
                                reference: puzzleSolution, policy: puzzleSolution == nil ? nil : .puzzle,
                                refresh: refresh, helper: helper) { executable in
            let parallel = puzzleSolution != nil && limit > 1 && hold == nil && !reduced
            return try await EngineAnalysis.grade(executable: executable, initialFEN: initial, prefix: prefix,
                                                  move: move.uci, refresh: refresh, puzzleSolution: puzzleSolution,
                                                  worker: helper?.worker ?? worker, cache: checks,
                                                  puzzleWorker: parallel ? (helper?.puzzleWorker ?? puzzleWorker) : nil)
        }
    }

    /// Consult the cache only after commitment. Even a hit must pass the same
    /// cancellation and engine identity checks as the foreground search.
    private func practiceCheck(_ board: Position, initial: String, prefix: [String], move: Move,
                               reference: String?, policy: PracticeMissCache.Policy?, refresh: Bool = false,
                               helper: SmallNet? = nil,
                               search: (URL) async throws -> Assessment) async throws -> Assessment {
        let started = session
        let cache = helper?.misses ?? misses
        let key = try policy.map { policy in
            let request = try EngineAnalysis.request(verify(started, helper: helper), initial, prefix, move.uci,
                                                     puzzleSolution: reference)
            return PracticeMissCache.Key(search: request, policy: policy)
        }
        if let key, !refresh {
            let saved = await cache.lookup(key, on: board, for: move)
            try verify(started, helper: helper)
            if let saved { return saved }
        }
        let result = try await foreground {
            try await run(position: board, move: move, helper: helper, search: search)
        }
        if let key {
            try verify(started, helper: helper)
            await cache.update(key, with: result, on: board, for: move)
            try verify(started, helper: helper)
        }
        return result
    }

    private func puzzleSearch<T: Sendable>(publicPosition: Bool,
        _ search: @escaping @MainActor (URL, EngineWorker, String) async throws -> T) async throws -> T {
        guard publicPosition, remotePuzzles, let remote = batchPool, let batch = remote.batch else {
            return try await pooled(.requested) { [self] executable, worker in
                try await search(executable, worker, name ?? "Stockfish")
            }
        }
        let id = puzzleID
        do {
            return try await pooled(.opportunistic, pool: remote) { [self] executable, worker in
                let validate = try batchTicket(remote) { [self] in remotePuzzles && puzzleID == id }
                // Geometry alone can rule a candidate out. Only count checks
                // that actually used the remote Stockfish process.
                defer { if id == puzzleID { workerPuzzleRunning = false } }
                let result = try await BatchWorker.$validateTicket.withValue({ [self] in
                    try validate()
                    workerPuzzleRunning = true
                }) {
                    try await search(executable, worker, batch.provenance)
                }
                try validate()
                if workerPuzzleRunning { workerPuzzlesReturned += 1 }
                return result
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LabError {
            throw error
        } catch {
            guard !Task.isCancelled, id == puzzleID, remote === batchPool else { throw CancellationError() }
            // Changing routes retires the epoch. Never checkpoint the failed
            // row. The refill owner restarts it on the local pool.
            workerFailed(error)
            throw CancellationError()
        }
    }

    func verifyCollection(_ puzzle: ReferencePuzzle) async throws -> UnfamiliarExample? {
        let started = session
        return try await pooled(.routine) { [self] executable, worker in
            try await puzzle.collectionExample(executable: executable, worker: worker) { [self] in
                try await self.verify(started)
            }
        }
    }

    public func referencePuzzle(_ candidate: ReferenceCandidate, publicScan: Bool = false) async throws -> ReferencePuzzle? {
        try await puzzleSearch(publicPosition: publicScan && !candidate.line.board.needsTables) { executable, worker, engine in
            let proof = try await MixedDetector.detect(candidate.line, executable: executable, worker: worker)
            guard let proof else { return nil }
            return ReferencePuzzle(candidate: candidate, proof: proof, engine: engine)
        }
    }

    public func checkReference(_ puzzle: ReferencePuzzle, move: Move) async throws -> Assessment? {
        guard let proof = puzzle.proof else { return nil }
        if let known = proof.trainingMatch(move) ?? puzzle.mateAssessment(move) { return known }
        let board = puzzle.board
        guard url != nil, !proof.exact, board.legalMoves.contains(move),
              let best = board.parse(proof.best) else { return nil }
        return try await compareAnswer(puzzle.line, reference: best, move: move, policy: .reference)
    }

    func verifyPuzzle(_ line: LabLine, plan: PuzzlePlan) async throws -> PuzzleCheck {
        try await pooled(.routine) { executable, worker in
            try await PuzzleCheck.verify(line, plan: plan, executable: executable, worker: worker)
        }
    }

    func puzzleFollowUps(_ line: LabLine, base: PuzzlePlan, solution: Assessment) async throws -> [PuzzleCheck.Step] {
        try await pooled(.routine) { executable, worker in
            try await PuzzleCheck.followUps(line, base: base, solution: solution, executable: executable, worker: worker)
        }
    }

    func checkEpisode(_ source: ReviewedMove, prefix: LabLine, played: Move, reply: Move?,
                      gameID: String) async throws -> EpisodeCheck {
        try await pooled(.routine) { [self] executable, worker in
            try await EpisodeDetector.check(source, prefix: prefix, played: played, reply: reply,
                gameID: gameID, executable: executable, worker: worker, engine: name ?? "Stockfish")
        }
    }

    func detectMixed(_ line: LabLine) async throws -> MixedProof? {
        try await pooled(.routine) { executable, worker in
            try await MixedDetector.detect(line, executable: executable, worker: worker)
        }
    }

    /// A notebook position is private. Use the foreground process even when
    /// background analysis and public puzzle scans have a remote worker.
    func studyProof(_ line: LabLine, mode: StudyVerificationMode) async throws -> StudyProof? {
        let started = session
        return try await foreground {
            let proof = try await StudyProof.verify(line, mode: mode, executable: verify(started), worker: worker)
            try verify(started)
            return proof
        }
    }

    func studyMoment(_ line: LabLine) async throws -> MomentStudy {
        let started = session
        guard let name else { throw EngineProbe.Failure.disconnected }
        return try await foreground {
            let study = try await MomentStudy.examine(line, executable: verify(started), worker: worker, engine: name)
            try verify(started)
            return study
        }
    }

    public func checkPrediction(_ decision: Decision, line moves: [String], at index: Int) async throws -> Assessment {
        try Task.checkCancellation()
        guard (1...4).contains(index), moves.indices.contains(index) else { throw LabError.invalid }
        var prefix = try decision.replayLine()
        for token in moves.prefix(index) {
            guard prefix.ended == nil, let move = prefix.board.parse(token), move.uci == token else { throw LabError.invalid }
            prefix.append(move)
        }
        guard prefix.ended == nil, let move = prefix.board.parse(moves[index]), move.uci == moves[index] else {
            throw LabError.invalid
        }
        if prefix.board.needsTables {
            let choices = try await EndgameTables.shared.choices(prefix)
            try Task.checkCancellation()
            return try choices.reviewAnswer(move: move, saved: nil)
        }
        guard prefix.supportsEstimate else { throw LabError.unavailable }
        return try await foreground {
            try await run(position: prefix.board, move: move) { executable in
                try await MixedSearch.grade(executable, line: prefix, reference: nil, move: move,
                                            worker: worker, reviewing: true)
            }
        }
    }

    public func checkMixed(_ proof: MixedProof, decision: Decision, move: Move) async throws -> Assessment {
        guard proof.valid(decision), decision.position.legalMoves.contains(move) else { throw LabError.invalid }
        if let result = proof.trainingMatch(move) { return result }
        guard !proof.exact, let reference = decision.position.parse(proof.best) else { throw LabError.invalid }
        return try await compareAnswer(decision.replayLine(), reference: reference, move: move,
                                       policy: proof.kind == .plans ? .plans : .mixed)
    }

    /// A disposable, foreground Stockfish comparison. No saved grade, puzzle
    /// cache, tablebase, or private worker participates in this request.
    public func whyNot(_ line: LabLine, move: Move, best: Move) async throws -> WhyNotComparison {
        try Task.checkCancellation()
        guard url != nil else { throw EngineProbe.Failure.disconnected }
        let started = session
        return try await foreground {
            let result = try await WhyNotComparison.search(verify(started), line: line, move: move,
                                                           best: best, worker: worker)
            try verify(started)
            return result
        }
    }

    /// Give the map its own temporary process so cancellation never interrupts
    /// the board's analysis or grading.
    public func checkThreats(_ position: Position, moves: [Move]) async throws -> [Move: ThreatVerdict] {
        try Task.checkCancellation()
        guard url != nil else { throw EngineProbe.Failure.disconnected }
        guard !moves.isEmpty else { return [:] }
        guard !position.legalMoves.isEmpty else { throw EngineProbe.Failure.invalidRequest }
        let started = session
        let fen = position.fen
        let requested = Set(moves)
        if let index = threatChecks.firstIndex(where: { $0.fen == fen && Set($0.verdicts.keys) == requested }) {
            try verify(started)
            let hit = threatChecks.remove(at: index)
            threatChecks.append(hit)
            return hit.verdicts
        }

        // The board cancels its task on each step. Wait before reserving
        // foreground analysis or starting a process, but never delay a hit.
        try await Task.sleep(for: .milliseconds(300))
        let results = try await foreground {
            let worker = EngineWorker()
            var remaining = requested
            var verdicts = [Move: ThreatVerdict]()
            for board in [position, position.afterPass].compactMap({ $0 }) where !remaining.isEmpty {
                let captures = board.legalMoves.filter { remaining.contains($0) && board.captures($0) }
                guard !captures.isEmpty else { continue }
                let result = try await MixedSearch.traps(verify(started), board: board, captures: captures,
                                                         worker: worker)
                try verify(started)
                verdicts.merge(result) { first, _ in first }
                remaining.subtract(captures)
            }
            guard remaining.isEmpty else { throw EngineProbe.Failure.invalidRequest }
            return verdicts
        }
        try verify(started)
        if threatChecks.count == 128 { threatChecks.removeFirst() }
        threatChecks.append((fen, results))
        return results
    }

    public func checkReview(_ saved: Assessment?, decision: Decision, move: Move) async throws -> Assessment {
        try Task.checkCancellation()
        guard case .game = decision.exercise, decision.position.legalMoves.contains(move),
              saved.map(decision.acceptsReview) ?? true else { throw LabError.invalid }
        if let match = saved?.matchingSolution(move) { return match }
        if decision.position.smallEnding {
            let choices = try await EndgameTables.shared.choices(decision.replayLine())
            try Task.checkCancellation()
            return try choices.reviewAnswer(move: move, saved: saved?.best)
        }
        let reference = saved.flatMap { decision.position.parse($0.best) }
        return try await compareAnswer(decision.replayLine(), reference: reference, move: move, policy: .review)
    }

    func compareAnswer(_ line: LabLine, reference: Move?, move: Move,
                       policy: PracticeMissCache.Policy) async throws -> Assessment {
        // Six-to-five captures can require a live Syzygy cross-check.
        let cacheable = line.board.pieces.lazy.filter { $0 != " " }.prefix(7).count == 7
        return try await practiceCheck(line.board, initial: line.boards[0].fen, prefix: line.moves.map(\.uci),
                                       move: move, reference: reference?.uci, policy: cacheable ? policy : nil) { executable in
            let result = try await MixedSearch.grade(executable, line: line, reference: reference,
                                                     move: move, worker: worker, reviewing: policy.reviewing)
            guard Decision.validate(result, on: line.board, for: move) else { throw EngineProbe.Failure.invalidResponse }
            return result
        }
    }

    func estimateLab(_ line: LabLine, actual: Move?, reuse: LabEstimate? = nil) async throws -> LabEstimate {
        let started = session
        return try await foreground {
            let result = try await EngineAnalysis.forecast(verify(started), line: line, actual: actual, worker: worker, reuse: reuse)
            try verify(started)
            return result
        }
    }

    /// Only the dedicated opponent process receives reduced-strength settings.
    public func opponentMove(in line: LabLine, settings: LabSettings, avoiding: Set<String> = []) async throws -> Move {
        guard line.ended == nil else { throw LabError.invalid }
        let started = session
        let reply = try await foreground {
            if settings.difficulty == .practice && !line.claimable {
                return try await EngineAnalysis.practiceReply(verify(started), line: line,
                                                              level: settings.skill, worker: opponent)
            }
            return try await EngineAnalysis.strongReply(verify(started), line: line,
                                                        maximum: settings.difficulty == .maximum,
                                                        avoiding: avoiding, worker: opponent)
        }
        try verify(started)
        return reply
    }

    public func labAdvance(_ run: LabRun) async throws -> LabWork {
        guard run.needsWork else { throw LabError.invalid }
        if run.pending == nil, run.preferences.difficulty == .practice, url != nil, !run.line.claimable {
            return .reply(try await opponentMove(in: run.line, settings: run.preferences))
        }
        if run.line.board.needsTables { return try await EndgameTables.shared.advance(run) }
        if run.pending != nil { return .checked(try await checkLab(run)) }
        let reply = try await opponentMove(in: run.line, settings: run.preferences, avoiding: run.avoiding)
        if run.line.claimable || !run.line.intendedClaims.isEmpty {
            let check = try await estimateLab(run.line, actual: reply)
            if check.after != .win && check.before != .win { return .claim }
        }
        return .reply(reply)
    }

    /// Use only an idle local process. A submission never queues behind this work.
    public func preparePuzzleSolution(_ run: PuzzleRun, decision: Decision) async throws {
        try Task.checkCancellation()
        guard case .game = decision.exercise, run.pending == nil, hold == nil, !reduced,
              let board = run.position(from: decision.position), !board.smallEnding,
              board.legalMoves.count > 1 else { return }
        let move = run.line[run.ply]
        let prefix = decision.prefix + run.prefix
        let initial = decision.initialFEN
        let line = try LabLine(initialFEN: initial, prefix: prefix)
        guard line.ended == nil, line.board == board, board.parse(move)?.uci == move else { return }
        let cache = checks, helper = smallNet, started = session
        let key = try EngineAnalysis.request(verify(started, helper: helper), initial, prefix, move, puzzleSolution: move)
        let budgets = MixedSearch.budgets
        guard await cache.solution(for: key, budgets: budgets) == nil, cache === checks else { return }
        let lines = try await pooled(.opportunistic) { [self] _, worker in
            guard try verify(started, helper: helper) == key.executable, !reduced else { throw CancellationError() }
            return try await EngineAnalysis.puzzleLines(key, on: board, budgets: budgets, worker: worker)
        }
        try verify(started, helper: helper)
        await cache.storeSolution(lines, for: key, budgets: budgets)
    }

    public func checkPuzzle(_ run: PuzzleRun, decision: Decision, personal: Bool = false) async throws -> Assessment {
        guard let board = run.position(from: decision.position), let pending = run.pending,
              let move = board.parse(pending) else { throw EngineProbe.Failure.invalidRequest }
        if board.smallEnding {
            var history = try decision.replayLine()
            for uci in run.prefix {
                guard let step = history.board.parse(uci) else { throw LabError.invalid }
                history.append(step)
            }
            let choices = try await EndgameTables.shared.choices(history)
            try Task.checkCancellation()
            return try choices.reviewAnswer(move: move, saved: run.line[run.ply])
        }
        let prefix = decision.prefix + run.prefix, solution = run.line[run.ply]
        guard personal, case .game = decision.exercise else {
            return try await evaluate(position: board, initial: decision.initialFEN, prefix: prefix,
                                      move: move, puzzleSolution: solution)
        }
        if let helper = smallNet {
            let started = session
            do {
                var check = try await evaluate(position: board, initial: decision.initialFEN, prefix: prefix,
                                               move: move, refresh: false, puzzleSolution: solution, helper: helper)
                check.puzzleEngine = EngineProbe.smallNetName
                return check
            } catch is CancellationError {
                throw CancellationError()
            } catch EngineProbe.Failure.invalidRequest {
                throw EngineProbe.Failure.invalidRequest
            } catch {
                // Never combine scores from different networks. A canceled or
                // disconnected attempt must not restart on the primary engine.
                try verify(started)
                smallNet = nil
            }
        }
        var check = try await evaluate(position: board, initial: decision.initialFEN, prefix: prefix,
                                       move: move, puzzleSolution: solution)
        check.puzzleEngine = name
        return check
    }

    /// One unrestricted discovery per board, including the start. A resignation
    /// or flag does not determine the value of the final position.
    func draftScore(_ item: LibraryGame, board index: Int,
                    priority: AnalysisWorkers.Priority = .requested, remote: Bool = false,
                    current: @escaping @MainActor @Sendable () -> Bool = { true }) async throws -> Double {
        let game = item.game
        guard game.positions.indices.contains(index) else { throw EngineProbe.Failure.invalidRequest }
        try Task.checkCancellation()
        let board = game.positions[index]
        let score: Double
        if index == game.moves.count,
           let terminal = try LabLine(start: game.positions[0], moves: game.moves).ended {
            score = switch terminal { case .win: 100; case .loss: 0; case .draw: 50 }
        } else {
            guard let legal = board.legalMoves.first else { throw EngineProbe.Failure.invalidRequest }
            let profile = AnalysisProfile(.standard)
            score = try await gameSearch(item, priority: priority, remote: remote, current: current) { executable, worker, cache in
                let key = try EngineAnalysis.request(executable, game.positions[0].fen,
                                                     game.moves.prefix(index).map(\.uci), legal.uci)
                return try await worker.run(key, timeout: .seconds(30), profile: profile) { session in
                    let query = ReviewSearch(session: session, position: key.position, board: board,
                                             profile: profile, cache: cache)
                    return Double(try await query.search(nodes: profile.preset.nodes / 10).expected) / 20
                }
            }
        }
        return board.turn == item.side ? score : 100 - score
    }

    public func explore(game: Game, ply: Int) async throws -> [CandidateLine] {
        guard game.positions.indices.contains(ply) else { throw EngineProbe.Failure.invalidRequest }
        return try await explore(line: LabLine(start: game.positions[0], moves: Array(game.moves.prefix(ply))))
    }

    public func explore(line: LabLine,
                        updates: (@MainActor @Sendable ([CandidateLine]) -> Void)? = nil) async throws -> [CandidateLine] {
        let started = session
        let profile = interactive
        let publish: EngineAnalysis.ExplorationUpdate?
        if let updates {
            publish = { [self] rows in
                try verify(started)
                guard interactive == profile else { throw CancellationError() }
                updates(rows)
            }
        } else {
            publish = nil
        }
        return try await foreground {
            let lines = try await EngineAnalysis.explore(executable: verify(started), line: line, profile: profile,
                                                         worker: worker, updates: publish)
            try verify(started)
            guard interactive == profile else { throw CancellationError() }
            return lines
        }
    }

    private func foreground<T>(_ operation: @MainActor () async throws -> T) async throws -> T {
        foregroundChecks += 1
        defer { foregroundChecks -= 1 }
        return try await operation()
    }

    private func reviewGame(_ decision: Decision, worker: EngineWorker, profile: AnalysisProfile = .init(.standard),
                            attackCheck: AttackCheck = .automatic, cache: ReviewSearchCache? = nil) async throws -> Assessment {
        let started = session
        return try await run(position: decision.position, move: decision.example) { executable in
            try await EngineAnalysis.review(executable: executable, decision: decision, profile: profile,
                                            attackCheck: attackCheck, cache: cache, worker: worker) { [self] in
                try await self.verify(started)
            }
        }
    }

    /// Check the pin and plan when the pool actually lends us a slot.
    /// Check the reservation again before each individual engine search.
    private func batchTicket(_ remote: AnalysisWorkers, current: @escaping @MainActor @Sendable () -> Bool)
        throws -> @MainActor @Sendable () throws -> Void {
        if let endpoint = remote.batch?.endpoint, plan?.persistent == true {
            try endpoint.validateForLaunch()
            guard try BatchPlan.read(for: endpoint) == plan else { throw BatchWorker.Failure.unavailable }
        }
        let id = batchID
        let validate: @MainActor @Sendable () throws -> Void = { [self] in
            try Task.checkCancellation()
            guard id == batchID, current() else { throw CancellationError() }
            guard plan?.permitsWork(at: .now) == true else { throw BatchWorker.Failure.unavailable }
        }
        try validate()
        return validate
    }

    /// The caller reserves a route. Recheck that reservation on admission and
    /// before each worker request, even when a report spans many checkpoints.
    private func gameSearch<T: Sendable>(_ item: LibraryGame, priority: AnalysisWorkers.Priority,
        remote: Bool, current: @escaping @MainActor @Sendable () -> Bool,
        _ search: @escaping @MainActor (URL, EngineWorker, ReviewSearchCache) async throws -> T) async throws -> T {
        guard ["1-0", "0-1", "1/2-1/2"].contains(item.game.tags["Result"] ?? "") else {
            throw EngineProbe.Failure.invalidRequest
        }
        guard current() else { throw CancellationError() }
        if !remote {
            let local: @MainActor (URL, EngineWorker) async throws -> T = { [self] executable, worker in
                guard current() else { throw CancellationError() }
                localRunning += 1
                defer { localRunning -= 1 }
                return try await search(executable, worker, reviewCache)
            }
            if priority == .manual { return try await local(verify(session), worker) }
            return try await pooled(priority, local)
        }

        guard let pool = batchPool, plan?.permits(item) == true else { throw EngineProbe.Failure.invalidRequest }
        let id = batchID
        return try await pooled(priority, pool: pool) { [self] executable, worker in
            let validate = try batchTicket(pool, current: current)
            workerRunning += 1
            defer { if id == batchID { workerRunning -= 1 } }
            let value = try await BatchWorker.$validateTicket.withValue(validate) {
                try await search(executable, worker, remoteReviewCache)
            }
            try validate()
            return value
        }
    }

    enum GameReview: Equatable, Sendable {
        case screen, report, witness, manual(recheck: Bool)

        var priority: AnalysisWorkers.Priority {
            switch self {
            case .screen, .witness: .routine
            case .report: .requested
            case .manual: .manual
            }
        }
    }

    /// The private process has already returned its result. A failure in
    /// the independent Mac search must not disconnect the private pool.
    struct LocalConfirmationFailure: LocalizedError {
        let cause: Error

        var errorDescription: String? {
            switch cause as? EngineProbe.Failure {
            case .timedOut: "Stockfish on this Mac timed out while confirming the worker’s result. Try again."
            case .disconnected: "Stockfish on this Mac stopped responding while confirming the worker’s result. Try again."
            default: "This Mac couldn’t confirm the worker’s result. " + cause.localizedDescription
            }
        }
    }

    func reviewMove(_ item: LibraryGame, ply: Int, kind: GameReview, remote: Bool,
                    onConfirmation: @escaping @MainActor @Sendable () -> Void = {},
                    current: @escaping @MainActor @Sendable () -> Bool) async throws -> ReviewedMove {
        let game = item.game
        guard game.moves.indices.contains(ply), let name else { throw EngineProbe.Failure.invalidRequest }
        guard current(), let epoch = backgroundSession else { throw CancellationError() }
        guard var source = remote ? remoteName(for: item) : name else { throw EngineProbe.Failure.invalidRequest }
        let decision = Decision(.game(item.id, ply), library: [item])
        let profile = kind == .screen ? automatic : AnalysisProfile(.standard)
        if kind.priority == .manual { foregroundChecks += 1 }
        defer { if kind.priority == .manual { foregroundChecks -= 1 } }

        // Turn affects the evidence we collect, never which pool runs it.
        @MainActor func compare(remote: Bool, reuse: Bool) async throws -> Assessment {
            try await gameSearch(item, priority: kind.priority, remote: remote, current: current) { [self] _, worker, lines in
                let cache = reuse ? lines : nil
                if let decision {
                    let attack: AttackCheck = kind == .manual(recheck: true) ? .recheck : .automatic
                    let result = try await reviewGame(decision, worker: worker, profile: profile,
                                                      attackCheck: attack, cache: cache)
                    if result.requiresMissConfirmation, profile != AnalysisProfile(.standard) {
                        return try await reviewGame(decision, worker: worker, cache: cache)
                    }
                    return result
                }
                return try await run(position: game.positions[ply], move: game.moves[ply]) { executable in
                    try await EngineAnalysis.reviewReply(executable: executable, game: game, at: ply,
                                                         worker: worker, cache: cache)
                }
            }
        }

        @MainActor func confirmLocally() async throws -> Assessment {
            var retried = false
            while !Task.isCancelled, current(), epoch == backgroundSession {
                do {
                    return try await compare(remote: false, reuse: false)
                } catch let failure as EngineProbe.Failure
                    where !retried && (failure == .timedOut || failure == .disconnected) {
                    // Keep the original reservation and retry only the Mac search.
                    retried = true
                    try await Task.sleep(for: .seconds(1))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw LocalConfirmationFailure(cause: error)
                }
            }
            throw CancellationError()
        }

        let result = try await compare(remote: remote, reuse: kind == .screen || kind == .report)
        if remote {
            guard current(), epoch == backgroundSession else { throw CancellationError() }
            workerReturned += 1
            if let decision {
                guard decision.validate(result, for: decision.example), result.material?.current == true else {
                    throw EngineProbe.Failure.invalidResponse
                }
            }
            // Never let a cache hit stand in for an independent local check.
            // The reservation remains pending but the SSH slot can now be reused.
            if result.requiresMissConfirmation {
                onConfirmation()
                let local = try await confirmLocally()
                guard local == result else { throw EngineProbe.Failure.invalidResponse }
                source += " · verified locally"
            }
        }
        try Task.checkCancellation()
        guard current(), epoch == backgroundSession else { throw CancellationError() }
        return ReviewedMove(assessment: result, engine: source, checked: .now)
    }

    @discardableResult
    private func verify(_ started: UUID, helper: SmallNet? = nil) throws -> URL {
        try Task.checkCancellation()
        guard session == started else { throw CancellationError() }
        guard let url, url.resolvingSymlinksInPath() == url, let signature,
              (try? Signature(url)) == signature else {
            disconnect()
            throw EngineProbe.Failure.invalidFile
        }
        if let helper {
            guard smallNet?.misses === helper.misses, helper.file.resolvingSymlinksInPath() == helper.file,
                  (try? Signature(helper.file)) == helper.signature else { throw EngineProbe.Failure.invalidFile }
            return helper.file
        }
        return url
    }

    private func run(position: Position, move: Move, helper: SmallNet? = nil,
                     search: (URL) async throws -> Assessment) async throws -> Assessment {
        let started = session
        let result = try await search(verify(started, helper: helper))
        try verify(started, helper: helper)
        guard result.bestLine.first == result.best, result.playedLine.first == move.uci,
              position.replay(result.bestLine) != nil, position.replay(result.playedLine) != nil else {
            throw EngineProbe.Failure.invalidResponse
        }
        return result
    }
}
