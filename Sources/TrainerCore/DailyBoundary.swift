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
        worker = Task.detached(priority: .utility) { [practice = library.practice, games = library.games, analyses = library.analyses] in
            var draft = practice
            draft.closeDailyTurn(completed: true, finish: false, now: now)
            guard let next = draft.daily, !next.finished, !Task.isCancelled else { return nil }
            let exact = await EndgameTables.shared.confirmedChoices(items: games.filter(\.automaticPractice), analyses: analyses)
            guard !Task.isCancelled else { return nil }
            let prior = StudyAttempts(draft.attempts)
            let due = draft.todayDecisions(in: games, analyses: analyses, now: now, prior: prior)
            var decks = DailyDecks(practice: draft, games: games, analyses: analyses, session: next, now: now,
                                   prior: prior, due: due, endings: exact, reports: reports)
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
        guard lab.current == nil else { return false }
        let resources = preview.resources
        var current = plan
        if plan.revision != changeNumber || now < plan.prepared || now >= plan.expires {
            busy = "Choosing positions…"
            let refresh = await todayPlan(minutes: plan.minutes, unlimited: plan.unlimited, samples: plan.samples,
                                          linked: resources.linked, engineAvailable: resources.engineAvailable,
                                          range: resources.range, settings: resources.settings, store: resources.store, now: now,
                                          includeEndgames: resources.includeEndgames, includeStudies: resources.includeStudies)
            busy = nil
            guard let refresh else { return false }
            current = refresh
        }
        guard let first = current.daily, !Task.isCancelled, current.revision == changeNumber,
              practice.daily == nil, practice.active == nil, lab.current == nil else { return false }
        let session = DailySession(minutes: current.unlimited ? 0 : current.minutes, count: current.count,
                                   samples: current.samples, seed: first.seed)
        return install(first.first, session: session, settings: resources.settings, now: now)
    }

    /// Personal and Lab children are committed alongside their owner. A
    /// reference turn saves its invitation ID before touching the other store.
    private func install(_ choice: DailyChoice, session: DailySession, settings: LabSettings, now: Date) -> Bool {
        var draft = practice
        var daily = session
        daily.slot = choice.slot
        switch choice.slot.kind {
        case .study:
            guard let id = choice.slot.study?.cardID,
                  let prompt = practice.studyDue(games: gamesByID, at: now).first(where: { $0.id == id }),
                  let source = practice.studies.first(where: { $0.id == prompt.studyID }) else { return false }
            draft.exposeStudy(source, board: prompt.position, ply: prompt.path.count, at: now)
            daily.slot?.use.relatedGames = prompt.relatedGames
            let responses = prompt.answers.map(\.uci)
            if !prompt.linkedIDs.isEmpty || responses != practice.studyCards?.first(where: { $0.id == id })?.decision.answers {
                daily.slot?.study?.linkedIDs = prompt.linkedIDs
                daily.slot?.study?.responses = responses
            }
            daily.current = .study(id)
        case .reference: break
        case .ending:
            guard let task = choice.lab, validForLab(task.exercise) else { return false }
            draft.editLab { $0.start(task.exercise, selection: task.selection, relatedTo: task.relatedTo, settings: settings, now: now) }
            guard let id = draft.lab.current?.id else { return false }
            daily.current = .ending(id)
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
        return edit { $0 = draft }
    }

    public func beginStudyReviews(minutes: Int, now: Date = .now) -> Bool {
        guard ready, practice.daily == nil, practice.active == nil, lab.current == nil else { return false }
        let due = practice.studyDue(games: gamesByID, at: now)
        guard let first = due.first else { return false }
        let session = DailySession(minutes: minutes, count: due.count, studiesOnly: true, samples: false,
                                   seed: .random(in: .min ... .max))
        let use = DailyUse(game: first.gameID, board: first.position.practiceKey)
        let slot = DailySlot(kind: .study, due: true, reason: "A saved study line was due for recall.",
                             use: use, study: StudyReturn(cardID: first.id))
        return install(DailyChoice(slot: slot, due: first.due, seconds: practice.dailyPace(.study)),
                       session: session, settings: .init(), now: now)
    }

    @discardableResult
    public func nextToday(_ session: DailySession, linked: Set<String>, engineAvailable: Bool,
                          range: ClosedRange<Int>, settings: LabSettings = .init(),
                          store: ReferencePuzzleStore = .shared, now: Date = .now,
                          includeEndgames: Bool = false, includeStudies: Bool = false,
                          lookahead: DailyLookahead? = nil) async throws -> Bool {
        guard ready, busy == nil, let live = practice.daily, session.matches(live), live.current == nil else { return false }
        try Task.checkCancellation()
        let resources = DailyResources(linked: linked, engineAvailable: engineAvailable, range: range,
                                       settings: settings, store: store, includeEndgames: includeEndgames, includeStudies: includeStudies)
        var examples: ExampleCandidates?
        if live.slot == nil {
            busy = "Choosing a position…"
            let decks = await lookahead?.take(self, now: now)
            let planner = DailyPlanner(practice: practice, games: games, analyses: analyses, resources: resources,
                                       now: now, session: live, maia: availableMaiaScores, reports: DailyReports(self),
                                       prepared: decks)
            var links: ReferenceLinks?
            let choices = await planner.choices(starterLinks: &links, examples: &examples)
            busy = nil
            try Task.checkCancellation()
            guard session.matches(practice.daily) else { return false }
            guard let choice = choices.first else {
                return edit { $0.daily?.finished = true }
            }
            guard install(choice, session: live, settings: settings, now: now) else { return false }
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
