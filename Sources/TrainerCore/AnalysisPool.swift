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
    @ObservationIgnored private var request = UUID()
    @ObservationIgnored private var nextKind = 0
    public private(set) var completions = 0
    public init() {}

    public func stop() {
        request = UUID()
        for work in running.values { work.task.cancel() }
        running.removeAll()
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
        guard hold == nil, let epoch = engine.backgroundSession, library.ready,
              library.busy == nil, library.analysisProblem == nil else { stop(); return }
        func enabled(_ kind: Kind) -> Bool {
            if kind != .screen && (library.temporary || library.practice.active != nil || library.lab.current != nil) { return false }
            return switch kind {
            case .screen: true
            case .episode: episodes && library.episodeProblem == nil
            case .mixed: mixed && library.mixedProblem == nil
            case .puzzle: puzzles && library.puzzleProblem == nil
            case .witness: recheckWitnesses && library.practice.daily == nil
            }
        }
        let worker = library.temporary ? nil : engine.screeningWorker
        let localSlots = 0..<engine.workerCount
        let remoteSlots = engine.workerCount..<(engine.workerCount + (worker?.slots ?? 0))
        for (slot, work) in running {
            let valid = switch work.kind {
            case .screen: library.validScreen(work.ticket, engine)
            case .witness: library.validWitnessCheck(work.ticket, engine)
            default: library.validPreparation(work.ticket, engine, puzzle: work.kind == .puzzle)
            }
            if slot >= remoteSlots.upperBound || !enabled(work.kind) || !valid {
                work.task.cancel()
                running[slot] = nil
            }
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
        let jobs = library.candidates(session: epoch, now: now)
        let allowed = Set(Kind.allCases.filter(enabled))
        let reserved = Set(running.values.filter { !$0.ticket.isDraft }.map { Exercise.game($0.ticket.gameID, $0.ticket.ply) })
        let drawing = Set(running.values.filter { $0.ticket.isDraft }.map { Exercise.game($0.ticket.gameID, $0.ticket.ply) })
        let preparing = Set(running.values.filter { $0.kind != .screen }.map { $0.ticket.gameID })
        let plan = await jobs.select(local: local, remote: remote, worker: worker?.plan,
                                     allowed: allowed, starting: nextKind,
                                     reserved: reserved, drawing: drawing, preparing: preparing)
        guard request == id, !Task.isCancelled, engine.backgroundSession == epoch else { return }
        for (slot, kind, ticket, next) in plan {
            guard running[slot] == nil, enabled(kind) else { continue }
            nextKind = next
            let task = Task(priority: .utility) { [weak self] in
                guard !Task.isCancelled else { return }
                switch kind {
                case .screen: await library.analyze(ticket, using: engine)
                case .episode: await library.prepareEpisode(ticket, using: engine)
                case .mixed: await library.prepareMixed(ticket, using: engine)
                case .puzzle: await library.preparePuzzle(ticket, using: engine)
                case .witness: await AnalysisJobs(library: library).recheckWitness(ticket, using: engine)
                }
                // Cancelled tasks may have already been replaced in this slot.
                guard !Task.isCancelled, let self else { return }
                self.running[slot] = nil
                self.completions += 1
            }
            running[slot] = Work(kind: kind, ticket: ticket, task: task)
        }
    }
}

extension Practice {
    /// Both roles of a paired puzzle rely on the original player's review.
    /// Replacing it clears its follow-ups, so let issued turns finish first.
    func needsReviewSource(_ gameID: String, ply: Int) -> Bool {
        func matches(_ exercise: Exercise) -> Bool {
            exercise.gameID == gameID && exercise.sourcePly == ply
        }
        if let active, active.items.contains(where: matches) { return true }
        return attempts.contains { attempt in
            attempt.assessment == nil && attempt.hint == nil && attempt.puzzle?.run.pending != nil &&
                matches(attempt.exercise)
        }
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
    let waitingForTables: Set<Exercise>
    let session: UUID
    let now: Date

    func select(local: [Int], remote: [Int], worker: BatchPlan?, allowed: Set<Kind>, starting: Int,
                reserved: Set<Exercise>, drawing: Set<Exercise>, preparing: Set<String>) async -> [(Int, Kind, AnalysisTicket, Int)] {
        var reserved = reserved, drawing = drawing, preparing = preparing, start = starting
        var choices = [(Int, Kind, AnalysisTicket, Int)]()
        // Only eligible screens can reserve a remote slot. AnalysisJobs rechecks
        // the live plan before sending anything, including after a route change.
        // Choose a single stage before dividing work between engines. Even
        // reserved player moves must finish before older replies can start.
        let queue = allowed.contains(.screen) ? screeningQueue : ScreeningQueue(games: [])
        var screening = Set(reserved.union(drawing).compactMap(\.gameID))
        if let worker, queue.stage != .replies {
            for slot in remote {
                guard !Task.isCancelled, let ticket = screen(excluding: reserved, in: queue, worker: worker,
                                                            remote: true, preparing: preparing) else { break }
                choices.append((slot, .screen, ticket, start))
                reserved.insert(.game(ticket.gameID, ticket.ply))
                screening.insert(ticket.gameID)
            }
        }
        var remaining = allowed
        let kinds = Kind.allCases
        var slots = local[...]
        while let slot = slots.first, !remaining.isEmpty && !Task.isCancelled {
            let kind = kinds[start]
            start = (start + 1) % kinds.count
            guard remaining.contains(kind) else { continue }
            let ticket = switch kind {
            case .screen: screen(excluding: reserved, in: queue, worker: worker, drawing: drawing, preparing: preparing)
            case .episode: episode(skipping: preparing)
            case .puzzle: puzzle(skipping: preparing.union(screening))
            case .mixed: mixed(skipping: preparing)
            case .witness: witness(skipping: preparing)
            }
            guard let ticket else { remaining.remove(kind); continue }
            slots.removeFirst()
            choices.append((slot, kind, ticket, start))
            let key = Exercise.game(ticket.gameID, ticket.ply)
            if ticket.isDraft { drawing.insert(key) } else { reserved.insert(key) }
            // A puzzle checkpoint advances the game's generation. Never
            // invalidate a simultaneous reply search in the same game.
            if kind == .screen { screening.insert(ticket.gameID) } else { preparing.insert(ticket.gameID) }
        }
        return choices
    }

    // Never put a partially reviewed game back in the player screening queue.
    func witness(skipping: Set<String>) -> AnalysisTicket? {
        for item in games {
            guard !Task.isCancelled else { return nil }
            guard !reporting.contains(item.id), !skipping.contains(item.id),
                  let job = analyses[item.id], job.state == .idle else { continue }
            for ply in item.game.moves.indices where job.needsWitnessCheck(at: ply) &&
                !practice.needsReviewSource(item.id, ply: ply) {
                return AnalysisTicket(gameID: item.id, ply: ply, generation: job.generation, engineSession: session)
            }
        }
        return nil
    }

    func episode(skipping: Set<String>) -> AnalysisTicket? {
        let schedule = practice.schedule
        for item in games.sorted(by: { ($0.game.playedAt ?? $0.imported) > ($1.game.playedAt ?? $1.imported) }) {
            guard !reporting.contains(item.id), !skipping.contains(item.id), let job = analyses[item.id], job.state == .idle else { continue }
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
        return PersonalPuzzles.nextCheck(games: games.filter { !reporting.contains($0.id) && !skipping.contains($0.id) },
                                         analyses: analyses, practice: practice, session: session,
                                         now: now, excluding: waitingForTables)
    }

    func mixed(skipping: Set<String>) -> AnalysisTicket? {
        return MixedSample.next(games: games.filter { !reporting.contains($0.id) && !skipping.contains($0.id) }, analyses: analyses, practice: practice, session: session,
                                now: now, excluding: waitingForTables)
    }

    private struct ScreeningQueue {
        enum Stage { case recent, players, replies }
        let games: [LibraryGame]
        var stage = Stage.recent
    }

    private var screeningQueue: ScreeningQueue {
        let batch = analyses.values.first { $0.state == .queued && $0.queueBatch != nil }?.queueBatch
        let members = games.filter { item in
            guard let job = analyses[item.id] else { return false }
            return job.state == .queued || (batch != nil && job.queueBatch == batch)
        }.sorted {
            ($0.game.playedAt ?? $0.imported, $0.id) > ($1.game.playedAt ?? $1.imported, $1.id)
        }
        func waiting(_ item: LibraryGame) -> Bool {
            analyses[item.id]?.state == .queued && !reporting.contains(item.id)
        }
        // Count completed members before filtering to keep the cutoff fixed
        // through drains, pause/resume, and app restarts.
        let recent = members.prefix(10).filter(waiting)
        if !recent.isEmpty { return ScreeningQueue(games: recent) }
        let older = members.dropFirst(10).filter(waiting)
        // Stop at the first unfinished player. Scanning every position of
        // the entire backlog for every worker completion is expensive.
        if let first = older.firstIndex(where: { analyses[$0.id]?.needsPlayerMoves(in: $0) == true }) {
            return ScreeningQueue(games: Array(older[first...]), stage: .players)
        }
        return ScreeningQueue(games: older, stage: .replies)
    }

    func screen(excluding: Set<Exercise>) -> AnalysisTicket? {
        screen(excluding: excluding, in: screeningQueue, direct: true)
    }

    private func screen(excluding: Set<Exercise>, in queue: ScreeningQueue, worker: BatchPlan? = nil,
                        remote: Bool = false, drawing: Set<Exercise> = [], preparing: Set<String> = [],
                        direct: Bool = false) -> AnalysisTicket? {
        var upgrade: AnalysisTicket?
        var reply: AnalysisTicket?
        for item in queue.games {
            guard !Task.isCancelled else { return nil }
            guard !preparing.contains(item.id), let job = analyses[item.id] else { continue }
            let privateWorker = worker?.permits(item) == true
            if remote && !privateWorker { continue }
            let draft = drafts[item.id].flatMap { $0.session == session ? $0 : nil }
            var moves = remote || queue.stage == .players ? job.pending(in: item) : job.pendingAnalysis(in: item)
            if !direct, !remote, job.analyzesBothSides {
                // Find only the next unreserved board. Never sort the full game
                // for each free worker as the draft fills.
                var waiting = false
                for ply in moves {
                    for index in ply...(ply + 1) where draft?.attempted(index) != true {
                        if drawing.contains(.game(item.id, index)) {
                            waiting = true
                            continue
                        }
                        return AnalysisTicket(gameID: item.id, ply: index, generation: job.generation,
                                              engineSession: session, isDraft: true)
                    }
                }
                if waiting { continue }
            }
            if !remote && privateWorker {
                moves.removeAll { item.game.positions[$0].turn == item.side }
            }
            guard !moves.isEmpty else { continue }
            if let draft {
                moves = DraftPass.order(moves, scores: draft.scores)
            }
            for ply in moves where !excluding.contains(.game(item.id, ply)) {
                let ticket = AnalysisTicket(gameID: item.id, ply: ply, generation: job.generation, engineSession: session)
                if direct && item.game.positions[ply].turn != item.side {
                    // Direct callers finish player checks and upgrades before filling replies.
                    if reply == nil { reply = ticket }
                    continue
                }
                if job.reportMove(at: ply) == nil { return ticket }
                if upgrade == nil, !practice.needsReviewSource(item.id, ply: ply) { upgrade = ticket }
            }
        }
        return upgrade ?? reply
    }
}
