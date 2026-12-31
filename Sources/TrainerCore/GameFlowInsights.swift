import Foundation

private extension ReviewStanding {
    /// Both values already have the mover's sign, including Black's moves.
    /// Use the unflipped, two-decimal format so +0.51 and +0.49 stay distinct.
    var moverComparison: String? {
        guard let top = best.forWhite(mover: .white), let actual = played.forWhite(mover: .white) else { return nil }
        return "\(top.label) → \(actual.label)"
    }
}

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
        public let grade: Assessment.Grade?
        public let evaluation: String?
        public var phase: Skill { moment.item.game.phases.at(moment.ply) }
        public var id: Exercise { moment.id }
    }

    public enum Outcome: Sendable {
        case held, unknown
        indirect case lost(Slip)

        fileprivate static func edge(at moment: GameMoment, reading: ClockReading, job: GameAnalysis?,
                                     grade: Assessment.Grade?) -> Self {
            // Both sides of a change must come from this choice's own review.
            // An exact verdict can supersede the grade on a saved engine review.
            // It cannot establish both sides of the same half-pawn comparison.
            guard let job, !job.hasEnding(at: moment.ply), job.mixed?[moment.ply]?.qualified?.exact != true,
                  job.episode(at: moment.ply)?.exact != true,
                  OpeningInsights.estimate(moment, job, best: true) == .better,
                  let after = OpeningInsights.estimate(moment, job, best: false) else { return .unknown }
            if after == .better { return .held }
            guard !reading.forced else { return .unknown }
            let evaluation = job.results[moment.ply]?.assessment.reviewEvidence?.late.moverComparison
            return .lost(Slip(moment: moment, time: reading.before, after: after, grade: grade, evaluation: evaluation))
        }
    }

    public struct Example: Identifiable, Sendable {
        public let opening: OpeningInsights.Example
        public let endgame: GameMoment?
        public let endBalance: OpeningInsights.Balance?
        public let queensAtEntry: Int?
        public let decisions: [Decision]
        public let slip: Slip?
        public let unconverted: Outcome?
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

        fileprivate mutating func add(_ example: Example, choices: Int, misses: Int) {
            examples.append(example)
            if example.opening.balance == .better && example.opening.result == .win { winsFromBetter += 1 }
            if example.endgame != nil { endgames += 1 }
            switch example.endBalance {
            case .better: endBetter += 1
            case .equal: endEqual += 1
            case .worse: endWorse += 1
            case nil: break
            }
            self.choices += choices
            self.misses += misses
            if !example.decisions.isEmpty { gradedGames += 1 }
            graded += example.decisions.count
        }

        fileprivate static func inspect(_ example: OpeningInsights.Example, job: GameAnalysis?, practice: Practice)
            -> (game: Example, choices: Int, misses: Int)? {
            let item = example.item
            let phases = item.game.phases
            let endgame = phases.endgameStart.map { GameMoment(item: item, ply: $0 - 1) }
            let endBalance = job.flatMap { OpeningInsights.balance(item, $0, practice, at: phases.endgameStart) }
            let queens = phases.endgameStart.map { ply in
                item.game.positions[ply].pieces.count { $0 == "Q" || $0 == "q" }
            }
            var choices = 0, misses = 0
            var decisions = [Decision]()
            var slip: Slip?
            var following = example.balance == .better && example.result != .win
            // Without a subsequent player turn we cannot establish a hold.
            var unconverted: Outcome? = following ? .unknown : nil
            if let start = phases.openingEnd {
                for reading in TimeUse(item).readings where reading.id >= start {
                    if Task.isCancelled { return nil }
                    let middle = phases.at(reading.id) == .middle
                    if !middle && !following { break }
                    if reading.forced && !following { continue }
                    let moment = GameMoment(item: item, ply: reading.id)
                    let review = job.flatMap {
                        $0.results[reading.id] != nil && OpeningInsights.accepted(moment, $0, practice) ? $0 : nil
                    }
                    let grade = review?.grade(at: reading.id)
                    if middle && !reading.forced {
                        choices += 1
                        if let grade {
                            decisions.append(Decision(moment: moment, missed: grade == .miss, time: reading.before))
                            if grade == .miss { misses += 1 }
                        }
                    }
                    // A gap ends the trace of the opening edge. The broader list
                    // can still show the first observed loss of a later advantage.
                    guard following || slip == nil else { continue }
                    let edge = Outcome.edge(at: moment, reading: reading, job: review, grade: grade)
                    if following {
                        unconverted = edge
                        if case .held = edge { continue }
                        following = false
                    }
                    if middle, case let .lost(loss) = edge { slip = loss }
                }
            }
            let game = Example(opening: example, endgame: endgame, endBalance: endBalance, queensAtEntry: queens,
                               decisions: decisions, slip: slip, unconverted: unconverted)
            return (game, choices, misses)
        }
    }

    public let rows: [Row]

    public init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, days: Int? = nil, side: BoardPerspective? = nil, now: Date = .now) async {
        let openings = await OpeningInsights(items: items, analyses: analyses, practice: practice,
                                             pool: pool, days: days, side: side, now: now)
        var result = Dictionary(uniqueKeysWithValues: openings.rows.map { ($0.id, Row(opening: $0)) })
        // Each game appears in just one color total. Share its analysis with
        // the matching family, preserving newest-first order in both rows.
        for opening in openings.rows where opening.isAll {
            for example in opening.examples {
                if Task.isCancelled { rows = []; return }
                let job = analyses[example.id].flatMap { $0.gameID == example.id ? $0 : nil }
                guard let sample = Row.inspect(example, job: job, practice: practice) else { rows = []; return }
                for id in [opening.id, example.familyID] {
                    result[id]?.add(sample.game, choices: sample.choices, misses: sample.misses)
                }
            }
        }
        rows = Task.isCancelled ? [] : openings.rows.compactMap { result[$0.id] }
    }
}
