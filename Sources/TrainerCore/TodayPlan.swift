import Foundation

/// A read-only preview. Only the aggregate budget and review count are
/// available to the app before a practice set is committed.
public struct TodayPlan: Sendable {
    public let personal: Bool
    public let count: Int
    public let due: Int
    public let minutes: Int
    public let unlimited: Bool
    public let estimatedMinutes: Int?

    let library: ObjectIdentifier
    let revision: Int
    fileprivate(set) var prepared: Date
    fileprivate let nextChange: Date
    var expires: Date { min(nextChange, prepared.addingTimeInterval(60)) }
    let samples: Bool
    let set: PracticeSet?
    var daily: DailyPreview?
    fileprivate var evidence: Evidence?
    fileprivate var starterLinks: ReferenceLinks?

    // A reload can replace a snapshot at the same database revision. Maia
    // also publishes ranks independently of the analysis that requested them.
    fileprivate struct Evidence: Equatable, Sendable {
        let practice: Int
        let analyses: Int
        let scores: [Exercise: MaiaScore]
    }
}

extension Library {
    public func todayPlan(minutes: Int, unlimited: Bool, samples: Bool, now: Date = .now) async -> TodayPlan? {
        guard ready, practice.active == nil, practice.daily == nil, !Task.isCancelled, (1...180).contains(minutes) else { return nil }
        let plan = await Self.preview(practice, games: games, analyses: analyses, library: ObjectIdentifier(self),
                                      revision: changeNumber, minutes: minutes, unlimited: unlimited,
                                      samples: samples, now: now)
        guard !Task.isCancelled, practice.active == nil else { return nil }
        return plan
    }

    private nonisolated static func preview(_ practice: Practice, games: [LibraryGame], analyses: [String: GameAnalysis],
                                            library: ObjectIdentifier, revision: Int, minutes: Int,
                                            unlimited: Bool, samples: Bool, now: Date) async -> TodayPlan? {
        func prepare(personal: Bool) async -> PracticeSet? {
            if unlimited {
                return await practice.reviewBatch(personal ? .personal : .samples, games: games, analyses: analyses, now: now)
            }
            let items = await select(practice, games: games, analyses: analyses, personal: personal, minutes: minutes, now: now)
            guard !Task.isCancelled else { return nil }
            var draft = practice
            draft.start(items: items, minutes: minutes, games: games, analyses: analyses, now: now)
            return draft.active
        }

        var set: PracticeSet?
        if !samples && !games.isEmpty { set = await prepare(personal: true) }
        let personal = set != nil
        guard !Task.isCancelled else { return nil }
        if !personal { set = await prepare(personal: false) }
        guard !Task.isCancelled else { return nil }
        let schedule = practice.schedule
        let items = set?.items ?? []
        let due = set?.unscored == true ? 0 : items.filter { (schedule[$0]?.due ?? .distantFuture) <= now }.count
        // Time alone can change the next batch without a database revision.
        let next = schedule.values.lazy.map(\.due).filter { $0 > now }.min()
        var estimatedMinutes: Int?
        if !unlimited, !items.isEmpty, let pace = practice.observedPace(personal: personal) {
            estimatedMinutes = max(1, Int((Double(items.count) * pace / 60).rounded()))
        }
        return TodayPlan(personal: personal, count: items.count, due: due, minutes: minutes, unlimited: unlimited,
                         estimatedMinutes: estimatedMinutes,
                         library: library, revision: revision, prepared: now, nextChange: next ?? .distantFuture,
                         samples: samples, set: set)
    }
}

public extension Library {
    func todayPlan(minutes: Int, unlimited: Bool, samples: Bool, linked: Set<String>, engineAvailable: Bool,
                   range: ClosedRange<Int>, settings: LabSettings = .init(), store: ReferencePuzzleStore = .shared,
                   now: Date = .now, includeEndgames: Bool = false, includeStudies: Bool = false,
                   previous: TodayPlan? = nil) async -> TodayPlan? {
        guard !Task.isCancelled, (1...180).contains(minutes) else { return nil }
        var referencesMatch = samples
        if !samples, let prior = previous?.starterLinks {
            referencesMatch = await store.matchesStarterLinks(prior)
        }
        guard ready, practice.active == nil, practice.daily == nil, lab.current == nil,
              !Task.isCancelled else { return nil }
        let revision = changeNumber
        let evidence = TodayPlan.Evidence(practice: practiceChangeNumber, analyses: analysisChangeNumber,
                                          scores: availableMaiaScores)
        // Only the caller's last completed draw can be reused. Recheck all
        // inputs even on a minute tick and renew the short commit window.
        if referencesMatch, var plan = previous, let prior = plan.daily?.resources,
           plan.library == ObjectIdentifier(self), plan.revision == revision, plan.evidence == evidence,
           plan.prepared <= now, now < plan.nextChange, plan.minutes == minutes,
           plan.unlimited == unlimited, plan.samples == samples, prior.store === store,
           prior.linked == linked, prior.engineAvailable == engineAvailable, prior.range == range,
           prior.settings == settings, prior.includeEndgames == includeEndgames, prior.includeStudies == includeStudies {
            plan.prepared = now
            return plan
        }
        let resources = DailyResources(linked: linked, engineAvailable: engineAvailable, range: range,
                                       settings: settings, store: store, includeEndgames: includeEndgames, includeStudies: includeStudies)
        let session = DailySession(minutes: unlimited ? 0 : minutes, count: 1, samples: samples, seed: .random(in: .min ... .max))
        let planner = DailyPlanner(practice: practice, games: games, analyses: analyses, resources: resources,
                                   now: now, session: session, maia: evidence.scores, reports: DailyReports(self))
        var starterLinks: ReferenceLinks?
        let choices = await planner.choices(starterLinks: &starterLinks)
        guard !Task.isCancelled else { return nil }
        let validity = await planner.previewValidity()
        guard !Task.isCancelled, practice.active == nil, practice.daily == nil, lab.current == nil else { return nil }
        let daily = choices.first.map { DailyPreview(resources: resources, seed: session.seed, first: $0) }
        let measured = choices.allSatisfy { (planner.practice.dailyCosts?[$0.slot.kind]?.count ?? 0) >= 3 }
        let estimate = !choices.isEmpty && !unlimited && measured
            ? max(1, Int((choices.reduce(0.0) { $0 + $1.seconds } / 60).rounded())) : nil
        return TodayPlan(personal: daily?.first.slot.kind != .sample && daily != nil, count: choices.count,
                         due: choices.filter(\.slot.due).count, minutes: minutes, unlimited: unlimited,
                         estimatedMinutes: estimate, library: ObjectIdentifier(self), revision: revision, prepared: now,
                         nextChange: validity.next, samples: samples, set: nil, daily: daily,
                         evidence: validity.reusable ? evidence : nil, starterLinks: validity.reusable ? starterLinks : nil)
    }
}

private extension ReferencePuzzleStore {
    var hasStableTodayExamples: Bool { !includeStarters || starters != nil }
}

extension Practice {
    // A family hold may expire without moving a reminder or changing the
    // library revision. Both Today and personal previews use this boundary.
    func nextReviewChange(after now: Date) -> Date {
        var next = Date.distantFuture
        func consider(_ date: Date) {
            if date > now { next = min(next, date) }
        }
        for card in schedule.values { consider(card.due) }
        for date in (reservations ?? [:]).values { consider(date) }
        for answer in attempts {
            let until = answer.submitted.addingTimeInterval(86400)
            if until > now, answer.exercise.sibling != nil { consider(until) }
        }
        return next
    }
}

private extension DailyPlanner {
    func previewValidity() async -> (next: Date, reusable: Bool) {
        var next = practice.nextReviewChange(after: now)
        func consider(_ date: Date) {
            if date > now { next = min(next, date) }
        }
        if session.samples { return (next, true) }
        if resources.includeStudies {
            for card in practice.studyCards ?? [] { consider(card.due) }
        }
        if resources.includeEndgames {
            for card in practice.lab.cards.values {
                consider(card.card.due)
                if let path = card.path, path.stage == .defense { consider(path.available) }
            }
        }
        // Table availability has an independent lifetime. A failed starter
        // read must be retried, too.
        guard resources.linked.isEmpty, !resources.includeEndgames,
              !analyses.values.contains(where: { $0.endings?.isEmpty == false }) else { return (next, false) }
        return (next, await resources.store.hasStableTodayExamples)
    }
}
