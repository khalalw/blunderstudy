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
    public let retention: [Attempt]
    public let transfer: TransferReport

    public init(games all: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, window: DateInterval, now: Date = .now, confirmedEndings: Set<Exercise> = []) {
        func includes(_ date: Date) -> Bool { date >= window.start && date < window.end && date <= now }
        var seen = Set<String>()
        let scope = all.filter { MaterialPool($0) == pool && seen.insert($0.game.id).inserted }
        let index = Dictionary(scope.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        undated = scope.filter { $0.game.playedAt == nil }.count
        games = scope.filter { $0.game.playedAt.map(includes) == true }
        skills = SkillReport(items: games, analyses: analyses, practice: practice, confirmedEndings: confirmedEndings)
        retention = practice.attempts.reversed().filter { attempt in
            guard includes(attempt.submitted), attempt.wasDueReview == true, attempt.score != nil,
                  attempt.puzzle?.retry != true, case let .game(id, ply) = attempt.exercise,
                  let game = index[id], game.game.moves.indices.contains(ply),
                  analyses[id]?.disputed(ply) != true else { return false }
            return true
        }
        transfer = TransferReport(games: all, analyses: analyses, practice: practice,
                                  pool: pool, now: now, laterWindow: window)
    }
}
