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
        for (slot, work) in running {
            let valid = switch work.kind {
            case .screen: library.validScreen(work.ticket, engine)
            case .witness: library.validWitnessCheck(work.ticket, engine)
            default: library.validPreparation(work.ticket, engine)
            }
            if slot >= engine.workerCount || !enabled(work.kind) || !valid {
                work.task.cancel()
                running[slot] = nil
            }
        }
        let id = UUID()
        request = id
        // Let valid in-flight work finish at fair temperature. Fill only the
        // remaining capacity, including jobs still occupying higher slots.
        let limit = reduced ? max(1, engine.workerCount / 2) : engine.workerCount
        let free = (0..<engine.workerCount).filter { running[$0] == nil }.prefix(max(0, limit - running.count))
        guard !free.isEmpty else { return }
        let jobs = library.candidates(session: epoch, now: now)
        let allowed = Set(Kind.allCases.filter(enabled))
        let reserved = Set(running.values.map { Exercise.game($0.ticket.gameID, $0.ticket.ply) })
        let preparing = Set(running.values.filter { $0.kind != .screen }.map { $0.ticket.gameID })
        let plan = await jobs.select(capacity: free.count, allowed: allowed, starting: nextKind,
                                     reserved: reserved, preparing: preparing)
        guard request == id, !Task.isCancelled, engine.backgroundSession == epoch else { return }
        for (slot, choice) in zip(free, plan) {
            let (kind, ticket, next) = choice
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
    let practice: Practice
    let waitingForTables: Set<Exercise>
    let session: UUID
    let now: Date

    func select(capacity: Int, allowed: Set<Kind>, starting: Int, reserved: Set<Exercise>,
                preparing: Set<String>) async -> [(Kind, AnalysisTicket, Int)] {
        var reserved = reserved, preparing = preparing, start = starting
        var choices = [(Kind, AnalysisTicket, Int)]()
        var remaining = allowed
        let kinds = Kind.allCases
        while choices.count < capacity && !remaining.isEmpty && !Task.isCancelled {
            let kind = kinds[start]
            start = (start + 1) % kinds.count
            guard remaining.contains(kind) else { continue }
            let ticket = switch kind {
            case .screen: screen(excluding: reserved)
            case .episode: episode(skipping: preparing)
            case .puzzle: puzzle(skipping: preparing)
            case .mixed: mixed(skipping: preparing)
            case .witness: witness(skipping: preparing)
            }
            guard let ticket else { remaining.remove(kind); continue }
            choices.append((kind, ticket, start))
            reserved.insert(.game(ticket.gameID, ticket.ply))
            if kind != .screen { preparing.insert(ticket.gameID) }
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

    func screen(excluding: Set<Exercise>) -> AnalysisTicket? {
        // Finish previously unseen decisions newest first. Older saved lines
        // remain readable while their detector upgrades wait behind new imports.
        let queued = games.filter { !reporting.contains($0.id) && analyses[$0.id]?.state == .queued }.sorted {
            ($0.game.playedAt ?? $0.imported, $0.id) > ($1.game.playedAt ?? $1.imported, $1.id)
        }
        var upgrade: AnalysisTicket?
        for item in queued {
            guard let job = analyses[item.id] else { continue }
            for ply in job.pending(in: item) where !excluding.contains(.game(item.id, ply)) {
                let ticket = AnalysisTicket(gameID: item.id, ply: ply, generation: job.generation, engineSession: session)
                if job.results[ply] == nil { return ticket }
                if upgrade == nil, !practice.needsReviewSource(item.id, ply: ply) { upgrade = ticket }
            }
        }
        return upgrade
    }
}
