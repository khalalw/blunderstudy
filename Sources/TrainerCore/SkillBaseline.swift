import Foundation

/// Freeze membership once, before later syncs or reanalysis change the available
/// games. A position can teach several skills. They can share the same snapshot.
struct SkillBaseline: Codable, Sendable, Equatable {
    static let method = 1
    // Personal tactics changed from geometry to a demonstrated gain in method 2.
    static let personalMethod = 2
    // Only the three phase labels need new anchors when switching to replay history.
    static let phaseMethod = 3
    static let materialTactics: Set<DecisionContext> = [.skill(.fork), .skill(.pin), .skill(.skewer)]

    enum Source: Codable, Sendable, Equatable {
        case personal(Exercise, UUID)
        case unfamiliar(UUID)

        var unfamiliar: Bool {
            if case .unfamiliar = self { return true }
            return false
        }
    }

    let pool: MaterialPool
    let skills: Set<DecisionContext>
    let source: Source
    let feedback: Date
    let policy: Int
    let detector: Int
    let rules: Int
    let engine: String
    let profile: AnalysisProfile?
    let budgets: [Int]?
    var games: Set<String>
    // A reference feedback record may have survived a crash before this save.
    // Never reconstruct coverage from analyses that may have changed since.
    var analyzed: Set<String>?

    static func eligible(_ item: LibraryGame, at date: Date) -> Bool {
        guard item.imported <= date, let received = item.game.sync?.received, received <= date,
              let end = item.game.finishedAt, end <= date, end >= date.addingTimeInterval(-90 * 86400)
        else { return false }
        return item.transferEligible
    }
}

extension Practice {
    private mutating func register(_ skills: Set<DecisionContext>, method: Int, source: SkillBaseline.Source,
                                   at date: Date, pool: MaterialPool, games: [LibraryGame],
                                   analyses: [String: GameAnalysis], engine: String,
                                   profile: AnalysisProfile?, budgets: [Int]?, recovered: Bool = false) {
        var pending = Dictionary(grouping: skills) { skill in
            if source.unfamiliar { return method }
            if method == SkillBaseline.phaseMethod && skill.isPhase { return SkillBaseline.phaseMethod }
            if SkillBaseline.materialTactics.contains(skill) { return SkillBaseline.personalMethod }
            return SkillBaseline.method
        }.mapValues(Set.init)
        for prior in skillBaselines ?? [] where prior.pool == pool &&
            prior.detector == MaterialReview.version && prior.rules == ReviewedMove.rulesVersion &&
            prior.source.unfamiliar == source.unfamiliar && (!source.unfamiliar || prior.feedback <= date) {
            pending[prior.policy]?.subtract(prior.skills)
        }
        guard pending.values.contains(where: { !$0.isEmpty }) else { return }
        let eligible = games.filter { MaterialPool($0) == pool && SkillBaseline.eligible($0, at: date) }
        guard !eligible.isEmpty else { return }
        let complete: Set<String>? = recovered ? nil : Set(eligible.compactMap { item in
            guard let job = analyses[item.id], !job.results.isEmpty, item.playerPlies.allSatisfy({ ply in
                guard let row = job.results[ply] else { return false }
                return !row.stale && row.checked <= date
            }) else { return nil }
            return item.id
        })
        if skillBaselines == nil { skillBaselines = [] }
        if source.unfamiliar {
            // Each unfamiliar visit targets one skill. Its write can arrive
            // after a later display of that skill, even on a different launch.
            skillBaselines?.removeAll {
                $0.pool == pool && $0.policy == method && $0.detector == MaterialReview.version &&
                $0.rules == ReviewedMove.rulesVersion && $0.source.unfamiliar && $0.skills == skills && $0.feedback > date
            }
        }
        let ids = Set(eligible.map(\.id))
        for (policy, group) in pending.sorted(by: { $0.key < $1.key }) where !group.isEmpty {
            skillBaselines?.append(SkillBaseline(pool: pool, skills: group, source: source, feedback: date,
                policy: policy, detector: MaterialReview.version, rules: ReviewedMove.rulesVersion,
                engine: engine, profile: profile, budgets: budgets, games: ids, analyzed: complete))
        }
    }

    /// Called only from a visible, graded first answer. An earlier display of
    /// "Checking…" is not the instant at which the player learned the result.
    mutating func sawSkillFeedback(_ id: UUID, games: [LibraryGame], analyses: [String: GameAnalysis],
                                   now: Date = .now) {
        guard let i = currentObservation, let record = measurements?.records[i],
              let method = record.skillMethod, (SkillBaseline.method...SkillBaseline.phaseMethod).contains(method),
              record.detector == MaterialReview.version,
              record.rules == ReviewedMove.rulesVersion, record.gradedFeedback == nil,
              record.answer == id, record.has(.displayed), record.has(.committed),
              !record.events.prefix(while: { $0.kind != .committed }).contains(where: { $0.kind == .solution }),
              !record.guided, !record.retry, !record.has(.hint), !record.has(.retry),
              case .exercise(let exercise) = record.origin, case let .game(gameID, ply) = exercise,
              let item = games.first(where: { $0.id == gameID }), record.pool == MaterialPool(item),
              let job = analyses[gameID], !job.disputed(ply), let row = job.results[ply],
              row.checked <= now, !row.stale, row.assessment.stable, row.assessment.grade != nil,
              !pairDisputed(exercise), !mixedDisputed(exercise)
        else { return }

        let result: Assessment?
        if let attempt = answer, attempt.id == id, attempt.exercise == exercise, attempt.hint == nil,
           attempt.pair?.guided != true, attempt.submitted <= now {
            result = attempt.assessment
        } else if active?.thinking?.answer == id, let thought = thoughts.last, thought.id == id,
                  thought.exercise == exercise, thought.submitted <= now {
            result = thought.checks[0]
        } else { return }
        guard result?.stable == true, result?.grade != nil else { return }

        let evidence = SkillReport.examples(item: item, ply: ply, analyses: analyses,
                                            legacyPhase: method != SkillBaseline.phaseMethod)
        var skills = Set<DecisionContext>()
        for (skill, example) in evidence where example.grade != nil && (example.option == nil || example.engineChoice) {
            skills.insert(.skill(skill))
        }
        // A turn selected before the new proof rule can still teach its other skills.
        if method == SkillBaseline.method { skills.subtract(SkillBaseline.materialTactics) }
        if let attack = row.assessment.material, attack.resolved, attack.example != nil {
            skills.insert(.material)
        }
        if let review = job.mixed?[ply], let proof = review.qualified, review.original != nil,
           answer?.mixed?.proof == proof {
            skills.insert(.sampled(proof.kind))
        }
        skills = skills.filter { !contested($0, at: exercise) }
        measurements?.records[i].gradedFeedback = now
        measurements?.records[i].skills = skills
        guard item.transferEligible, item.imported <= now, let end = item.game.finishedAt, end <= now else { return }
        register(skills, method: method, source: .personal(exercise, id), at: now, pool: MaterialPool(item),
                 games: games, analyses: analyses, engine: row.engine, profile: row.assessment.searchProfile,
                 budgets: row.assessment.comparisonBudgets)
    }

    /// An unfamiliar example has no personal account or clock. Take independent
    /// snapshots of the eligible pools present at display. Never add its puzzle
    /// result to a player's game history or to the original defense comparison.
    mutating func sawExampleFeedback(_ event: ExampleFeedback, games: [LibraryGame],
                                     analyses: [String: GameAnalysis], recovered: Bool = false) {
        let collectionEnding = !event.fromCSV && event.skill == .endgame && event.method == SkillBaseline.phaseMethod
        guard event.qualifies, event.method == SkillBaseline.method || collectionEnding, event.detector == MaterialReview.version,
              event.rules == ReviewedMove.rulesVersion, event.submitted <= event.feedback else { return }
        // Capturing a hanging piece does not establish a defensive baseline.
        guard event.skill != .hanging else { return }
        let skill = event.skill.motif.map(DecisionContext.skill) ?? .material
        let pools = Dictionary(grouping: games.filter(\.synced), by: MaterialPool.init)
        for (pool, items) in pools {
            register([skill], method: event.method, source: .unfamiliar(event.id), at: event.feedback, pool: pool,
                     games: items, analyses: analyses, engine: event.engine, profile: event.profile,
                     budgets: event.budgets, recovered: recovered)
        }
    }

    mutating func removeSkillGame(_ id: String) {
        guard var rows = skillBaselines else { return }
        for i in rows.indices {
            rows[i].games.remove(id)
            rows[i].analyzed?.remove(id)
        }
        rows.removeAll {
            if case let .personal(exercise, _) = $0.source, exercise.gameID == id { return true }
            return $0.games.isEmpty
        }
        skillBaselines = rows
    }

    mutating func isolateSkillBaselines(in games: [String: LibraryGame]) -> Int {
        guard let rows = skillBaselines, !rows.isEmpty else { return 0 }
        let answers = Set(attempts.map(\.id) + thoughts.map(\.id))
        let observations = measurements?.records ?? []
        let valid = rows.filter { row in
            guard !row.skills.isEmpty, !row.games.isEmpty, row.analyzed?.isSubset(of: row.games) != false,
                  row.games.allSatisfy({ id in
                      guard let game = games[id] else { return false }
                      return MaterialPool(game) == row.pool && SkillBaseline.eligible(game, at: row.feedback)
                  }) else { return false }
            if case let .personal(exercise, id) = row.source {
                guard answers.contains(id), let key = exercise.gameID, let game = games[key],
                      game.transferEligible, MaterialPool(game) == row.pool else { return false }
                return observations.contains { $0.origin == .exercise(exercise) && $0.answer == id &&
                    $0.gradedFeedback == row.feedback && $0.skills?.isSuperset(of: row.skills) == true }
            }
            return true
        }
        skillBaselines = valid
        return rows.count - valid.count
    }
}

public extension Library {
    func displayedSkillFeedback(_ id: UUID, at date: Date = .now) {
        var next = practice
        guard let i = next.currentObservation, next.measurements?.records[i].gradedFeedback == nil else { return }
        next.sawSkillFeedback(id, games: games, analyses: analyses, now: date)
        if next.measurements?.records[i].gradedFeedback != nil { _ = save(next) }
    }

    func registerExampleFeedback(_ events: [ExampleFeedback], from store: ReferencePuzzleStore,
                                 recovered: Bool = false) async throws {
        guard ready, !temporary, !events.isEmpty else { return }
        let generation = restoreGeneration
        // Advancing Today can temporarily reserve the library during a display.
        // The reference store keeps the original event if the app quits here.
        while busy != nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard generation == restoreGeneration else { return }
        var next = practice
        for event in events {
            next.sawExampleFeedback(event, games: games, analyses: analyses, recovered: recovered)
        }
        guard next.skillBaselines == practice.skillBaselines || save(next) else { return }
        for event in events where event.qualifies {
            guard generation == restoreGeneration else { return }
            try await store.acknowledgeExampleFeedback(event.id)
        }
    }
}
