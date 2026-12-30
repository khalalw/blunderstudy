import Foundation

extension Assessment {
    /// Standalone puzzles still require a historical miss and an agreed line before checking uniqueness.
    var standalonePuzzleWitness: SearchWitness? {
        stable && grade == .miss ? witness : nil
    }
}

/// Derived directly from checked games, so deletion, correction and a new
/// analysis cannot leave a second copy of a stale puzzle in the library.
public struct PersonalPuzzles: Sendable {
    public let ready: Int
    public let due: Int
    public let fresh: Int
    public let items: [Exercise]
    /// Keep due puzzles from the same game available to unlimited Today.
    let dueItems: [Exercise]
    public let combinationsOnly: Bool

    public static func solution(for exercise: Exercise, games: some GameLookup,
                                analyses: [String: GameAnalysis], issuedIn set: PracticeSet? = nil) -> Assessment? {
        guard case let .game(id, ply) = exercise, let item = games.game(withID: id),
              let job = analyses[id], verified(exercise, item: item, job: job, issued: set?.current == exercise) else { return nil }
        return job.results[ply]?.assessment
    }

    public static func verified(_ exercise: Exercise, item: LibraryGame, job: GameAnalysis?, issued: Bool = false) -> Bool {
        guard case let .game(_, ply) = exercise, job?.puzzleChecks?[ply]?.accepted == true else { return false }
        return candidate(exercise, item: item, job: job, issued: issued)
    }

    // A saved turn may finish under its original detector. Fresh selections
    // must wait for a current screen and an independent uniqueness check.
    static func candidate(_ exercise: Exercise, item: LibraryGame, job: GameAnalysis?, issued: Bool = false) -> Bool {
        guard case let .game(id, ply) = exercise, item.id == id,
              let job, job.gameID == id, !job.disputed(ply),
              let result = job.results[ply]?.assessment,
              result.standalonePuzzleWitness != nil,
              job.mixed?[ply]?.proof?.choices.contains(where: {
                  $0.grade == .sound && $0.playedLine.first != result.best
              }) != true,
              let review = result.material, issued ? review.supportedPrimary : review.current, review.outcome != .uncertain,
              let decision = Decision(exercise, library: [item]),
              decision.example.uci != result.best, decision.position.legalMoves.count > 1,
              decision.validate(result, for: decision.example) else { return false }
        return true
    }

    public init(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                now: Date = .now, excluding: [Exercise] = [], combinationsOnly: Bool = false, skill: ExampleSkill? = nil,
                seed: UInt64? = nil) {
        self.combinationsOnly = combinationsOnly
        let byID = Dictionary(games.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func key(_ exercise: Exercise) -> String? { exercise.practiceKey(in: byID) }
        let schedule = practice.schedule
        let retired = practice.ambiguousPuzzles.union(practice.familyHolds(at: now))
        var blocked = practice.labProtectedBoards.union(excluding.compactMap(key))
        blocked.formUnion(retired.compactMap(key))
        let excludedGames = Set(excluding.compactMap(\.gameID))
        // Don't reconstruct the history of every board for an empty deck.
        lazy var last: [String: Date] = {
            var dates = [String: Date]()
            for attempt in practice.attempts where attempt.score != nil {
                if let key = key(attempt.exercise) { dates[key] = max(dates[key] ?? .distantPast, attempt.submitted) }
            }
            return dates
        }()
        for (exercise, reminder) in schedule where reminder.due > now {
            if let key = key(exercise) { blocked.insert(key) }
        }

        var candidates = [(exercise: Exercise, board: String, priority: Int, date: Date)]()
        for item in games where !excludedGames.contains(item.id) {
            guard let job = analyses[item.id], let checks = job.puzzleChecks else { continue }
            for (ply, check) in checks where check.accepted {
                if Task.isCancelled { break }
                guard let reviewed = job.results[ply], reviewed.assessment.standalonePuzzleWitness != nil else { continue }
                let exercise = Exercise.game(item.id, ply)
                let reminder = schedule[exercise]
                guard !retired.contains(exercise), item.automaticPractice || reminder?.manual == true,
                      let board = key(exercise), !blocked.contains(board),
                      exercise.eligibleForStudy(in: byID, analyses: analyses),
                      Self.verified(exercise, item: item, job: job) else { continue }
                if let skill {
                    let result = reviewed.assessment
                    let root = item.game.positions[ply]
                    if skill == .mate {
                        // A mating opportunity in the report may extend beyond the proven puzzle.
                        guard let plan = job.puzzlePlan(at: ply, root: root), root.isMatingLine(plan.line) else { continue }
                    } else if skill == .hanging {
                        guard result.winsHangingPiece(on: root, previous: ply > 0 ? item.game.positions[ply - 1] : nil) else { continue }
                    } else if skill == .endgame {
                        guard !practice.contested(.skill(.end), at: exercise),
                              TacticalProbe.phase(root, ply: ply) == .end else { continue }
                    } else if let motif = skill.motif {
                        let moment = GameMoment(item: item, ply: ply)
                        guard !practice.contested(.skill(motif), at: exercise),
                              TacticalOpportunity.confirmed(motif, in: moment, assessment: result) != nil else { continue }
                    } else if result.material?.outcome != .exposed { continue }
                }
                if combinationsOnly {
                    guard let plan = job.puzzlePlan(at: ply, root: item.game.positions[ply]),
                          plan.line.count > 1 else { continue }
                }
                let priority = reminder != nil ? 0 : (last[board] == nil ? 1 : 2)
                candidates.append((exercise, board, priority, reminder?.due ?? last[board] ?? .distantPast))
            }
        }
        var seen = Set<String>(), usedGames = Set<String>()
        var next = [Exercise]()
        var newCount = 0, dueCount = 0
        if let seed {
            var generator = DailyRandom(state: seed)
            candidates.sort { $0.exercise.precedes($1.exercise) }
            candidates.shuffle(using: &generator)
        } else { candidates.shuffle() }
        let ranked = candidates.sorted { ($0.priority, $0.date) < ($1.priority, $1.date) }
        dueItems = ranked.compactMap { $0.priority == 0 ? $0.exercise : nil }
        for row in ranked where seen.insert(row.board).inserted {
            if row.priority == 0 { dueCount += 1 }
            if row.priority == 1 { newCount += 1 }
            if let id = row.exercise.gameID, usedGames.insert(id).inserted { next.append(row.exercise) }
        }
        ready = seen.count
        due = dueCount
        fresh = newCount
        items = next
    }
}

/// A draw is good for one library and its published inputs. Analysis jobs
/// and practice edits can each change independently of the other.
package struct PracticeSnapshot: Equatable, Sendable {
    let library: ObjectIdentifier
    let revision: Int
    let practice: Int
    let analyses: Int
}

extension Library {
    package var practiceSnapshot: PracticeSnapshot {
        .init(library: ObjectIdentifier(self), revision: changeNumber,
              practice: practiceChangeNumber, analyses: analysisChangeNumber)
    }
}

/// A speculative draw has no display, scheduling or exposure effects.
/// A completed draw with no choice means this skill stream is exhausted.
package struct SkillPuzzlePreview: Sendable {
    fileprivate let request: PracticeSnapshot
    fileprivate let prepared: Date
    fileprivate let expires: Date
    fileprivate let choice: (exercise: Exercise, reason: String?)?
}

extension Library {
    package var nextSkillPuzzleRequest: PracticeSnapshot? {
        guard ready, busy == nil, practice.daily == nil, practice.active?.ongoingPuzzles == true,
              practice.answer != nil, practice.confidencePrompt == nil else { return nil }
        return practiceSnapshot
    }

    package func prepareNextSkillPuzzle(now: Date = .now) async -> SkillPuzzlePreview? {
        guard !Task.isCancelled, let request = nextSkillPuzzleRequest, let set = practice.active,
              let selection = set.skillSession else { return nil }
        let worker = Task.detached(priority: .utility) { [games, analyses, practice] in
            let choice = PersonalPuzzles.nextSkillPuzzle(skill: selection.skill, combinationsOnly: set.combinationsOnly == true,
                                                         games: games, analyses: analyses, practice: practice, now: now)
            return SkillPuzzlePreview(request: request, prepared: now, expires: practice.nextReviewChange(after: now),
                                      choice: choice)
        }
        let preview = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, nextSkillPuzzleRequest == request else { return nil }
        return preview
    }

    // Check the snapshot inside edit, after any pending analysis write has
    // published. A missing or stale preview leaves the ordinary refill intact.
    package func advancePractice(seconds: Double, prepared: SkillPuzzlePreview?, now: Date = .now) -> Bool {
        edit { next in
            next.advance(seconds: seconds)
            guard let prepared, prepared.request == nextSkillPuzzleRequest,
                  prepared.prepared <= now, now < prepared.expires,
                  let set = next.active, set.needsMore, let selection = set.skillSession else { return }
            guard let choice = prepared.choice else { return next.finishSkillPuzzles() }
            next.addSkillPuzzle(choice.exercise, skill: selection.skill, combinationsOnly: set.combinationsOnly == true)
            next.active?.weaknessReason = choice.reason
        }
    }
}

public extension Library {
    func personalPuzzles(now: Date = .now, combinationsOnly: Bool = false, skill: ExampleSkill? = nil) async -> PersonalPuzzles {
        let worker = Task.detached(priority: .utility) { [games, analyses, practice] in
            PersonalPuzzles(games: games, analyses: analyses, practice: practice, now: now, combinationsOnly: combinationsOnly, skill: skill)
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }
}

extension PersonalPuzzles {
    // Draw one at a time. Remove exhausted skills from the weighted draw and
    // never relax the selected filters or repeat a game in the same session.
    static func nextSkillPuzzle(skill: ExampleSkill?, combinationsOnly: Bool, games: [LibraryGame],
                                analyses: [String: GameAnalysis], practice: Practice, now: Date = .now)
        -> (exercise: Exercise, reason: String?)? {
        let focus = skill == nil ? ExampleFocus(games: games, analyses: analyses, practice: practice) : nil
        var available = skill.map { [$0] } ?? ExampleSkill.allCases
        while !Task.isCancelled, let label = focus?.select(from: available) ?? available.first {
            let deck = PersonalPuzzles(games: games, analyses: analyses, practice: practice, now: now,
                                       excluding: practice.active?.items ?? [], combinationsOnly: combinationsOnly, skill: label)
            if let first = deck.items.first { return (first, focus?.reason(for: label)) }
            available.removeAll { $0 == label }
        }
        return nil
    }

    /// Backfill previously analyzed games without changing their reports.
    /// Once there is a reserve, still verify any due reviews and newly imported games.
    static func nextCheck(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                          session: UUID, now: Date, excluding: Set<Exercise>) -> AnalysisTicket? {
        let blocked = practice.ambiguousPuzzles.union(excluding)
        let schedule = practice.schedule
        let seen = Set(practice.attempts.map(\.exercise))
        var fresh = Set<String>()
        var candidate: AnalysisTicket?
        var extensionTicket: AnalysisTicket?
        var deadline = Date.distantFuture
        let newest = games.sorted { ($0.game.playedAt ?? $0.imported, $0.id) > ($1.game.playedAt ?? $1.imported, $1.id) }
        for item in newest {
            guard let job = analyses[item.id], job.state == .idle else { continue }
            for ply in job.results.keys.sorted() {
                let exercise = Exercise.game(item.id, ply)
                let reminder = schedule[exercise]
                guard item.automaticPractice || reminder?.manual == true, !blocked.contains(exercise),
                      job.results[ply]?.assessment.standalonePuzzleWitness != nil, job.results[ply]?.assessment.material?.current == true,
                      !job.disputed(ply) else { continue }
                if let check = job.puzzleChecks?[ply] {
                    if extensionTicket == nil, case let .unique(steps) = check,
                       job.puzzleFollowUps?[ply] == nil, let result = job.results[ply]?.assessment,
                       let earlier = result.witness?.best,
                       PuzzlePlan.agreedLine(result.bestLine, earlier).count >= 2 * steps.count + 1,
                       Self.candidate(exercise, item: item, job: job) {
                        extensionTicket = AnalysisTicket(gameID: item.id, ply: ply, generation: job.generation, engineSession: session)
                    }
                    if check.accepted, !seen.contains(exercise), reminder == nil {
                        fresh.insert(item.game.positions[ply].practiceKey)
                    }
                    continue
                }
                let due = reminder?.due ?? .distantFuture
                guard (candidate == nil || due < deadline), (fresh.count < 24 || due <= now),
                      Self.candidate(exercise, item: item, job: job) else { continue }
                candidate = AnalysisTicket(gameID: item.id, ply: ply, generation: job.generation, engineSession: session)
                deadline = due
            }
        }
        return candidate ?? extensionTicket
    }
}
