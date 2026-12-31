import Foundation

/// Both samples share a game group, a library revision and one time boundary.
public struct CompareInsights: Sendable {
    public enum Metric: String, CaseIterable, Sendable {
        case misses = "Miss rate"
        case loss = "Win chances lost"
        case conversion = "Conversion"
        case tactics = "Fully punished replies"
        case score = "Game score"
    }

    public enum Period: String, CaseIterable, Sendable {
        case all = "All time"
        case week = "Last 7 days", priorWeek = "Prior 7 days"
        case month = "Last 30 days", priorMonth = "Prior 30 days"
        case quarter = "Last 90 days", priorQuarter = "Prior 90 days"

        func includes(_ game: Game, now: Date) -> Bool {
            let days: Int
            switch self {
            case .all: return true
            case .week, .priorWeek: days = 7
            case .month, .priorMonth: days = 30
            case .quarter, .priorQuarter: days = 90
            }
            let current = game.played(inLast: days, now: now)
            switch self {
            case .priorWeek, .priorMonth, .priorQuarter:
                return !current && game.played(inLast: 2 * days, now: now)
            default: return current
            }
        }
    }

    public struct Filter: Hashable, Sendable {
        public var period = Period.all
        public var side: BoardPerspective?
        public var opening: String?
        public var phase: Skill?
        public var clock: ConversionInsights.Clock?

        public init(phase: Skill? = nil) { self.phase = phase }
    }

    public struct Example: Identifiable, Sendable {
        public let moment: GameMoment
        public let label: String
        public let time: Int?
        public let loss: Double?
        public let missed: Bool
        public var id: Exercise { moment.id }

        init(_ moment: GameMoment, _ label: String, time: Int? = nil, loss: Double? = nil, missed: Bool = false) {
            self.moment = moment
            self.label = label
            self.time = time
            self.loss = loss
            self.missed = missed
        }
    }

    public struct Sample: Sendable {
        public let games: Int
        public let examples: [Example]
        public let value: Double?
        public let counts: String
        public let coverage: String
    }

    public let a, b: Sample
    public let sharedGames: Int

    public static func families(in items: [LibraryGame], pool: MaterialPool) -> [String] {
        var names = Set<String>()
        for item in items where MaterialPool(item) == pool && item.game.positions.first == Position() {
            if Task.isCancelled { break }
            names.insert(OpeningInsights.opening(item.game).0)
        }
        return names.sorted()
    }

    public init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, metric: Metric, a: Filter, b: Filter, now: Date = .now) async {
        let games = pool.insightGames(in: items, days: nil, side: nil, now: now)
            .filter { ConversionInsights.Result($0) != nil }
        func filtered(_ filter: Filter) -> [LibraryGame] {
            games.filter { item in
                guard !Task.isCancelled, filter.side == nil || filter.side == item.side,
                      filter.period.includes(item.game, now: now) else { return false }
                guard let family = filter.opening else { return true }
                return item.game.positions.first == Position() && OpeningInsights.opening(item.game).0 == family
            }
        }

        func summarize(_ items: [LibraryGame], _ filter: Filter) async -> Sample {
            let count = items.count
            switch metric {
            case .score:
                // Results belong to whole games. A position filter cannot select a result.
                var wins = 0, draws = 0
                let examples = items.compactMap { item -> Example? in
                    guard let result = ConversionInsights.Result(item) else { return nil }
                    if result == .win { wins += 1 }
                    if result == .draw { draws += 1 }
                    guard let ply = item.game.moves.indices.last else { return nil }
                    return Example(GameMoment(item: item, ply: ply), result.rawValue)
                }
                let points = Double(wins) + Double(draws) / 2
                return Sample(games: count, examples: examples, value: count >= 10 ? points / Double(count) : nil,
                              counts: "\(wins) W · \(draws) D · \(count - wins - draws) L",
                              coverage: "\(count) results · \(count - examples.count) without moves")
            case .conversion:
                let report = await ConversionInsights(items: items, analyses: analyses, practice: practice, pool: pool,
                                                      phase: filter.phase, clock: filter.clock, now: now)
                guard let row = report.rows.first(where: { $0.id == .conversion }) else {
                    return Sample(games: count, examples: [], value: nil, counts: "No winning positions", coverage: "")
                }
                let examples = row.examples.map { Example($0.moment, $0.result.rawValue, time: $0.time) }
                return Sample(games: count, examples: examples, value: row.rate,
                              counts: "\(row.successes) wins from \(row.resolved) winning positions",
                              coverage: "\(report.evaluated) games with evaluations")
            case .tactics:
                let report = await TacticalInsights(items: items, analyses: analyses, practice: practice, pool: pool,
                                                    phase: filter.phase, clock: filter.clock, now: now)
                let row = report.yourReplies
                let examples = row.examples.compactMap { example -> Example? in
                    guard let reply = example.reply, example.effect?.classified == true else { return nil }
                    return Example(reply, example.outcome.label, time: example.time)
                }
                return Sample(games: count, examples: examples, value: row.fullRate,
                              counts: "\(row.full) of \(row.resolved) replies",
                              coverage: "\(report.reviewedBothSides) games reviewed on both sides · \(row.unknown) unclear · \(row.noChance) with no real chance · \(row.forced + row.absent) forced or absent")
            case .misses, .loss:
                var examples = [Example]()
                var distinct = Set<String>()
                var total = 0, misses = 0, disputed = 0
                var sum = 0.0
                for item in items {
                    if Task.isCancelled { break }
                    let job = analyses[item.id]
                    for reading in TimeUse(item).discretionary {
                        let ply = reading.id
                        let phase = item.game.phases.at(ply)
                        guard filter.phase == nil || filter.phase == phase,
                              filter.clock?.includes(reading.before) != false else { continue }
                        total += 1
                        let moment = GameMoment(item: item, ply: ply)
                        guard let job, job.gameID == item.id, let move = job.results[ply] else { continue }
                        guard !job.disputed(ply), !practice.contested(.skill(phase), at: moment.id) else {
                            disputed += 1
                            continue
                        }
                        guard let grade = job.grade(at: ply) else { continue }
                        var loss: Double?
                        if metric == .loss {
                            let result = move.assessment
                            guard result.exactReview != true, !job.hasEnding(at: ply),
                                  let pair = result.reviewEvidence, pair.valid,
                                  result.scores?.stableValues == true else { continue }
                            let points = min(pair.early.loss, pair.late.loss)
                            sum += points
                            loss = points
                        }
                        distinct.insert(item.id)
                        if grade == .miss { misses += 1 }
                        examples.append(Example(moment, grade.rawValue, time: reading.before, loss: loss, missed: grade == .miss))
                    }
                }
                let n = examples.count
                let enough = SkillSummary.supportsRate(resolved: n, distinctGames: distinct.count)
                let value = enough ? (metric == .loss ? sum : Double(misses)) / Double(n) : nil
                let counts = metric == .loss ? "\(n) measured choices" : "\(misses) misses in \(n) choices"
                return Sample(games: count, examples: examples, value: value, counts: counts,
                              coverage: "\(distinct.count) games used · \(total - n - disputed) ungraded or unmeasured · \(disputed) disputed")
            }
        }

        let first = filtered(a), second = filtered(b)
        sharedGames = Set(first.map(\.id)).intersection(second.map(\.id)).count
        self.a = await summarize(first, a)
        self.b = a == b ? self.a : await summarize(second, b)
    }
}
