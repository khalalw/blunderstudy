import Foundation
import Observation

/// Live admission and validation for one library. The pool owns running tasks,
/// and AnalysisCandidates ranks a snapshot without holding the main actor.
@MainActor @Observable
final class AnalysisSchedule {
    var analysisProblem: String?
    var mixedProblem: String?
    var puzzleProblem: String?
    var episodeProblem: String?
    private(set) var waitingForTables = Set<Exercise>()
    @ObservationIgnored private var clearedNewestAt: Int?

    func gamesChanged() { clearedNewestAt = nil }

    func remove(_ deleted: Set<String>) {
        waitingForTables = waitingForTables.filter { !deleted.contains($0.gameID ?? "") }
    }

    func retryTables() { waitingForTables.removeAll() }

    func failed(_ error: Error, during kind: AnalysisPool.Kind, ticket: AnalysisTicket) {
        if kind != .screen, case LabError.unavailable = error {
            waitingForTables.insert(.game(ticket.gameID, ticket.ply))
            return
        }
        switch kind {
        case .screen, .witness: analysisProblem = error.localizedDescription
        case .episode: episodeProblem = error.localizedDescription
        case .puzzle: puzzleProblem = error.localizedDescription
        case .mixed: mixedProblem = error.localizedDescription
        }
    }

    func canStart(_ kind: AnalysisPool.Kind, in library: Library) -> Bool {
        guard library.ready, library.busy == nil, analysisProblem == nil else { return false }
        if kind != .screen && (library.temporary || !canPrepare(in: library)) { return false }
        return switch kind {
        case .screen: true
        case .episode: episodeProblem == nil
        case .mixed: mixedProblem == nil
        case .puzzle: puzzleProblem == nil
        case .witness: library.practice.daily == nil
        }
    }

    func next(_ kind: AnalysisPool.Kind, in library: Library, engine: LocalEngine,
              now: Date, skipping: Set<String>) -> AnalysisTicket? {
        guard canStart(kind, in: library), let session = engine.backgroundSession else { return nil }
        return library.candidates(session: session, now: now).preparation(kind, skipping: skipping)
    }

    func validScreen(_ ticket: AnalysisTicket, _ engine: LocalEngine?, in library: Library) -> Bool {
        guard !Task.isCancelled, canStart(.screen, in: library),
              engine == nil || engine?.backgroundSession == ticket.engineSession,
              let job = library.analyses[ticket.gameID], job.state == .queued, job.generation == ticket.generation,
              let item = library.gamesByID[ticket.gameID] else { return false }
        if ticket.isDraft {
            guard job.analyzesBothSides, item.game.positions.indices.contains(ticket.ply) else { return false }
            if let sources = library.reviewSources[item.id],
               !job.canScreen(ticket.ply, in: item, protecting: sources),
               !job.canScreen(ticket.ply - 1, in: item, protecting: sources) { return false }
            let previous = library.drafts[item.id]
            return previous?.session != ticket.engineSession || previous?.attempted(ticket.ply) != true
        }
        return job.canScreen(ticket.ply, in: item, protecting: library.reviewSources[item.id])
    }

    private func canPrepare(in library: Library) -> Bool {
        library.practice.active == nil && !library.labBlocksBackgroundWork
    }

    // Issued checks revalidate their own ticket. A failure elsewhere in the same
    // queue pauses new work without discarding a valid result already in flight.
    private func preparationJob(_ ticket: AnalysisTicket, _ engine: LocalEngine?, in library: Library,
                                puzzle: Bool = false) -> GameAnalysis? {
        guard !Task.isCancelled, library.busy == nil, analysisProblem == nil, canPrepare(in: library),
              library.reportingGames.isEmpty, engine == nil || engine?.backgroundSession == ticket.engineSession,
              let job = library.analyses[ticket.gameID], job.generation == ticket.generation, job.state == .idle,
              !job.disputed(ticket.ply) else { return nil }
        if library.gameAnalysisActive {
            guard puzzle, let item = library.gamesByID[ticket.gameID], job.fullyChecked(in: item) else { return nil }
            // Only new queue work or a released answer can reopen the newest phase.
            let revision = library.queueRevision + library.practiceChangeNumber
            if clearedNewestAt != revision {
                guard AnalysisPhase.current(games: library.games, analyses: library.analyses, reporting: [],
                                            reviewSources: library.reviewSources) != .recent else { return nil }
                clearedNewestAt = revision
            }
        }
        return job
    }

    func validWitnessCheck(_ ticket: AnalysisTicket, _ engine: LocalEngine, in library: Library) -> Bool {
        guard canStart(.witness, in: library), let job = preparationJob(ticket, engine, in: library) else { return false }
        return job.needsWitnessCheck(at: ticket.ply) && !library.needsReviewSource(ticket.gameID, ply: ticket.ply)
    }

    func validPreparation(_ ticket: AnalysisTicket, _ engine: LocalEngine?, in library: Library, puzzle: Bool) -> Bool {
        guard let job = preparationJob(ticket, engine, in: library, puzzle: puzzle), job.results[ticket.ply] != nil,
              let item = library.gamesByID[ticket.gameID] else { return false }
        let key = Exercise.game(item.id, ticket.ply)
        return !waitingForTables.contains(key) &&
            (item.automaticPractice || library.practice.schedule[key]?.manual == true)
    }
}
