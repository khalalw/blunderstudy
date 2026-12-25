import Foundation

/// Labels stay in the existing free-text field so older answers remain readable.
public enum PracticeReason: String, CaseIterable, Sendable {
    case unseen = "Didn't see it", misjudged = "Misjudged it", rushed = "Rushed", plan = "No plan"
}

public struct HabitReflection: Sendable, Equatable {
    public let reason: PracticeReason
    public let count: Int
    public let total: Int

    init?(_ attempts: [Attempt], now: Date) {
        let window = now.addingTimeInterval(-30 * 86400)...now
        var answered = 0
        var choices = [PracticeReason: (count: Int, latest: Date)]()
        for attempt in attempts where window.contains(attempt.submitted) {
            guard let label = attempt.reflection else { continue }
            answered += 1
            guard let reason = PracticeReason(rawValue: label) else { continue }
            let previous = choices[reason] ?? (0, Date.distantPast)
            choices[reason] = (previous.0 + 1, max(previous.1, attempt.submitted))
        }
        // Keep old labels in the denominator. Break a tie by the latest current answer.
        guard answered >= 5, let winner = PracticeReason.allCases.filter({
            (choices[$0]?.count ?? 0) * 2 >= answered
        }).max(by: { (choices[$0]?.latest ?? .distantPast) < (choices[$1]?.latest ?? .distantPast) }) else { return nil }
        reason = winner
        count = choices[winner]?.count ?? 0
        total = answered
    }
}

/// A small read-only projection of a recurring decision. It does not select
/// an exercise or read the session plan.
public struct PracticeHabit: Sendable, Equatable {
    public let context: DecisionContext
    public let pool: MaterialPool
    public let decisions: Int
    public let misses: Int
    public let games: Int
    public let clock: String
    public let approximateDates: Bool
    public let reflection: HabitReflection?
}

extension Practice {
    public func suggestedHabit(games: [LibraryGame], analyses: [String: GameAnalysis],
                               now: Date = .now) async -> PracticeHabit? {
        // Choose a pool before inspecting results. Break ties by the most
        // recent game, keeping clocks, identities and sources separate.
        let start = now.addingTimeInterval(-90 * 86400)
        var dates = [String: Date]()
        var groups = [MaterialPool: [LibraryGame]]()
        for item in games {
            if Task.isCancelled { return nil }
            guard !item.isSparring, item.automaticPractice, dates[item.game.id] == nil,
                  let end = item.game.playedAt ?? item.game.startedAt ?? item.game.pgnDay,
                  (start...now).contains(end) else { continue }
            let pool = MaterialPool(item)
            guard !["unknown", "?", ""].contains(pool.player), !["?", "-", ""].contains(pool.control) else { continue }
            dates[item.game.id] = end
            groups[pool, default: []].append(item)
        }
        func order(_ game: LibraryGame) -> (Date, String) { (dates[game.game.id] ?? .distantPast, game.id) }
        let groupsByDate = groups.values.map { games in games.sorted { order($0) > order($1) } }
        guard let group = groupsByDate.max(by: { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count < rhs.count }
            return order(lhs[0]) < order(rhs[0])
        }), group.count >= 5, !Task.isCancelled else { return nil }
        let sample = Array(group.prefix(20))
        let exact = await EndgameTables.shared.confirmedChoices(items: sample, analyses: analyses)
        let report = SkillReport(items: sample, analyses: analyses, practice: self,
                                 confirmedEndings: exact, includeMotifs: false)
        // Approximate dates bound this sample only. Require the extra miss
        // in a fourth game without comparing periods or inventing a finish.
        let dated = report.patterns.first(where: \.eligibleForFocus)
        let pattern = dated ?? report.patterns.first {
            !$0.id.provisional && $0.recurring && $0.resolved > 10 && $0.missGames >= 4 &&
            $0.examples.contains { $0.grade == .miss && !$0.disputed && $0.moment.item.game.playedAt == nil }
        }
        guard !Task.isCancelled, let pattern else { return nil }
        return PracticeHabit(context: pattern.id, pool: MaterialPool(group[0]), decisions: pattern.resolved,
                             misses: pattern.misses, games: pattern.games, clock: group[0].timeControl,
                             approximateDates: dated == nil, reflection: HabitReflection(attempts, now: now))
    }
}
