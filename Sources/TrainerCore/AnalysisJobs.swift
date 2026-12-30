import Foundation

/// Jobs read live state again after engine work. Library owns reservations,
/// publication and the revision checked by each checkpoint.
@MainActor
struct AnalysisJobs {
    let library: Library

    // Attaching a file to a synced game can add a LocalOnly tag without
    // changing its ID, import time or analysis generation.
    private func sameSource(_ item: LibraryGame) -> Bool {
        guard let current = library.gamesByID[item.id] else { return false }
        return current.imported == item.imported && current.side == item.side && current.game.raw == item.game.raw
    }

    func analyze(_ ticket: AnalysisTicket, using engine: LocalEngine, remote: Bool,
                 onConfirmation: @escaping @MainActor @Sendable () -> Void = {}) async {
        guard library.validScreen(ticket, engine), let item = library.gamesByID[ticket.gameID],
              !remote || (!library.temporary && engine.remoteName(for: item) != nil) else { return }
        if ticket.isDraft {
            await draft(ticket, item: item, engine: engine, remote: remote)
            return
        }
        await verify(ticket, in: item, engine: engine, remote: remote) {
            try await engine.reviewMove(item, ply: ticket.ply, kind: .screen, remote: remote,
                                        onConfirmation: onConfirmation) {
                library.validScreen(ticket, engine) && (!remote || sameSource(item))
            }
        }
    }

    private func draft(_ ticket: AnalysisTicket, item: LibraryGame, engine: LocalEngine, remote: Bool) async {
        let score: Double?
        do {
            score = try await engine.draftScore(item, board: ticket.ply, priority: .routine, remote: remote) {
                library.validScreen(ticket, engine) && (!remote || sameSource(item))
            }
        } catch is CancellationError {
            return
        } catch {
            if remote {
                if library.validScreen(ticket, engine) { engine.workerFailed(error) }
                return
            }
            // An unavailable estimate leaves a gap. Full verification still runs.
            score = nil
        }
        guard library.validScreen(ticket, engine), !remote || sameSource(item) else { return }
        if library.drafts[item.id]?.session != ticket.engineSession {
            library.drafts[item.id] = BackgroundDraft(generation: ticket.generation, session: ticket.engineSession)
        }
        if let score {
            library.drafts[item.id]?.scores[ticket.ply] = score
        } else {
            library.drafts[item.id]?.unavailable.insert(ticket.ply)
        }
    }

    func analyze(_ ticket: AnalysisTicket, engineName: String, engine: LocalEngine?,
                 remote: Bool, evaluate: (Decision) async throws -> Assessment) async {
        guard library.validScreen(ticket, engine),
              let item = library.gamesByID[ticket.gameID],
              let decision = Decision(.game(item.id, ticket.ply), library: [item]) else { return }
        await verify(ticket, in: item, engine: engine, remote: remote) {
            ReviewedMove(assessment: try await evaluate(decision), engine: engineName, checked: .now)
        }
    }

    private func verify(_ ticket: AnalysisTicket, in item: LibraryGame, engine: LocalEngine?,
                        remote: Bool, evaluate: () async throws -> ReviewedMove) async {
        do {
            let review: ReviewedMove
            do {
                review = try await evaluate()
            } catch EngineProbe.Failure.timedOut where !remote {
                // Retry one interrupted unit, never a superseded job.
                try await Task.sleep(for: .seconds(1))
                guard library.validScreen(ticket, engine) else { return }
                review = try await evaluate()
            }
            try Task.checkCancellation()
            let committed = try await library.checkpoint {
                guard library.validScreen(ticket, engine), !remote || sameSource(item),
                      var job = library.analyses[item.id] else { return [] }
                if item.game.positions[ticket.ply].turn == item.side {
                    try job.record(review, at: ticket.ply, in: item, screening: true)
                } else {
                    try job.recordReply(review, at: ticket.ply, in: item, screening: true)
                }
                return [job]
            }
            if remote, committed, engine?.backgroundSession == ticket.engineSession { engine?.acceptedRemoteMove() }
        } catch is CancellationError {
            // A suspended unit stays pending. The next task starts from its last committed move.
        } catch {
            guard library.validScreen(ticket, engine), !remote || sameSource(item) else { return }
            if remote, engine?.workerFailed(error) == true { return }
            library.analysisSchedule.failed(error, during: .screen, ticket: ticket)
        }
    }

    func recheckWitness(_ ticket: AnalysisTicket, using engine: LocalEngine, remote: Bool = false) async {
        guard library.validWitnessCheck(ticket, engine),
              let item = library.gamesByID[ticket.gameID] else { return }
        let ply = ticket.ply
        do {
            let review = try await engine.reviewMove(item, ply: ply, kind: .witness, remote: remote) {
                library.validWitnessCheck(ticket, engine) && (!remote || sameSource(item))
            }
            let committed = try await library.checkpoint {
                guard library.validWitnessCheck(ticket, engine), !remote || sameSource(item),
                      var job = library.analyses[item.id] else { return [] }
                try job.finishWitnessCheck(at: ply, with: review, in: item)
                return [job]
            }
            if remote, committed, engine.backgroundSession == ticket.engineSession { engine.acceptedRemoteMove() }
        } catch is CancellationError {
            return
        } catch {
            guard library.validWitnessCheck(ticket, engine), !remote || sameSource(item) else { return }
            if remote, engine.workerFailed(error) { return }
            // Only a failed local check can mark a historical line unavailable.
            await library.checkpoint {
                guard library.validWitnessCheck(ticket, engine), !remote || sameSource(item),
                      var job = library.analyses[item.id] else { return [] }
                job.markWitnessCheckFailed(at: ply)
                return [job]
            }
        }
    }

    func prepareEpisode(_ ticket: AnalysisTicket, using engine: LocalEngine) async {
        guard library.validPreparation(ticket, engine),
              let item = library.gamesByID[ticket.gameID],
              let source = library.analyses[item.id]?.results[ticket.ply] else { return }
        let game = item.game, ply = ticket.ply
        do {
            let prefix = try LabLine(start: game.positions[0], moves: Array(game.moves.prefix(ply)))
            let check = try await engine.checkEpisode(source, prefix: prefix, played: game.moves[ply],
                reply: game.moves.indices.contains(ply + 1) ? game.moves[ply + 1] : nil, gameID: item.id)
            try Task.checkCancellation()
            try await library.checkpoint {
                guard library.validPreparation(ticket, engine),
                      var job = library.analyses[item.id], job.generation == ticket.generation else { return [] }
                try job.recordEpisode(check, at: ply, in: item)
                return [job]
            }
        } catch is CancellationError {
            // Uncommitted work remains pending.
        } catch {
            guard library.validPreparation(ticket, engine) else { return }
            library.analysisSchedule.failed(error, during: .episode, ticket: ticket)
        }
    }

    func preparePuzzle(_ ticket: AnalysisTicket, using engine: LocalEngine) async {
        guard library.validPreparation(ticket, engine, puzzle: true),
              let item = library.gamesByID[ticket.gameID],
              let solution = library.analyses[item.id]?.results[ticket.ply]?.assessment,
              let plan = PuzzlePlan(root: item.game.positions[ticket.ply], solution: solution) else { return }
        do {
            let line = try LabLine(start: item.game.positions[0], moves: Array(item.game.moves.prefix(ticket.ply)))
            let apply: (inout GameAnalysis) throws -> Void
            if let check = library.analyses[item.id]?.puzzleChecks?[ticket.ply] {
                guard check.accepted, library.analyses[item.id]?.puzzleFollowUps?[ticket.ply] == nil else { return }
                let steps = try await engine.puzzleFollowUps(line, base: plan, solution: solution)
                apply = { try $0.recordFollowUps(steps, at: ticket.ply, in: item) }
            } else {
                let result = try await engine.verifyPuzzle(line, plan: plan)
                apply = { try $0.recordPuzzle(result, at: ticket.ply, in: item) }
            }
            try await library.checkpoint {
                guard library.validPreparation(ticket, engine, puzzle: true), var job = library.analyses[item.id] else { return [] }
                try apply(&job)
                return [job]
            }
        } catch is CancellationError {
            // Uncommitted work remains pending.
        } catch {
            guard library.validPreparation(ticket, engine, puzzle: true) else { return }
            library.analysisSchedule.failed(error, during: .puzzle, ticket: ticket)
        }
    }

    func prepareMixed(_ ticket: AnalysisTicket, using engine: LocalEngine) async {
        guard let name = engine.name, library.validPreparation(ticket, engine) else { return }
        await prepareMixed(ticket, name: name, engine: engine) { prefix in
            let result = try await engine.detectMixed(prefix)
            guard engine.backgroundSession == ticket.engineSession else { throw CancellationError() }
            return result
        }
    }

    func prepareMixed(_ ticket: AnalysisTicket, name: String, engine: LocalEngine?,
                      detect: (LabLine) async throws -> MixedProof?) async {
        guard library.validPreparation(ticket, engine), let item = library.gamesByID[ticket.gameID],
              let job = library.analyses[item.id], job.generation == ticket.generation,
              let source = job.results[ticket.ply] else { return }
        do {
            let line = try LabLine(start: item.game.positions[0], moves: Array(item.game.moves.prefix(ticket.ply)))
            var proof = try await detect(line)
            try Task.checkCancellation()
            try await library.checkpoint {
                guard library.validPreparation(ticket, engine),
                      var current = library.analyses[item.id], current.generation == ticket.generation else { return [] }
                // Only after discovery may the original move or report enter the sample.
                // A second verified answer in the report vetoes a single-answer drill.
                let saved = source.assessment
                if let candidate = proof, candidate.uniqueness != nil, !candidate.exact, saved.stable, saved.witness != nil,
                   saved.best != candidate.best ||
                    (saved.grade == .sound && item.game.moves[ticket.ply].uci != candidate.best) {
                    proof = nil
                }
                // A broad training tolerance never rewrites the original game's grade.
                let original = proof?.exact == true ? proof?.match(item.game.moves[ticket.ply])?.grade
                    : (saved.stable ? saved.grade : nil)
                let review = MixedReview(proof: proof, original: proof == nil ? nil : original,
                                         engine: name, checked: .now)
                try current.recordMixed(review, at: ticket.ply, in: item)
                return [current]
            }
        } catch is CancellationError {
            // Uncommitted work remains pending.
        } catch {
            guard library.validPreparation(ticket, engine) else { return }
            library.analysisSchedule.failed(error, during: .mixed, ticket: ticket)
        }
    }

    func checkMoment(_ exercise: Exercise, using engine: LocalEngine) async throws -> MomentStudy {
        guard library.ready, library.busy == nil, case let .game(id, ply) = exercise,
              let item = library.gamesByID[id],
              let decision = Decision(exercise, library: [item]), !library.isDisputed(exercise) else { throw CancellationError() }
        if let saved = library.analyses[id]?.moment(at: ply) { return saved }
        let start = library.analyses[id]?.generation
        let study = try await engine.studyMoment(decision.replayLine())
        try Task.checkCancellation()
        let committed = try await library.checkpoint {
            guard library.busy == nil, library.analyses[id]?.generation == start, let current = library.gamesByID[id],
                  current.imported == item.imported, current.game.raw == item.game.raw else { throw CancellationError() }
            var job = library.analyses[id] ?? GameAnalysis(item)
            try job.recordMoment(study, decision: decision)
            return [job]
        }
        try Task.checkCancellation()
        guard committed else { throw SyncFailure.storage }
        guard library.analyses[id]?.moment(at: ply) != nil else { throw CancellationError() }
        return study
    }

    func buildReport(for item: LibraryGame, using engine: LocalEngine,
                     ownsReservation: @escaping @MainActor @Sendable () -> Bool,
                     onVerifying: () -> Void, draft: ((Int, Double) -> Void)?) async throws {
        var generation = library.analyses[item.id]?.generation
        var publishing: UUID?
        let session = engine.interactiveSession
        let settings = engine.automatic
        let localCount = engine.workerCount
        @MainActor func current() -> Bool {
            !Task.isCancelled && session == engine.interactiveSession && settings == engine.automatic &&
                localCount == engine.workerCount && ownsReservation() && sameSource(item) &&
                (library.analyses[item.id]?.generation == generation ||
                 (publishing != nil && library.analyses[item.id]?.generation == publishing))
        }

        var scores = [Int: Double]()
        var verifying = false
        // Changing worker routes replaces both pools. Drain the old window and
        // start from the remaining gaps, retaining ownership of this report.
        while current(), let epoch = engine.backgroundSession {
            let missing = GameReport(item: item, analysis: library.analyses[item.id]).missing
            let remote = !library.temporary && engine.remoteName(for: item) != nil
            @MainActor func valid() -> Bool { current() && engine.backgroundSession == epoch }
            do {
                if let draft, !verifying {
                    do {
                        let boards = DraftPass.boards(for: missing).filter { scores[$0] == nil }
                        try await reportPass(boards, engine: engine, remote: remote, current: valid) { index, useWorker in
                            try await engine.draftScore(item, board: index, remote: useWorker, current: valid)
                        } commit: { index, score, _ in
                            scores[index] = score
                            draft(index, score)
                        }
                    } catch EngineProbe.Failure.invalidResponse {
                        // The preview is optional. Continue with the full comparisons.
                    } catch EngineProbe.Failure.timedOut {}
                }
                guard valid() else { throw CancellationError() }
                if !verifying {
                    verifying = true
                    onVerifying()
                }
                guard valid() else { throw CancellationError() }
                let ordered = DraftPass.order(missing, scores: scores)
                try await reportPass(ordered, engine: engine, remote: remote, confirming: true, current: valid) { ply, useWorker in
                    try await engine.reviewMove(item, ply: ply, kind: .report, remote: useWorker, current: valid)
                } commit: { ply, review, useWorker in
                    let committed = try await library.checkpoint {
                        guard valid() else { throw CancellationError() }
                        var job = library.analyses[item.id] ?? GameAnalysis(item)
                        guard !job.disputed(ply), job.reportMove(at: ply)?.assessment.scores == nil else { throw CancellationError() }
                        if item.game.positions[ply].turn == item.side {
                            guard job.results[ply] == nil || !library.needsReviewSource(item.id, ply: ply) else {
                                throw CancellationError()
                            }
                            try job.record(review, at: ply, in: item)
                        } else {
                            try job.recordReply(review, at: ply, in: item)
                        }
                        publishing = job.generation
                        return [job]
                    }
                    try Task.checkCancellation()
                    guard committed, library.analyses[item.id]?.reportMove(at: ply)?.assessment.scores != nil else {
                        throw StorageError("Couldn’t save the report. Retry to continue from the last saved move.")
                    }
                    generation = publishing
                    publishing = nil
                    if useWorker, engine.backgroundSession == epoch { engine.acceptedRemoteMove() }
                }
                guard valid() else { throw CancellationError() }
                return
            } catch {
                guard current(), engine.backgroundSession != epoch else { throw error }
            }
        }
        throw CancellationError()
    }

    /// Each route refills its own bounded window as results arrive.
    private func reportPass<Value: Sendable>(_ missing: [Int], engine: LocalEngine, remote: Bool,
        confirming: Bool = false, current: @escaping @MainActor @Sendable () -> Bool,
        search: @escaping @MainActor @Sendable (Int, Bool) async throws -> Value,
        commit: (Int, Value, Bool) async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: (Int, Value, Bool).self) { group in
            var pending = missing.makeIterator()
            @MainActor func perform(_ ply: Int, _ useWorker: Bool) async throws -> (Int, Value, Bool) {
                guard current() else { throw CancellationError() }
                do {
                    return (ply, try await search(ply, useWorker), useWorker)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard useWorker, current(), engine.workerFailed(error) else { throw error }
                    throw CancellationError()
                }
            }
            // Short reports should start immediately when one pool is busy.
            // Larger requests get the next free slots ahead of routine work.
            let privateLimit = remote ? engine.remoteCapacity : 0
            let free = min(privateLimit, engine.remoteAvailable)
            // A miss releases its private process before local confirmation.
            // Keep at most one additional window ready behind those requests.
            let reserve = confirming ? privateLimit : 0
            let routes = Array(repeating: true, count: free)
                + Array(repeating: false, count: engine.localCapacity)
                + Array(repeating: true, count: privateLimit - free + reserve)
            for useWorker in routes {
                guard let ply = pending.next() else { break }
                group.addTask { try await perform(ply, useWorker) }
            }
            while let (ply, value, useWorker) = try await group.next() {
                guard current() else { throw CancellationError() }
                try await commit(ply, value, useWorker)
                guard current() else { throw CancellationError() }
                if let next = pending.next() { group.addTask { try await perform(next, useWorker) } }
            }
        }
    }

    func checkMove(_ ply: Int, in item: LibraryGame, using engine: LocalEngine,
                   ownsReservation: @escaping @MainActor @Sendable () -> Bool) async throws {
        guard let session = engine.interactiveSession, item.game.moves.indices.contains(ply) else {
            throw EngineProbe.Failure.invalidRequest
        }
        let generation = library.analyses[item.id]?.generation
        let previous = library.analyses[item.id]?.reportMove(at: ply)
        let kind = LocalEngine.GameReview.manual(recheck: previous?.assessment.scores != nil)
        @MainActor func current() -> Bool {
            !Task.isCancelled && ownsReservation() && engine.interactiveSession == session &&
                sameSource(item) && library.analyses[item.id]?.generation == generation &&
                library.analyses[item.id]?.reportMove(at: ply)?.checked == previous?.checked
        }
        var allowRemote = !library.temporary
        while current(), let epoch = engine.backgroundSession {
            let remote = allowRemote && engine.remoteAvailable > 0 && engine.remoteName(for: item) != nil
            let review: ReviewedMove
            do {
                review = try await engine.reviewMove(item, ply: ply, kind: kind, remote: remote, current: current)
            } catch {
                guard current() else { throw CancellationError() }
                if engine.backgroundSession != epoch { continue }
                guard remote else { throw error }
                // A hold can cancel the pool's task while the caller is
                // still waiting. Finish on the Mac even if the hold lifts.
                if error is CancellationError { allowRemote = false }
                else if !engine.workerFailed(error) { throw error }
                continue
            }
            let committed = try await library.checkpoint {
                guard current() else { throw CancellationError() }
                guard engine.backgroundSession == epoch else { return [] }
                var job = library.analyses[item.id] ?? GameAnalysis(item)
                if item.game.positions[ply].turn == item.side {
                    guard previous == nil || !library.needsReviewSource(item.id, ply: ply) else {
                        throw CancellationError()
                    }
                    try job.record(review, at: ply, in: item)
                } else {
                    try job.recordReply(review, at: ply, in: item)
                }
                return [job]
            }
            try Task.checkCancellation()
            if !committed, current(), engine.backgroundSession != epoch { continue }
            guard committed else { throw SyncFailure.storage }
            if remote, engine.backgroundSession == epoch { engine.acceptedRemoteMove() }
            return
        }
        throw CancellationError()
    }
}
