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
                                     grade: Assessment.Grade?, verified: Set<Exercise>) -> Self {
            guard let job else { return .unknown }
            if let ending = job.ending(at: moment.ply) {
                // The two children have the opponent to move. A capture can be
                // the first covered board, so the root may have no table result.
                guard verified.contains(moment.id), let played = ending.played?.labOutcome.opposite else {
                    return .unknown
                }
                if played == .win { return .held }
                guard !reading.forced, ending.before?.labOutcome == .win || ending.best?.labOutcome.opposite == .win
                else { return .unknown }
                return .lost(Slip(moment: moment, time: reading.before, after: played == .draw ? .equal : .worse,
                                  grade: .miss, evaluation: "Win → \(played.rawValue)"))
            }

            // Both engine estimates must come from this choice's own review.
            guard job.mixed?[moment.ply]?.qualified?.exact != true,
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
        public let typeAtEntry: EndgameType?
        public let decisions: [Decision]
        public let slip: Slip?
        public let unconverted: Outcome?
        public var id: String { opening.id }

        fileprivate var queenGroup: EntryFilter? {
            queensAtEntry.map { $0 > 0 ? .queens : .queenless }
        }
    }

    public enum EntryFilter: Hashable, Sendable {
        case all, queens, queenless, type(EndgameType)

        public func includes(_ game: Example) -> Bool {
            switch self {
            case .all: true
            case .queens, .queenless: game.queenGroup == self
            case .type(let type): game.typeAtEntry == type
            }
        }
    }

    /// Games that actually reached the endgame, classified once on the first endgame board.
    public struct EntrySummary: Sendable {
        public fileprivate(set) var count = 0, better = 0, equal = 0, worse = 0, winsFromBetter = 0
        public var unconfirmed: Int { count - better - equal - worse }
        public var winRate: Double? {
            guard better >= 10 else { return nil }
            return Double(winsFromBetter) / Double(better)
        }

        fileprivate mutating func add(_ game: Example) {
            count += 1
            switch game.endBalance {
            case .better:
                better += 1
                if game.opening.result == .win { winsFromBetter += 1 }
            case .equal: equal += 1
            case .worse: worse += 1
            case nil: break
            }
        }
    }

    public struct Row: Identifiable, Sendable {
        public let opening: OpeningInsights.Row
        public fileprivate(set) var examples = [Example]()
        public fileprivate(set) var winsFromBetter = 0
        public fileprivate(set) var choices = 0, graded = 0, misses = 0
        fileprivate var entriesByGroup = [EntryFilter: EntrySummary]()
        fileprivate var gradedGames = 0

        public var id: String { opening.id }
        public func entries(_ filter: EntryFilter) -> EntrySummary { entriesByGroup[filter] ?? EntrySummary() }
        public var endgames: Int { entries(.all).count }
        public var endBetter: Int { entries(.all).better }
        public var endEqual: Int { entries(.all).equal }
        public var endWorse: Int { entries(.all).worse }
        public var endEvaluated: Int { endgames - entries(.all).unconfirmed }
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
            if let type = example.typeAtEntry, let queenGroup = example.queenGroup {
                entriesByGroup[.all, default: EntrySummary()].add(example)
                entriesByGroup[queenGroup, default: EntrySummary()].add(example)
                entriesByGroup[.type(type), default: EntrySummary()].add(example)
            }
            self.choices += choices
            self.misses += misses
            if !example.decisions.isEmpty { gradedGames += 1 }
            graded += example.decisions.count
        }

        static func inspect(_ example: OpeningInsights.Example, job: GameAnalysis?, practice: Practice,
                            verified: Set<Exercise>)
            -> (game: Example, choices: Int, misses: Int)? {
            let item = example.item
            let phases = item.game.phases
            let endgame = phases.endgameStart.map { GameMoment(item: item, ply: $0 - 1) }
            let endBalance = job.flatMap { OpeningInsights.balance(item, $0, practice, at: phases.endgameStart) }
            let entry = phases.endgameStart.map { item.game.positions[$0] }
            let queens = entry?.pieces.count { $0 == "Q" || $0 == "q" }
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
                    let edge = Outcome.edge(at: moment, reading: reading, job: review, grade: grade, verified: verified)
                    if following {
                        unconverted = edge
                        if case .held = edge { continue }
                        following = false
                    }
                    if middle, case let .lost(loss) = edge { slip = loss }
                }
            }
            let game = Example(opening: example, endgame: endgame, endBalance: endBalance, queensAtEntry: queens,
                               typeAtEntry: entry?.endgameType, decisions: decisions, slip: slip, unconverted: unconverted)
            return (game, choices, misses)
        }
    }

    public let rows: [Row]

    public init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, days: Int? = nil, side: BoardPerspective? = nil, now: Date = .now) async {
        let openings = await OpeningInsights(items: items, analyses: analyses, practice: practice,
                                             pool: pool, days: days, side: side, now: now)
        // Recheck once per game, including branches that enter the tables by capture.
        let totals = openings.rows.filter(\.isAll)
        let traced = totals.flatMap { row in
            row.examples.compactMap { $0.balance == .better && $0.result != .win ? $0.item : nil }
        }
        let verified = await EndgameTables.shared.confirmedChoices(items: traced, analyses: analyses, includeContinuations: true)
        var result = Dictionary(uniqueKeysWithValues: openings.rows.map { ($0.id, Row(opening: $0)) })
        // Each game appears in just one color total. Share its analysis with
        // the matching family, preserving newest-first order in both rows.
        for opening in totals {
            for example in opening.examples {
                if Task.isCancelled { rows = []; return }
                let job = analyses[example.id].flatMap { $0.gameID == example.id ? $0 : nil }
                guard let sample = Row.inspect(example, job: job, practice: practice, verified: verified) else {
                    rows = []
                    return
                }
                for id in [opening.id, example.familyID] {
                    result[id]?.add(sample.game, choices: sample.choices, misses: sample.misses)
                }
            }
        }
        rows = Task.isCancelled ? [] : openings.rows.compactMap { result[$0.id] }
    }
}
