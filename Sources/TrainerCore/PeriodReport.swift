import Foundation

public enum ReportPeriod: String, CaseIterable, Sendable {
    case week = "Weekly", month = "Monthly"

    public func interval(containing date: Date, calendar: Calendar = .current) -> DateInterval {
        calendar.dateInterval(of: self == .week ? .weekOfYear : .month, for: date)!
    }
}

/// Half-open calendar windows. Keep the full game history for the novelty check.
public struct PeriodReport: Sendable {
    public let games: [LibraryGame]
    public let undated: Int
    public let skills: SkillReport
    public var recurringThemes: [DecisionPattern] { skills.patterns.filter(\.recurring) }
    public let practiced: [DecisionContext]
    public let firstTries: [Attempt]
    public let retention: [Attempt]
    public let later: [LaterDecisions]
    public let transfer: TransferReport
    package let comparison: LaterComparison?

    public init(games all: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, window: DateInterval, now: Date = .now, confirmedEndings: Set<Exercise> = []) {
        func includes(_ date: Date) -> Bool { date >= window.start && date < window.end && date <= now }
        var seen = Set<String>()
        let scope = all.filter { MaterialPool($0) == pool && seen.insert($0.game.id).inserted }
        let index = Dictionary(scope.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        undated = scope.filter { $0.game.playedAt == nil }.count
        games = scope.filter { $0.game.playedAt.map(includes) == true }
        skills = SkillReport(items: games, analyses: analyses, practice: practice, confirmedEndings: confirmedEndings)
        var first = Set<UUID>()
        var counts = [DecisionContext: Int]()
        for row in practice.measurements?.records ?? [] where row.pool == pool {
            if Task.isCancelled { break }
            guard let answer = row.answer, case let .exercise(exercise) = row.origin else { continue }
            if row.priorFamily == false, row.unaided, row.scheduled != true { first.insert(answer) }
            // Only feedback the player actually saw can supply a theme.
            guard let date = row.gradedFeedback, includes(date), let skills = row.skills,
                  case let .game(id, ply) = exercise, index[id] != nil,
                  analyses[id]?.disputed(ply) == false, !practice.insightDisputed(exercise) else { continue }
            for context in skills { counts[context, default: 0] += 1 }
        }
        practiced = counts.keys.sorted { lhs, rhs in
            if lhs.isPhase != rhs.isPhase { return rhs.isPhase }
            return (-(counts[lhs] ?? 0), lhs.title) < (-(counts[rhs] ?? 0), rhs.title)
        }
        let answers = practice.attempts.reversed().filter { attempt in
            guard includes(attempt.submitted), attempt.score != nil,
                  attempt.puzzle?.retry != true, case let .game(id, ply) = attempt.exercise,
                  let game = index[id], game.game.moves.indices.contains(ply),
                  analyses[id]?.disputed(ply) != true, !practice.insightDisputed(attempt.exercise) else { return false }
            return true
        }
        firstTries = answers.filter { first.contains($0.id) && $0.hint == nil && $0.wasDueReview != true }
        retention = answers.filter { $0.wasDueReview == true }
        transfer = TransferReport(games: all, analyses: analyses, practice: practice,
                                  pool: pool, now: now, laterWindow: window)
        later = [
            LaterDecisions.defense(transfer, practice: practice, through: min(window.end, now)),
            LaterDecisions.checks(games: all, analyses: analyses, practice: practice,
                                  pool: pool, window: window, now: now)
        ].compactMap { $0 }
        comparison = later.compactMap { LaterComparison($0, practice: practice, analyses: analyses) }
            .max { $0.finished < $1.finished }
    }

    /// Give the player one next step. A small number of examples can be
    /// useful for practice without qualifying as a recurring theme.
    public var nextPractice: (title: String, moments: [GameMoment])? {
        for skill in later where !skill.missesAfterRecall.isEmpty {
            return (skill.id.title, skill.missesAfterRecall)
        }
        if let theme = recurringThemes.first {
            return (theme.id.title, theme.examples.filter { !$0.disputed && $0.grade == .miss }.map(\.moment))
        }
        let missed = skills.groups.prefix(3).flatMap(\.examples).filter { $0.grade == .miss }
        guard !missed.isEmpty else { return nil }
        return ("Missed moves", missed.map(\.moment))
    }
}
