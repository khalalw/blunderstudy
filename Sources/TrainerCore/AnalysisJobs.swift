import Foundation

/// Jobs read live state again after engine work. Library owns reservations,
/// publication and the revision checked by each checkpoint.
@MainActor
struct AnalysisJobs {
    let library: Library

    func analyze(_ ticket: AnalysisTicket, using engine: LocalEngine) async {
        guard engine.backgroundSession == ticket.engineSession, let item = library.gamesByID[ticket.gameID],
              let name = engine.name else { return }
        guard library.validScreen(ticket, engine) else { return }
        if ticket.isDraft {
            await draft(ticket, item: item, engine: engine)
            return
        }
        if item.game.positions[ticket.ply].turn != item.side {
            await verifyReply(ticket, item: item, engine: engine, name: name)
            return
        }
        let worker = library.temporary ? nil : engine.remoteName(for: item)
        await analyze(ticket, engineName: worker ?? name, engine: engine, remote: worker != nil) { decision in
            let result = try await engine.evaluateInBackground(decision, completedGame: worker == nil ? nil : item) {
                library.validScreen(ticket, engine)
            }
            guard engine.backgroundSession == ticket.engineSession,
                  worker == nil || engine.remoteName(for: item) == worker else { throw CancellationError() }
            return result
        }
    }

    private func draft(_ ticket: AnalysisTicket, item: LibraryGame, engine: LocalEngine) async {
        let score: Double?
        do {
            score = try await engine.draftScore(item, board: ticket.ply, priority: .routine)
        } catch is CancellationError {
            return
        } catch {
            // An unavailable estimate leaves a gap. Full verification still runs.
            score = nil
        }
        guard library.validScreen(ticket, engine) else { return }
        if library.drafts[item.id]?.session != ticket.engineSession {
            library.drafts[item.id] = BackgroundDraft(generation: ticket.generation, session: ticket.engineSession)
        }
        if let score {
            library.drafts[item.id]?.scores[ticket.ply] = score
        } else {
            library.drafts[item.id]?.unavailable.insert(ticket.ply)
        }
    }

    private func verifyReply(_ ticket: AnalysisTicket, item: LibraryGame, engine: LocalEngine, name: String) async {
        do {
            let result = try await engine.reportMove(item, ply: ticket.ply, priority: .routine)
            try await library.checkpoint {
                guard library.validScreen(ticket, engine), var job = library.analyses[item.id] else { return [] }
                let review = ReviewedMove(assessment: result, engine: name, checked: .now)
                try job.recordReply(review, at: ticket.ply, in: item, screening: true)
                return [job]
            }
        } catch is CancellationError {
            return
        } catch {
            guard library.validScreen(ticket, engine) else { return }
            library.analysisFailed(error, during: .screen, ticket: ticket)
        }
    }

    func analyze(_ ticket: AnalysisTicket, engineName: String, engine: LocalEngine?,
                 remote: Bool, evaluate: (Decision) async throws -> Assessment) async {
        guard library.validScreen(ticket, engine),
              let item = library.gamesByID[ticket.gameID],
              let decision = Decision(.game(item.id, ticket.ply), library: [item]) else { return }
        do {
            let result: Assessment
            do {
                result = try await evaluate(decision)
            } catch EngineProbe.Failure.timedOut where !remote {
                // Retry one interrupted unit, never a superseded job.
                try await Task.sleep(for: .seconds(1))
                guard library.validScreen(ticket, engine) else { return }
                result = try await evaluate(decision)
            }
            try Task.checkCancellation()
            let committed = try await library.checkpoint {
                guard library.validScreen(ticket, engine), var job = library.analyses[item.id] else { return [] }
                let source = remote && result.requiresMissConfirmation ? engineName + " · verified locally" : engineName
                let review = ReviewedMove(assessment: result, engine: source, checked: .now)
                try job.record(review, at: ticket.ply, in: item, screening: true)
                return [job]
            }
            if remote, committed { engine?.acceptedRemoteMove() }
        } catch is CancellationError {
            // A suspended unit stays pending. The next task starts from its last committed move.
        } catch {
            guard library.validScreen(ticket, engine) else { return }
            if remote {
                engine?.workerFailed(error)
                return
            }
            library.analysisFailed(error, during: .screen, ticket: ticket)
        }
    }

    /// Reuse the local Standard report path, including for old remote results.
    /// Cancellations leave the original pending. A finished attempt is final.
    func recheckWitness(_ ticket: AnalysisTicket, using engine: LocalEngine) async {
        guard library.validWitnessCheck(ticket, engine), let name = engine.name,
              let item = library.gamesByID[ticket.gameID] else { return }
        let ply = ticket.ply
        do {
            let result = try await engine.reportMove(item, ply: ply, priority: .routine)
            try await library.checkpoint {
                guard library.validWitnessCheck(ticket, engine), var job = library.analyses[item.id] else { return [] }
                let review = ReviewedMove(assessment: result, engine: name, checked: .now)
                try job.finishWitnessCheck(at: ply, with: review, in: item)
                return [job]
            }
        } catch is CancellationError {
            return
        } catch {
            // Keep the original evidence if the engine returned no valid result.
            await library.checkpoint {
                guard library.validWitnessCheck(ticket, engine), var job = library.analyses[item.id] else { return [] }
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
            library.analysisFailed(error, during: .episode, ticket: ticket)
        }
    }

    func preparePuzzle(_ ticket: AnalysisTicket, using engine: LocalEngine) async {
        guard library.validPreparation(ticket, engine),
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
                guard library.validPreparation(ticket, engine), var job = library.analyses[item.id] else { return [] }
                try apply(&job)
                return [job]
            }
        } catch is CancellationError {
            // Uncommitted work remains pending.
        } catch {
            guard library.validPreparation(ticket, engine) else { return }
            library.analysisFailed(error, during: .puzzle, ticket: ticket)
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
            library.analysisFailed(error, during: .mixed, ticket: ticket)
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

    func buildReport(for item: LibraryGame, using engine: LocalEngine, name: String, epoch: UUID,
                     ownsReservation: () -> Bool, onVerifying: () -> Void, draft: ((Int, Double) -> Void)?) async throws {
        var generation = library.analyses[item.id]?.generation
        func checkCurrent() throws {
            try Task.checkCancellation()
            guard engine.backgroundSession == epoch, ownsReservation(),
                  library.gamesByID[item.id]?.imported == item.imported, library.analyses[item.id]?.generation == generation
            else { throw CancellationError() }
        }

        let missing = GameReport(item: item, analysis: library.analyses[item.id]).missing
        var scores = [Int: Double]()
        if let draft {
            do {
                try await reportPass(DraftPass.boards(for: missing), limit: engine.workerCount) { index in
                    try await engine.draftScore(item, board: index)
                } commit: { index, score in
                    try checkCurrent()
                    scores[index] = score
                    draft(index, score)
                }
            } catch EngineProbe.Failure.invalidResponse {
                // The preview is optional. Continue with the full comparisons.
            } catch EngineProbe.Failure.timedOut {}
        }
        try checkCurrent()
        onVerifying()
        try checkCurrent()
        try await reportPass(DraftPass.order(missing, scores: scores), limit: engine.workerCount) { ply in
            try await engine.reportMove(item, ply: ply)
        } commit: { ply, result in
            let committed = try await library.checkpoint {
                try checkCurrent()
                var job = library.analyses[item.id] ?? GameAnalysis(item)
                guard !job.disputed(ply), job.reportMove(at: ply)?.assessment.scores == nil else { throw CancellationError() }
                let review = ReviewedMove(assessment: result, engine: name, checked: .now)
                if item.game.positions[ply].turn == item.side {
                    guard job.results[ply] == nil || !library.practice.needsReviewSource(item.id, ply: ply) else {
                        throw CancellationError()
                    }
                    try job.record(review, at: ply, in: item)
                } else {
                    try job.recordReply(review, at: ply, in: item)
                }
                generation = job.generation
                return [job]
            }
            try Task.checkCancellation()
            guard committed, library.analyses[item.id]?.reportMove(at: ply)?.assessment.scores != nil else {
                throw StorageError("Couldn’t save the report. Retry to continue from the last saved move.")
            }
            try checkCurrent()
        }
    }

    /// A sliding window bounds queued work even for very long games. Results
    /// can finish out of order, but always belong to their original ply.
    private func reportPass<Value: Sendable>(_ missing: [Int], limit: Int,
        search: @escaping @Sendable (Int) async throws -> Value, commit: (Int, Value) async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: (Int, Value).self) { group in
            var pending = missing.makeIterator()
            for _ in 0..<min(limit, missing.count) {
                if let ply = pending.next() { group.addTask { (ply, try await search(ply)) } }
            }
            while let (ply, value) = try await group.next() {
                try await commit(ply, value)
                try Task.checkCancellation()
                if let next = pending.next() { group.addTask { (next, try await search(next)) } }
            }
        }
    }

    func checkMove(_ ply: Int, in item: LibraryGame, using engine: LocalEngine) async throws {
        guard let name = engine.name, let session = engine.interactiveSession,
              let current = library.gamesByID[item.id], current.imported == item.imported,
              current.game.moves.indices.contains(ply) else { throw EngineProbe.Failure.invalidRequest }
        let generation = library.analyses[item.id]?.generation
        let previous = library.analyses[item.id]?.reportMove(at: ply)
        let result: Assessment
        if let decision = Decision(.game(item.id, ply), library: [current]) {
            // Only explicit rechecks of player moves get the extra material defense comparison.
            result = try await engine.review(decision, recheck: previous?.assessment.scores != nil)
        } else {
            result = try await engine.checkReply(current.game, ply: ply)
        }
        try Task.checkCancellation()
        let committed = try await library.checkpoint {
            guard engine.interactiveSession == session, library.gamesByID[item.id]?.imported == item.imported,
                  library.analyses[item.id]?.generation == generation,
                  library.analyses[item.id]?.reportMove(at: ply)?.checked == previous?.checked
            else { throw CancellationError() }
            var job = library.analyses[item.id] ?? GameAnalysis(item)
            let review = ReviewedMove(assessment: result, engine: name, checked: .now)
            if current.game.positions[ply].turn == current.side {
                guard previous == nil || !library.practice.needsReviewSource(item.id, ply: ply) else {
                    throw CancellationError()
                }
                try job.record(review, at: ply, in: current)
            } else {
                try job.recordReply(review, at: ply, in: current)
            }
            return [job]
        }
        try Task.checkCancellation()
        guard committed else { throw SyncFailure.storage }
    }
}
