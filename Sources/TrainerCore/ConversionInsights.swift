import Foundation

/// Each question has its own first observed position in a completed game.
/// A game's result settles conversion and resilience, never a return to winning.
public struct ConversionInsights: Sendable {
    public enum Question: CaseIterable, Sendable {
        case conversion, resilience, recovery
    }

    public struct Clock: Hashable, Sendable {
        public let label: String
        let range: Range<Int>?

        public static func options(for pool: MaterialPool) -> [Self] {
            TimeInsights.Metric.remaining.bands(for: pool).map {
                Self(label: $0.label, range: $0.centiseconds)
            } + [Self(label: "Unknown time", range: nil)]
        }

        func includes(_ time: Int?) -> Bool {
            guard let time else { return range == nil }
            return range?.contains(time) == true
        }
    }

    public enum Result: String, Sendable {
        case win = "Win", draw = "Draw", loss = "Loss"

        init?(_ item: LibraryGame) {
            switch item.game.tags["Result"] {
            case "1-0": self = item.side == .white ? .win : .loss
            case "0-1": self = item.side == .black ? .win : .loss
            case "1/2-1/2": self = .draw
            default: return nil
            }
        }
    }

    public struct Example: Identifiable, Sendable {
        public let moment: GameMoment
        public let phase: Skill
        public let time: Int?
        public let result: Result
        public let success: Bool?
        public let regained: GameMoment?
        public var id: Exercise { moment.id }
    }

    public struct Row: Identifiable, Sendable {
        public let id: Question
        public let examples: [Example]
        public let successes: Int
        public let unknown: Int
        public var resolved: Int { examples.count - unknown }
        public var rate: Double? {
            guard resolved >= 10, id != .recovery || unknown * 5 <= examples.count else { return nil }
            return Double(successes) / Double(resolved)
        }
    }

    public private(set) var games = 0
    public private(set) var evaluated = 0
    public let rows: [Row]

    public init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, days: Int? = nil, side: BoardPerspective? = nil, phase: Skill? = nil,
                endgameType: EndgameType? = nil, clock: Clock? = nil, material: CompareInsights.Material? = nil,
                now: Date = .now) async {
        let sample = pool.insightGames(in: items, days: days, side: side, now: now)
        let verified = await EndgameTables.shared.confirmedChoices(items: sample, analyses: analyses, includeContinuations: true)
        var examples = [Question: [Example]]()
        for item in sample {
            if Task.isCancelled { break }
            guard let result = Result(item) else { continue }
            games += 1
            guard let job = analyses[item.id], job.gameID == item.id, !job.results.isEmpty else { continue }

            var winning, losing, slip: ClockReading?
            var regained: GameMoment?
            var gap = false
            var assessed = false
            for reading in TimeUse(item).readings {
                if Task.isCancelled { break }
                let ply = reading.id
                let moment = GameMoment(item: item, ply: ply)
                let balance = ConversionBalance.decision(in: item, analysis: job, ply: ply,
                                                          verified: verified.contains(moment.id))
                let phaseDisputed = practice.contested(.skill(item.game.phases.at(ply)), at: moment.id)
                let conversionDisputed = practice.contested(.conversion, at: moment.id)
                if let before = balance.before, !phaseDisputed, !(before == .winning && conversionDisputed) {
                    assessed = true
                    if before == .losing, losing == nil { losing = reading }
                    if before == .winning, winning == nil { winning = reading }
                }

                if slip != nil {
                    if phaseDisputed || conversionDisputed || balance.winningForRecovery == nil {
                        gap = true
                    } else if balance.winningForRecovery == true, regained == nil {
                        regained = moment
                    }
                } else if winning != nil, !reading.forced, !phaseDisputed, !conversionDisputed,
                          balance.before == .winning || balance.before == .edge,
                          let after = balance.after, after == .equal || after == .worse || after == .losing {
                    // A win can shrink to a smaller edge before the move that gives it up.
                    slip = reading
                }
                if regained != nil && losing != nil { break }
            }
            if assessed { evaluated += 1 }

            // Filter only after fixing the first occurrence. Later turns can
            // prove a recovery even outside the selected position filters.
            func add(_ question: Question, _ reading: ClockReading?, _ success: Bool?, recovery: GameMoment? = nil) {
                guard let reading, clock?.includes(reading.before) != false else { return }
                let moment = GameMoment(item: item, ply: reading.id)
                guard moment.matches(phase: phase, endgameType: endgameType, material: material) else { return }
                let stage = item.game.phases.at(reading.id)
                examples[question, default: []].append(Example(moment: moment, phase: stage, time: reading.before,
                                                              result: result, success: success, regained: recovery))
            }
            add(.conversion, winning, result == .win)
            add(.resilience, losing, result != .loss)
            add(.recovery, slip, regained != nil ? true : (gap ? nil : false), recovery: regained)
        }
        rows = Question.allCases.map { question in
            let games = examples[question] ?? []
            return Row(id: question, examples: games, successes: games.count { $0.success == true },
                       unknown: games.count { $0.success == nil })
        }
    }
}
