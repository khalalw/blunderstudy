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
    let prepared: Date
    let expires: Date
    let samples: Bool
    let set: PracticeSet?
    var daily: DailyPreview?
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
        var expires = now.addingTimeInterval(60)
        for card in schedule.values where card.due > now { expires = min(expires, card.due) }
        var estimatedMinutes: Int?
        if !unlimited, !items.isEmpty, let pace = practice.observedPace(personal: personal) {
            estimatedMinutes = max(1, Int((Double(items.count) * pace / 60).rounded()))
        }
        return TodayPlan(personal: personal, count: items.count, due: due, minutes: minutes, unlimited: unlimited,
                         estimatedMinutes: estimatedMinutes,
                         library: library, revision: revision, prepared: now, expires: expires, samples: samples, set: set)
    }
}

public extension Library {
    func todayPlan(minutes: Int, unlimited: Bool, samples: Bool, linked: Set<String>, engineAvailable: Bool,
                   range: ClosedRange<Int>, settings: LabSettings = .init(), store: ReferencePuzzleStore = .shared,
                   now: Date = .now, includeEndgames: Bool = false, includeStudies: Bool = false) async -> TodayPlan? {
        guard ready, practice.active == nil, practice.daily == nil, lab.current == nil,
              !Task.isCancelled, (1...180).contains(minutes) else { return nil }
        let revision = changeNumber
        let resources = DailyResources(linked: linked, engineAvailable: engineAvailable, range: range,
                                       settings: settings, store: store, includeEndgames: includeEndgames, includeStudies: includeStudies)
        let session = DailySession(minutes: unlimited ? 0 : minutes, count: 1, samples: samples, seed: .random(in: .min ... .max))
        let planner = DailyPlanner(practice: practice, games: games, analyses: analyses, resources: resources,
                                   now: now, session: session, maia: availableMaiaScores, reports: DailyReports(self))
        let choices = await planner.choices()
        guard !Task.isCancelled, practice.active == nil, practice.daily == nil, lab.current == nil else { return nil }
        let daily = choices.first.map { DailyPreview(resources: resources, seed: session.seed, first: $0) }
        let measured = choices.allSatisfy { (practice.dailyCosts?[$0.slot.kind]?.count ?? 0) >= 3 }
        let estimate = !choices.isEmpty && !unlimited && measured
            ? max(1, Int((choices.reduce(0.0) { $0 + $1.seconds } / 60).rounded())) : nil
        var expires = now.addingTimeInterval(60)
        for card in practice.schedule.values where card.due > now { expires = min(expires, card.due) }
        if !samples {
            if includeStudies {
                for card in practice.studyCards ?? [] where card.due > now { expires = min(expires, card.due) }
            }
            if includeEndgames {
                for card in lab.cards.values where card.card.due > now { expires = min(expires, card.card.due) }
            }
        }
        return TodayPlan(personal: daily?.first.slot.kind != .sample && daily != nil, count: choices.count,
                         due: choices.filter(\.slot.due).count, minutes: minutes, unlimited: unlimited,
                         estimatedMinutes: estimate, library: ObjectIdentifier(self), revision: revision, prepared: now,
                         expires: expires, samples: samples, set: nil, daily: daily)
    }
}
