import Foundation

extension Library {
    /// Only an explicit play-out request may run Lab searches or start a session.
    package func startEndgameConversion(_ moments: [GameMoment], revision: Int, using engine: LocalEngine,
                                        settings: LabSettings) async throws -> Bool {
        let session = engine.interactiveSession
        return try await startEndgameConversion(moments, revision: revision, settings: settings) { line, source in
            if !line.board.needsTables {
                guard let session else { throw EngineProbe.Failure.disconnected }
                guard engine.interactiveSession == session else { throw LabError.changed }
            }
            let seed = try await engine.labSeed(line, source: source)
            guard line.board.needsTables || engine.interactiveSession == session else { throw LabError.changed }
            return seed
        }
    }

    func startEndgameConversion(_ moments: [GameMoment], revision: Int, settings: LabSettings,
                                verify: @MainActor (LabLine, LabSource) async throws -> LabExercise) async throws -> Bool {
        let tables = EndgameTables.shared.installationGeneration
        func check() throws {
            try Task.checkCancellation()
            finishPendingWrite()
            guard ready, busy == nil, pending == nil, changeNumber == revision, !practice.hasSavedSession,
                  lab.current == nil, !labBlocksOtherPractice,
                  tables == EndgameTables.shared.installationGeneration else { throw LabError.changed }
        }
        try check()
        let choices = try await practice.conversionChoices(moments, games: games, analyses: analyses, now: .now)
        try check()
        var exact = 0, estimates = 0
        var missingTables = false, disconnected = false
        var checked = Set<[Data]>()
        for moment in choices {
            try Task.checkCancellation()
            let small = moment.position.needsTables
            // The two budgets span all grades. A sound table win can still follow the estimates.
            if small && exact >= 24 { continue }
            if !small && (estimates >= 3 || disconnected) { continue }
            let candidate = try await moment.conversionLine(analyses: analyses)
            try check()
            // Different reversible histories can change a table result on the same board.
            guard let line = candidate, checked.insert(line.boards.suffix(line.clock + 1).map(\.referenceKey)).inserted
            else { continue }
            if small { exact += 1 } else { estimates += 1 }
            let source = LabSource.personal(moment.item.id, moment.ply)
            let seed: LabExercise
            do {
                seed = try await verify(line, source)
            } catch LabError.noGoal {
                try check()
                continue
            } catch LabError.unavailable where small {
                try check()
                missingTables = true
                continue
            } catch EngineProbe.Failure.disconnected where !small {
                try check()
                disconnected = true
                continue
            }
            try check()
            guard seed.goal == .win else { continue }
            guard seed.source == source, seed.line == line, seed.side == moment.item.side,
                  startLab(seed, selection: .chosen, settings: settings) else { throw LabError.changed }
            return true
        }
        try check()
        if disconnected { throw EngineProbe.Failure.disconnected }
        if missingTables { throw LabError.unavailable }
        return false
    }
}

private extension Practice {
    func conversionChoices(_ moments: [GameMoment], games: [LibraryGame], analyses: [String: GameAnalysis],
                           now: Date) async throws -> [GameMoment] {
        guard let first = moments.first else { return [] }
        let pool = MaterialPool(first.item)
        let review = ReportPractice(self, games: games, analyses: analyses, now: now)
        let prior = StudyAttempts(attempts)
        var reserved = Set(lab.cards.values.compactMap { $0.card.due > now ? $0.exercise.line.board.practiceKey : nil })
        for entry in lab.catalog?.entries ?? [] where entry.heldBack {
            reserved.insert(entry.seed.line.board.practiceKey)
        }
        var seen = Set<Exercise>()
        var exact = [Assessment.Grade: [GameMoment]](), estimated = [Assessment.Grade: [GameMoment]]()
        for link in moments {
            try Task.checkCancellation()
            guard let item = review.index[link.item.id], item.side == link.item.side,
                  item.game.raw == link.item.game.raw, MaterialPool(item) == pool else { throw LabError.changed }
            let ply = link.ply
            guard item.game.moves.indices.contains(ply), ply < 8192, seen.insert(link.id).inserted,
                  ConversionInsights.Result(item) != nil, item.game.played(inLast: nil, now: now),
                  item.game.phases.at(ply) == .end, let job = analyses[item.id], job.gameID == item.id,
                  let grade = job.grade(at: ply),
                  job.results[ply]?.assessment.playedLine.first == item.game.moves[ply].uci,
                  !insightDisputed(link.id), !droppedGameReview(link.id, in: review.index, analyses: analyses, prior: prior),
                  (lab.catalog?.deferred?[.personal(item.id, ply)] ?? .distantPast) <= now else { continue }
            let moment = GameMoment(item: item, ply: ply)
            let board = moment.position
            guard moment.ours, board.labEnding, board.legalMoves.count > 1,
                  !reserved.contains(board.practiceKey), review.available(moment) else { continue }
            if board.smallEnding {
                // A fresh table probe can establish the win even without a saved table observation.
                exact[grade, default: []].append(moment)
            } else if !board.needsTables, job.hasEnding(at: ply) ||
                        ConversionBalance.decision(in: item, analysis: job, ply: ply, verified: false).before == .winning {
                estimated[grade, default: []].append(moment)
            }
        }
        return exact[.miss, default: []].shuffled()
            + estimated[.miss, default: []].shuffled()
            + estimated[.sound, default: []].shuffled()
            + exact[.sound, default: []].shuffled()
    }
}

private extension GameMoment {
    func conversionLine(analyses: [String: GameAnalysis]) async throws -> LabLine? {
        let game = item.game
        if !position.needsTables, let job = analyses[item.id], job.hasEnding(at: ply) {
            let verified = await EndgameTables.shared.comparison(item: item, job: job, index: ply) != nil
            try Task.checkCancellation()
            guard ConversionBalance.decision(in: item, analysis: job, ply: ply, verified: verified).before == .winning
            else { return nil }
        }
        guard let line = try? LabLine(start: game.positions[0], moves: Array(game.moves.prefix(ply))),
              line.board == position, line.ended == nil, line.clock <= ply,
              position.smallEnding || line.supportsEstimate else { return nil }
        return line
    }
}
