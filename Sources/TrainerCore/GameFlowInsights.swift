import Foundation

/// Follow the same games from the opening report through their later phases.
public struct GameFlowInsights: Sendable {
    public struct Decision: Identifiable, Sendable {
        public let moment: GameMoment
        public let missed: Bool
        public let time: Int?
        public var id: Exercise { moment.id }
    }

    public struct Slip: Identifiable, Sendable {
        public let moment: GameMoment
        public let time: Int?
        public let after: OpeningInsights.Balance
        public var id: Exercise { moment.id }
    }

    public struct Example: Identifiable, Sendable {
        public let opening: OpeningInsights.Example
        public let endgame: GameMoment?
        public let endBalance: OpeningInsights.Balance?
        public let decisions: [Decision]
        public let slip: Slip?
        public var id: String { opening.id }
    }

    public struct Row: Identifiable, Sendable {
        public let opening: OpeningInsights.Row
        public fileprivate(set) var examples = [Example]()
        public fileprivate(set) var winsFromBetter = 0
        public fileprivate(set) var choices = 0, graded = 0, misses = 0
        public fileprivate(set) var endgames = 0, endBetter = 0, endEqual = 0, endWorse = 0
        fileprivate var gradedGames = 0

        public var id: String { opening.id }
        public var endEvaluated: Int { endBetter + endEqual + endWorse }
        public var winRate: Double? {
            guard opening.better >= 10 else { return nil }
            return Double(winsFromBetter) / Double(opening.better)
        }
        public var missRate: Double? {
            guard SkillSummary.supportsRate(resolved: graded, distinctGames: gradedGames) else { return nil }
            return Double(misses) / Double(graded)
        }

        fileprivate mutating func add(_ example: OpeningInsights.Example, job: GameAnalysis?, practice: Practice) {
            if example.balance == .better && example.result == .win { winsFromBetter += 1 }

            let item = example.item
            let phases = item.game.phases
            let endgame = phases.endgameStart.map { GameMoment(item: item, ply: $0 - 1) }
            let endBalance = job.flatMap { OpeningInsights.balance(item, $0, practice, at: phases.endgameStart) }
            if endgame != nil { endgames += 1 }
            switch endBalance {
            case .better: endBetter += 1
            case .equal: endEqual += 1
            case .worse: endWorse += 1
            case nil: break
            }

            var decisions = [Decision]()
            var slip: Slip?
            if phases.middlegameStart != nil {
                for reading in TimeUse(item).readings where !reading.forced && phases.at(reading.id) == .middle {
                    if Task.isCancelled { return }
                    choices += 1
                    let moment = GameMoment(item: item, ply: reading.id)
                    guard let job, job.results[reading.id] != nil,
                          OpeningInsights.accepted(moment, job, practice) else { continue }
                    // Both sides of a change must come from this choice's own review.
                    // A small edge can disappear without a large enough loss to be a miss.
                    if slip == nil, OpeningInsights.estimate(moment, job, best: true) == .better,
                       let after = OpeningInsights.estimate(moment, job, best: false), after != .better {
                        slip = Slip(moment: moment, time: reading.before, after: after)
                    }
                    guard let grade = job.grade(at: reading.id) else { continue }
                    decisions.append(Decision(moment: moment, missed: grade == .miss, time: reading.before))
                    if grade == .miss { misses += 1 }
                }
            }
            if !decisions.isEmpty { gradedGames += 1 }
            graded += decisions.count
            examples.append(Example(opening: example, endgame: endgame, endBalance: endBalance,
                                    decisions: decisions, slip: slip))
        }
    }

    public let rows: [Row]

    public init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, days: Int? = nil, side: BoardPerspective? = nil, now: Date = .now) async {
        let openings = await OpeningInsights(items: items, analyses: analyses, practice: practice,
                                             pool: pool, days: days, side: side, now: now)
        var result = [Row]()
        for opening in openings.rows {
            var row = Row(opening: opening)
            for example in opening.examples {
                if Task.isCancelled { rows = []; return }
                let job = analyses[example.id].flatMap { $0.gameID == example.id ? $0 : nil }
                row.add(example, job: job, practice: practice)
            }
            result.append(row)
        }
        rows = Task.isCancelled ? [] : result
    }
}
