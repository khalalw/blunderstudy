import Foundation
import Observation

/// Reduce admission gradually as the Mac warms up. A serious thermal event
/// still cancels every search immediately. Use uptime, independent of clock edits.
public struct AnalysisThermals: Sendable {
    private var lastHot: TimeInterval?
    private var lastWarm: TimeInterval?

    public init() {}

    public mutating func update(warm: Bool, hot: Bool, uptime: TimeInterval) -> (hold: Bool, reduced: Bool) {
        if hot { lastHot = uptime }
        if warm || hot { lastWarm = uptime }
        let cooling = lastHot.map { uptime - $0 < 15 } ?? false
        let reduced = lastWarm.map { uptime - $0 < 45 } ?? false
        return (cooling, reduced)
    }
}

/// A refill is not evidence of a new puzzle. Remember empty scans until
/// a game finishes or practice changes. A completed check can unlock a
/// follow-up even if no game has finished since the last scan.
struct PuzzleSearch {
    private var emptyRevision: Int?
    private var next: ContinuousClock.Instant?

    func due(revision: Int, at now: ContinuousClock.Instant = .now) -> Bool {
        emptyRevision != revision && (next.map { now >= $0 } ?? true)
    }

    mutating func searched(revision: Int, found: Bool, at now: ContinuousClock.Instant = .now) {
        emptyRevision = found ? nil : revision
        next = now + .seconds(3)
    }

    // Even with a single Mac slot a long puzzle cannot take the next turn.
    mutating func finished(at now: ContinuousClock.Instant = .now) {
        next = now + .seconds(3)
    }
}

/// One owner for the window. Reconcile only invalid reservations, so a save in
/// one lane never restarts an unrelated search. SQLite remains single-writer.
@MainActor @Observable
public final class AnalysisPool {
    enum Kind: CaseIterable, Sendable { case screen, episode, puzzle, mixed, witness }
    struct Work {
        let kind: Kind
        let ticket: AnalysisTicket
        let task: Task<Void, Never>
    }
    @ObservationIgnored private(set) var running = [Int: Work]()
    // A returned search can still be awaiting independent local confirmation.
    // Keep its move reserved without tying up the freed private slot.
    @ObservationIgnored private var confirming = [AnalysisTicket: Work]()
    @ObservationIgnored private var request = UUID()
    @ObservationIgnored private var nextKind = 0
    @ObservationIgnored private var puzzleSearch = PuzzleSearch()
    package private(set) var preparingPersonalPuzzle = false
    public private(set) var completions = 0
    public init() {}

    public func stop() {
        request = UUID()
        for work in running.values { work.task.cancel() }
        running.removeAll()
        preparingPersonalPuzzle = false
        for work in confirming.values { work.task.cancel() }
        confirming.removeAll()
    }

    public func stopWitnessChecks() {
        request = UUID()
        for (slot, work) in running where work.kind == .witness {
            work.task.cancel()
            running[slot] = nil
        }
    }

    public func update(library: Library, engine: LocalEngine, hold: AnalysisHold?,
                       reduced: Bool = false, puzzles: Bool = true, mixed: Bool = true, episodes: Bool = true,
                       recheckWitnesses: Bool = true, now: Date = .now) async {
        guard !Task.isCancelled else { return }
        engine.updatePool(hold: hold, reduced: reduced)
        let schedule = library.analysisSchedule
        guard hold == nil, let epoch = engine.backgroundSession, schedule.canStart(.screen, in: library) else {
            stop()
            return
        }
        func enabled(_ kind: Kind) -> Bool {
            let requested = switch kind {
            case .screen: true
            case .episode: episodes
            case .mixed: mixed
            case .puzzle: puzzles
            case .witness: recheckWitnesses
            }
            return requested && schedule.canStart(kind, in: library)
        }
        let worker = library.temporary ? nil : engine.screeningWorker
        let localSlots = 0..<engine.workerCount
        let remoteSlots = engine.workerCount..<(engine.workerCount + (worker?.slots ?? 0))
        let active = library.gameAnalysisActive
        var keepPuzzle = false
        for (slot, work) in running {
            let valid = switch work.kind {
            case .screen: library.validScreen(work.ticket, engine)
            case .witness: library.validWitnessCheck(work.ticket, engine)
            case .puzzle: (!active || !keepPuzzle) && library.validPreparation(work.ticket, engine, puzzle: true)
            default: library.validPreparation(work.ticket, engine)
            }
            if slot >= remoteSlots.upperBound || !enabled(work.kind) || !valid {
                work.task.cancel()
                running[slot] = nil
            } else if work.kind == .puzzle {
                keepPuzzle = true
            }
        }
        preparingPersonalPuzzle = keepPuzzle
        for (ticket, work) in confirming where !library.validScreen(ticket, engine) {
            work.task.cancel()
            confirming[ticket] = nil
        }
        let id = UUID()
        request = id
        // Reduce admission separately for each pool without cancelling valid work.
        func free(_ slots: Range<Int>) -> [Int] {
            let available = slots.filter { running[$0] == nil }
            guard reduced else { return available }
            let occupied = slots.count - available.count
            return Array(available.prefix(max(0, max(1, slots.count / 2) - occupied)))
        }
        let local = free(localSlots), remote = free(remoteSlots)
        guard !local.isEmpty || !remote.isEmpty else { return }
        let queueRevision = library.queueRevision
        let jobs = library.candidates(session: epoch, now: now)
        var allowed = Set(Kind.allCases.filter(enabled))
        let puzzleRevision = library.puzzleInputsRevision + library.practiceChangeNumber
        if active && (keepPuzzle || !puzzleSearch.due(revision: puzzleRevision)) {
            allowed.remove(.puzzle)
        }
        let pending = running.values.map(\.ticket) + confirming.keys
        let reserved = Set(pending.filter { !$0.isDraft }.map { Exercise.game($0.gameID, $0.ply) })
        let drawing = Set(running.values.filter { $0.ticket.isDraft }.map { Exercise.game($0.ticket.gameID, $0.ticket.ply) })
        let preparing = Set(running.values.filter { $0.kind != .screen }.map { $0.ticket.gameID })
        let (plan, searched) = await jobs.select(local: local, remote: remote, worker: worker?.plan,
                                                  allowed: allowed, starting: nextKind,
                                                  reserved: reserved, drawing: drawing, preparing: preparing)
        guard request == id, !Task.isCancelled, engine.backgroundSession == epoch,
              library.queueRevision == queueRevision, jobs.reporting == library.reportingGames,
              jobs.reviewSources == library.reviewSources, jobs.gameAnalysisActive == library.gameAnalysisActive else { return }
        if searched {
            puzzleSearch.searched(revision: puzzleRevision, found: plan.contains { $0.1 == .puzzle })
        }
        for (slot, kind, ticket, next) in plan {
            guard running[slot] == nil, enabled(kind) else { continue }
            nextKind = next
            let remote = remoteSlots.contains(slot)
            let task = Task(priority: .utility) { [weak self] in
                guard !Task.isCancelled else { return }
                switch kind {
                case .screen:
                    await AnalysisJobs(library: library).analyze(ticket, using: engine, remote: remote) { [weak self] in
                        guard let self, !Task.isCancelled, self.confirming.count < engine.remoteCapacity,
                              let work = self.running[slot], work.ticket == ticket else { return }
                        self.confirming[ticket] = work
                        self.running[slot] = nil
                        self.completions += 1
                    }
                case .episode: await library.prepareEpisode(ticket, using: engine)
                case .mixed: await library.prepareMixed(ticket, using: engine)
                case .puzzle: await library.preparePuzzle(ticket, using: engine)
                case .witness: await AnalysisJobs(library: library).recheckWitness(ticket, using: engine, remote: remote)
                }
                // Cancelled tasks may have already been replaced in this slot.
                guard !Task.isCancelled, let self else { return }
                if self.confirming.removeValue(forKey: ticket) == nil { self.running[slot] = nil }
                if kind == .puzzle {
                    self.puzzleSearch.finished()
                    self.preparingPersonalPuzzle = self.running.values.contains { $0.kind == .puzzle }
                }
                self.completions += 1
            }
            if kind == .puzzle { preparingPersonalPuzzle = true }
            running[slot] = Work(kind: kind, ticket: ticket, task: task)
        }
    }
}

extension Practice {
    /// Both roles of a paired puzzle rely on the original player's review.
    /// Index issued turns and deferred answers once per practice change.
    var reviewSources: [String: Set<Int>] {
        var sources = [String: Set<Int>]()
        func keep(_ exercise: Exercise) {
            guard let id = exercise.gameID, let ply = exercise.sourcePly else { return }
            sources[id, default: []].insert(ply)
        }
        for exercise in active?.items ?? [] { keep(exercise) }
        for attempt in attempts where attempt.assessment == nil && attempt.hint == nil && attempt.puzzle?.run.pending != nil {
            keep(attempt.exercise)
        }
        return sources
    }
}

extension GameAnalysis {
    // A new check cannot replace a source. Only upgrades to existing
    // player reviews are deferred until the player finishes the turn.
    func canScreen(_ ply: Int, in item: LibraryGame, protecting sources: Set<Int>?) -> Bool {
        needsAnalysis(at: ply, in: item) && (results[ply] == nil || sources?.contains(ply) != true)
    }

    func hasScreenableMoves(in item: LibraryGame, protecting sources: Set<Int>?, playerOnly: Bool = false) -> Bool {
        // Queued jobs always have a gap. Only inspect plies for games with
        // a protected review or when locating the first unfinished player.
        guard let sources else { return !playerOnly || needsPlayerMoves(in: item) }
        return item.game.moves.indices.contains { ply in
            (!playerOnly || item.game.positions[ply].turn == item.side) && canScreen(ply, in: item, protecting: sources)
        }
    }
}

package enum AnalysisPhase: Sendable {
    case recent, players, replies

    package static func current(games: [LibraryGame], analyses: [String: GameAnalysis],
                                reporting: Set<String>, reviewSources: [String: Set<Int>] = [:]) -> AnalysisPhase? {
        let queue = ScreeningQueue.select(games: games, analyses: analyses, reporting: reporting, reviewSources: reviewSources)
        return queue.games.isEmpty ? nil : queue.stage
    }
}

/// A short-lived immutable view of the queue. Selection runs off the main actor.
struct AnalysisCandidates: Sendable {
    typealias Kind = AnalysisPool.Kind
    let games: [LibraryGame]
    let reporting: Set<String>
    let analyses: [String: GameAnalysis]
    let drafts: [String: BackgroundDraft]
    let practice: Practice
    let reviewSources: [String: Set<Int>]
    let gameAnalysisActive: Bool
    let waitingForTables: Set<Exercise>
    let session: UUID
    let now: Date

    typealias Assignment = (Int, Kind, AnalysisTicket, Int)

    func select(local: [Int], remote: [Int], worker: BatchPlan?, allowed: Set<Kind>, starting: Int,
                reserved: Set<Exercise>, drawing: Set<Exercise>, preparing: Set<String>) async
        -> (work: [Assignment], searched: Bool) {
        if gameAnalysisActive {
            guard allowed.contains(.screen) else { return ([], false) }
            let queue = screeningQueue
            // Only personal puzzles may share the older phases. Take a
            // single Mac slot only when there is an eligible ticket.
            let search = reporting.isEmpty && queue.stage != .recent && !local.isEmpty &&
                allowed.contains(.puzzle) && preparing.isEmpty
            var choices = [Assignment]()
            if search, let slot = local.first, let ticket = nextPuzzle(skipping: []) {
                choices.append((slot, .puzzle, ticket, starting))
            }
            let slots = local.dropFirst(choices.count)
            let plan = screens(in: queue, excluding: reserved, drawing: drawing, skipping: preparing,
                               local: slots.count, remote: remote.count, worker: worker)
            choices += zip(remote, plan.remote).map { ($0, .screen, $1, starting) }
            choices += zip(slots, plan.local).map { ($0, .screen, $1, starting) }
            return (choices, search)
        }

        var preparing = preparing, start = starting
        var choices = [Assignment]()
        let kinds = Kind.allCases
        var remaining = allowed.subtracting([.screen])
        var slots = local[...]
        while let slot = slots.first, !remaining.isEmpty && !Task.isCancelled {
            let kind = kinds[start]
            start = (start + 1) % kinds.count
            guard remaining.contains(kind) else { continue }
            let ticket = preparation(kind, skipping: preparing)
            guard let ticket else { remaining.remove(kind); continue }
            slots.removeFirst()
            choices.append((slot, kind, ticket, start))
            preparing.insert(ticket.gameID)
        }
        // Historical checks must not displace a ready personal puzzle.
        if allowed.contains(.witness), let worker, !remote.isEmpty {
            var blocked = preparing
            if allowed.contains(.puzzle), let next = puzzle(skipping: preparing) {
                blocked.insert(next.gameID)
            }
            let next = choices.last?.3 ?? starting
            for slot in remote {
                guard let ticket = witness(skipping: blocked, worker: worker) else { break }
                blocked.insert(ticket.gameID)
                choices.append((slot, .witness, ticket, next))
            }
        }
        return (choices, false)
    }

    func preparation(_ kind: Kind, skipping: Set<String>) -> AnalysisTicket? {
        switch kind {
        case .screen: nil
        case .episode: episode(skipping: skipping)
        case .puzzle: puzzle(skipping: skipping)
        case .mixed: mixed(skipping: skipping)
        case .witness: witness(skipping: skipping)
        }
    }

    // Never put a partially reviewed game back in the player screening queue.
    func witness(skipping: Set<String>, worker: BatchPlan? = nil) -> AnalysisTicket? {
        guard !gameAnalysisActive else { return nil }
        for item in games {
            guard !Task.isCancelled else { return nil }
            guard !skipping.contains(item.id), worker?.permits(item) != false,
                  let job = analyses[item.id], job.state == .idle else { continue }
            for ply in item.game.moves.indices where job.needsWitnessCheck(at: ply) &&
                reviewSources[item.id]?.contains(ply) != true {
                return AnalysisTicket(gameID: item.id, ply: ply, generation: job.generation, engineSession: session)
            }
        }
        return nil
    }

    func episode(skipping: Set<String>) -> AnalysisTicket? {
        guard !gameAnalysisActive else { return nil }
        let schedule = practice.schedule
        for item in games.sorted(by: { ($0.game.playedAt ?? $0.imported) > ($1.game.playedAt ?? $1.imported) }) {
            guard !skipping.contains(item.id), let job = analyses[item.id], job.state == .idle else { continue }
            for ply in job.results.keys.sorted() {
                let key = Exercise.game(item.id, ply)
                guard item.automaticPractice || schedule[key]?.manual == true,
                      !waitingForTables.contains(key), !job.disputed(ply), job.episodes?[ply]?.current != true,
                      let source = job.results[ply], EpisodeDetector.candidate(source, at: item.game.positions[ply]) else { continue }
                return AnalysisTicket(gameID: item.id, ply: ply, generation: job.generation, engineSession: session)
            }
        }
        return nil
    }

    func puzzle(skipping: Set<String>) -> AnalysisTicket? {
        guard reporting.isEmpty, !gameAnalysisActive || screeningQueue.stage != .recent else { return nil }
        return nextPuzzle(skipping: skipping)
    }

    private func nextPuzzle(skipping: Set<String>) -> AnalysisTicket? {
        let eligible = games.filter { item in
            !skipping.contains(item.id) && (!gameAnalysisActive || analyses[item.id]?.fullyChecked(in: item) == true)
        }
        return PersonalPuzzles.nextCheck(games: eligible, analyses: analyses, practice: practice,
                                         session: session, now: now, excluding: waitingForTables)
    }

    func mixed(skipping: Set<String>) -> AnalysisTicket? {
        guard !gameAnalysisActive else { return nil }
        return MixedSample.next(games: games.filter { !skipping.contains($0.id) }, analyses: analyses, practice: practice, session: session,
                                now: now, excluding: waitingForTables)
    }

    var screeningQueue: ScreeningQueue {
        ScreeningQueue.select(games: games, analyses: analyses, reporting: reporting, reviewSources: reviewSources)
    }

    func screen(excluding: Set<Exercise>) -> AnalysisTicket? {
        screens(in: screeningQueue, excluding: excluding, drawing: [], skipping: [],
                local: 1, remote: 0, worker: nil, direct: true).local.first
    }

    // Visit each game once per refill, regardless of the number of free slots.
    // A draft addresses a board; a verification addresses the move from it.
    private func screens(in queue: ScreeningQueue, excluding: Set<Exercise>, drawing: Set<Exercise>,
                         skipping: Set<String>, local: Int, remote: Int, worker: BatchPlan?,
                         direct: Bool = false) -> (local: [AnalysisTicket], remote: [AnalysisTicket]) {
        var slots = ScreenSlots(localLimit: local, remoteLimit: worker == nil ? 0 : remote)
        var reply: AnalysisTicket?
        for item in queue.games {
            guard !Task.isCancelled, !slots.full else { break }
            guard !skipping.contains(item.id), let job = analyses[item.id] else { continue }
            let eligible = worker?.permits(item) == true
            if !slots.available(eligible) { continue }
            let draft = drafts[item.id].flatMap { $0.session == session ? $0 : nil }
            var moves = queue.stage == .players ? job.pending(in: item) : job.pendingAnalysis(in: item)
            if let sources = reviewSources[item.id] {
                moves.removeAll { !job.canScreen($0, in: item, protecting: sources) }
            }
            func ticket(_ index: Int, isDraft: Bool = false) -> AnalysisTicket {
                AnalysisTicket(gameID: item.id, ply: index, generation: job.generation,
                               engineSession: session, isDraft: isDraft)
            }

            var waiting = false
            if !direct, job.analyzesBothSides {
                // Pending plies are ascending. Neighbors share one draft board.
                var last: Int?
                boards: for ply in moves {
                    for index in ply...(ply + 1) where last != index && draft?.attempted(index) != true {
                        last = index
                        waiting = true
                        if !drawing.contains(.game(item.id, index)) { slots.offer(ticket(index, isDraft: true), eligible) }
                        if !slots.available(eligible) { break boards }
                    }
                }
            }
            if waiting { continue }
            if let draft { moves = DraftPass.order(moves, scores: draft.scores) }
            // Keep the draft ranking, but get one usable personal decision
            // checked before spending the first session on opponent replies.
            if !direct, reporting.isEmpty, item.automaticPractice, !item.isSparring,
               !practice.attempts.reversed().contains(where: { $0.exercise.gameID != nil }),
               !job.results.contains(where: { $0.key >= 2 && $0.value.assessment.trainingGrade != nil }),
               let first = moves.firstIndex(where: {
                   $0 >= 2 && item.game.positions[$0].turn == item.side &&
                       !excluding.contains(.game(item.id, $0)) && item.game.positions[$0].legalMoves.count > 1
               }) {
                moves.insert(moves.remove(at: first), at: 0)
            }
            for ply in moves where !excluding.contains(.game(item.id, ply)) {
                let player = item.game.positions[ply].turn == item.side
                if direct && !player {
                    // Direct callers finish player checks and upgrades before filling replies.
                    if reply == nil { reply = ticket(ply) }
                    continue
                }
                let upgrade = job.reportMove(at: ply) != nil
                slots.offer(ticket(ply), eligible, upgrade: upgrade)
                if !slots.available(eligible) { break }
            }
        }
        slots.fillUpgrades()
        if let reply, slots.local.isEmpty { slots.offer(reply, false) }
        return (slots.local, slots.remote)
    }
}

/// Offer the same ordered work to both pools. Prefer private capacity for
/// authorized games so the Mac can also work on local-only positions.
private struct ScreenSlots {
    let localLimit: Int
    let remoteLimit: Int
    var local = [AnalysisTicket]()
    var remote = [AnalysisTicket]()
    var upgrades = [(AnalysisTicket, Bool)]()
    var authorizedUpgrades = 0

    var full: Bool { !available(true) }

    func available(_ authorized: Bool) -> Bool {
        local.count < localLimit || (authorized && remote.count < remoteLimit)
    }

    mutating func offer(_ ticket: AnalysisTicket, _ authorized: Bool, upgrade: Bool = false) {
        if upgrade {
            // Unchecked moves come first. Bound fallback storage to a window
            // for each eligibility group, even in an entire library upgrade.
            if authorized {
                guard authorizedUpgrades < remoteLimit + localLimit else { return }
                authorizedUpgrades += 1
            } else if upgrades.count - authorizedUpgrades >= localLimit { return }
            upgrades.append((ticket, authorized))
        } else if authorized && remote.count < remoteLimit {
            remote.append(ticket)
        } else if local.count < localLimit {
            local.append(ticket)
        }
    }

    mutating func fillUpgrades() {
        for (ticket, authorized) in upgrades where !full { offer(ticket, authorized) }
    }
}

struct ScreeningQueue {
    let games: [LibraryGame]
    var stage = AnalysisPhase.recent

    static func select(games: [LibraryGame], analyses: [String: GameAnalysis],
                       reporting: Set<String>, reviewSources: [String: Set<Int>]) -> Self {
        let batch = analyses.values.first { $0.state == .queued && $0.queueBatch != nil }?.queueBatch
        let members = games.filter { item in
            guard let job = analyses[item.id] else { return false }
            return job.state == .queued || (batch != nil && job.queueBatch == batch)
        }.sorted {
            ($0.game.playedAt ?? $0.imported, $0.id) > ($1.game.playedAt ?? $1.imported, $1.id)
        }
        func waiting(_ item: LibraryGame) -> Bool {
            guard let job = analyses[item.id], job.state == .queued, !reporting.contains(item.id) else { return false }
            return job.hasScreenableMoves(in: item, protecting: reviewSources[item.id])
        }
        // Count completed members before filtering to keep the cutoff fixed
        // through drains, pause/resume, and app restarts.
        let recent = members.prefix(10).filter(waiting)
        if !recent.isEmpty { return ScreeningQueue(games: recent) }
        let older = members.dropFirst(10).filter(waiting)
        // Stop at the first unfinished player. Scanning every position of
        // the entire backlog for every worker completion is expensive.
        if let first = older.firstIndex(where: {
            analyses[$0.id]?.hasScreenableMoves(in: $0, protecting: reviewSources[$0.id], playerOnly: true) == true
        }) {
            return ScreeningQueue(games: Array(older[first...]), stage: .players)
        }
        return ScreeningQueue(games: older, stage: .replies)
    }
}
