import Foundation

/// One running draw belongs to the visible Today session. An early Next can
/// await it after saving the result. Nothing here owns a card or invitation.
@MainActor public final class DailyLookahead {
    private var snapshot: PracticeSnapshot?
    private var worker: Task<(DailyDecks, Date)?, Never>?
    private var started = Date.distantPast

    package init() {}

    package func cancel() {
        worker?.cancel()
        worker = nil
        snapshot = nil
    }

    package func prepare(_ library: Library, now: Date = .now) {
        cancel()
        guard let session = library.practice.daily, !session.samples, session.studiesOnly != true,
              !session.finished, !library.games.isEmpty else { return }
        switch session.current {
        case .personal, .reference, .study: break
        default: return
        }
        snapshot = library.practiceSnapshot
        started = now
        let reports = DailyReports(library)
        let includePeers = !library.murphyScores.isEmpty
        worker = Task.detached(priority: .utility) { [practice = library.practice, games = library.games, analyses = library.analyses] in
            var draft = practice
            draft.closeDailyTurn(completed: true, finish: false, now: now)
            guard let next = draft.daily, !next.finished, !Task.isCancelled else { return nil }
            let exact = await EndgameTables.shared.confirmedChoices(items: games.filter(\.automaticPractice), analyses: analyses)
            guard !Task.isCancelled else { return nil }
            let prior = StudyAttempts(draft.attempts)
            let due = draft.studyReviews(in: games, analyses: analyses, now: now, prior: prior)
            var decks = DailyDecks(practice: draft, games: games, analyses: analyses, session: next, now: now,
                                   prior: prior, due: due, endings: exact, reports: reports, includePeers: includePeers)
            guard !Task.isCancelled else { return nil }
            decks.history = try? ReferenceExposure(games: games, practice: draft)
            return (decks, draft.nextReviewChange(after: now))
        }
    }

    // Carry the draw through exactly the expected closing save.
    func closed(_ library: Library, from before: PracticeSnapshot) {
        guard snapshot == before, library.practice.daily?.finished == false else { return cancel() }
        snapshot = library.practiceSnapshot
    }

    func take(_ library: Library, now: Date) async -> DailyDecks? {
        defer { cancel() }
        guard let worker, snapshot == library.practiceSnapshot, now >= started,
              let (decks, expires) = await withTaskCancellationHandler(operation: { await worker.value },
                                                                      onCancel: { worker.cancel() }),
              !Task.isCancelled, snapshot == library.practiceSnapshot, now < expires else { return nil }
        return decks
    }
}

extension Library {
    func beginMixedToday(_ plan: TodayPlan, preview: DailyPreview, now: Date = .now) async -> Bool {
        let resources = preview.resources
        var current = plan
        if plan.revision != changeNumber || now < plan.prepared || now >= plan.expires {
            busy = "Choosing positions…"
            let refresh = await todayPlan(minutes: plan.minutes, unlimited: plan.unlimited, samples: plan.samples,
                                          linked: resources.linked, range: resources.range, store: resources.store,
                                          now: now, includeStudies: resources.includeStudies, firstOnly: resources.firstOnly,
                                          emphasis: resources.emphasis)
            busy = nil
            guard let refresh else { return false }
            current = refresh
        }
        guard let first = current.daily, !Task.isCancelled, current.revision == changeNumber,
              !practice.hasSavedSession else { return false }
        let session = DailySession(minutes: current.unlimited ? 0 : current.minutes, count: current.count,
                                   samples: current.samples, seed: first.seed, emphasis: first.resources.emphasis)
        return install(first.first, session: session, now: now)
    }

    /// A reference turn saves its invitation ID before touching the other store.
    private func install(_ choice: DailyChoice, session: DailySession, now: Date) -> Bool {
        var draft = practice
        var daily = session
        daily.slot = choice.slot
        daily.slot?.use.selectedAt = now
        switch choice.slot.kind {
        case .study:
            guard let id = choice.slot.study?.cardID,
                  let prompt = practice.availableStudyPrompts(games: gamesByID, at: now, group: session.studyGroup)
                    .first(where: { $0.id == id }),
                  draft.installStudy(prompt, in: session, games: gamesByID, now: now) else { return false }
            return edit { $0 = draft }
        case .reference: break
        case .ending: return false // Legacy turns can resume, but never start here.
        default:
            guard let item = choice.exercise else { return false }
            switch choice.slot.kind {
            case .puzzle: draft.active = PracticeSet(items: [item], minutes: 0, puzzleSet: UUID(), combinationsOnly: false)
            case .practical: draft.active = PracticeSet(items: [item], minutes: 0, mixed: UUID(), decisionMode: .practical)
            default:
                draft.start(items: [item], minutes: 0, games: games, analyses: analyses, now: now)
                if choice.slot.replay {
                    draft.active?.continuous = ContinuousReview(pool: choice.slot.kind == .sample ? .samples : .personal, repeating: true)
                }
            }
            guard let id = draft.active?.observationID else { return false }
            draft.active?.weaknessReason = choice.weaknessReason
            daily.current = .personal(id)
        }
        draft.daily = daily
        // A pending analysis write can finish between planning and this save.
        let saved = edit {
            $0 = draft
            $0.recheckDecisionAnswers(in: gamesByID, analyses: analyses)
        }
        if saved, let item = choice.exercise, let pick = choice.murphyPick { recordMurphyPicks([item: pick]) }
        return saved
    }

    public func beginStudyReviews(minutes: Int, group: StudyReviewGroup? = nil, now: Date = .now) -> Bool {
        guard ready, !practice.hasSavedSession else { return false }
        let prompts = practice.availableStudyPrompts(games: gamesByID, at: now, group: group)
        guard !prompts.isEmpty else { return false }
        let session = DailySession(minutes: minutes, count: prompts.count, studiesOnly: true, studyGroup: group,
                                   samples: false, seed: .random(in: .min ... .max))
        var random = DailyRandom(state: session.seed)
        let first = prompts.first { $0.group == .due } ??
            NewStudyStarts(practice, turns: prompts.map(\.startingTurn)).pick(using: &random).flatMap { id in
                prompts.first { $0.id == id }
            }
        var draft = practice
        guard let first, draft.installStudy(first, in: session, games: gamesByID, now: now) else { return false }
        return edit { $0 = draft }
    }

    @discardableResult
    public func nextToday(_ session: DailySession, linked: Set<String>, range: ClosedRange<Int>,
                          store: ReferencePuzzleStore = .shared, now: Date = .now, includeStudies: Bool = false,
                          lookahead: DailyLookahead? = nil) async throws -> Bool {
        guard ready, busy == nil, let live = practice.daily, session.matches(live), live.current == nil else { return false }
        try Task.checkCancellation()
        let resources = DailyResources(linked: linked, range: range, store: store, includeStudies: includeStudies)
        var examples: ExampleCandidates?
        if live.slot == nil {
            busy = "Choosing a position…"
            let decks = await lookahead?.take(self, now: now)
            let planner = DailyPlanner(practice: practice, games: games, analyses: analyses, resources: resources,
                                       now: now, session: live, maia: availableMaiaScores, murphy: murphyScores,
                                       reports: DailyReports(self), prepared: decks)
            var links: ReferenceLinks?
            let choices = await planner.choices(starterLinks: &links, examples: &examples)
            busy = nil
            try Task.checkCancellation()
            guard session.matches(practice.daily) else { return false }
            guard let choice = choices.first else {
                return edit { $0.daily?.finished = true }
            }
            guard install(choice, session: live, now: now) else { return false }
            if choice.slot.kind != .reference { return true }
        }
        guard let slot = practice.daily?.slot, slot.kind == .reference else { return false }
        let id = session.nextID
        busy = "Choosing a position…"
        defer { busy = nil }
        let existing = try await store.dailyReference(id)
        var invitation = existing?.invitation
        var puzzle = existing?.puzzle
        var sources = slot.use.sources ?? []
        if puzzle == nil {
            var history: ReferenceExposure
            if let examples { history = examples.history }
            else { history = try await store.exposure(games: games, practice: practice) }
            history.linkedGames.formUnion(live.used.flatMap { $0.sources ?? [] })
            if let key = slot.referenceKey {
                let refs = try await store.dailyChoices(excluding: history, range: range, linked: linked, now: now)
                if let due = refs.due.first(where: { $0.id == key }) {
                    puzzle = try await store.beginDue(due, turnID: id, now: now)?.puzzle
                    sources.formUnion(refs.sources[key] ?? [])
                }
            } else {
                invitation = try await store.invite(slot.skill, focus: nil, excluding: history, source: .all,
                                                range: range, turnID: id, linked: linked, prepared: examples)
                puzzle = invitation?.example.puzzle
            }
        }
        busy = nil
        try Task.checkCancellation()
        guard session.matches(practice.daily) else { return false }
        guard let puzzle else {
            // The selected collection was removed or the last invitation
            // was spent after preview. Refill without claiming a result.
            return edit {
                $0.daily?.slot = nil
                $0.daily?.nextID = UUID()
            }
        }
        sources.formUnion(puzzle.gameKeys)
        if let game = invitation?.example.game { sources.insert(game) }
        return edit {
            $0.daily?.slot?.use.board = puzzle.board.practiceKey
            if let line = invitation?.example.solution, let frames = puzzle.board.replay(line) {
                $0.daily?.slot?.protectedBoards = Set(frames.map { $0.position.practiceKey })
            }
            $0.daily?.slot?.use.sources = sources
            if puzzle.board.needsTables { $0.daily?.slot?.use.family = puzzle.board.labFamily }
            $0.daily?.current = .reference(id)
        }
    }
}
