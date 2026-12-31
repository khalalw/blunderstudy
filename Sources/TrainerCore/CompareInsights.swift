import Foundation

/// Both samples share a game group, a library revision and one time boundary.
public struct CompareInsights: Sendable {
    public enum Metric: String, CaseIterable, Sendable {
        case misses = "Miss rate"
        case loss = "Win chances lost"
        case conversion = "Conversion"
        case tactics = "Fully punished replies"
        case score = "Game score"

        fileprivate var pointScale: Double { self == .loss ? 1 : 100 }

        fileprivate func supportsRange(_ value: Double, contributors: Int) -> Bool {
            contributors >= 20 && value > 0 && value * pointScale < 100
        }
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
        public var phase: Skill? {
            didSet { if phase != .end { selectedType = nil } }
        }
        private var selectedType: EndgameType?
        public var endgameType: EndgameType? {
            get { selectedType }
            set { selectedType = phase == .end ? newValue : nil }
        }
        public var clock: ConversionInsights.Clock?
        public var material: Material?
        public var opponent: Opponent?

        public init(phase: Skill? = nil, endgameType: EndgameType? = nil, period: Period = .all,
                    material: Material? = nil, opponent: Opponent? = nil) {
            self.phase = phase
            self.endgameType = endgameType
            self.period = period
            self.material = material
            self.opponent = opponent
        }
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
    package let sameSamples: Bool
    package let gap: Gap?

    /// B minus A in percentage points, including when the measure is already in points.
    package struct Gap: Equatable, Sendable {
        package enum Assessment: Sendable { case tooFew, chance, likely }
        package let value: Double
        package let lower, upper: Double?

        package var assessment: Assessment {
            guard let lower, let upper else { return .tooFew }
            return lower <= 0 && upper >= 0 ? .chance : .likely
        }
    }

    private struct Tally {
        var sum = 0.0
        var count = 0

        mutating func add(_ value: Double) {
            sum += value
            count += 1
        }
    }

    private static func compare(_ a: Sample, _ b: Sample, metric: Metric, games: Set<String>,
                                left: [String: Tally], right: [String: Tally]) -> Gap? {
        guard !Task.isCancelled, let x = a.value, let y = b.value else { return nil }
        let value = y * metric.pointScale - x * metric.pointScale
        guard metric.supportsRange(x, contributors: left.count), metric.supportsRange(y, contributors: right.count) else {
            return Gap(value: value, lower: nil, upper: nil)
        }
        guard let range = bootstrap(games, right, relativeTo: left, scale: metric.pointScale) else { return nil }
        return Gap(value: value, lower: range.lower, upper: range.upper)
    }

    /// Each draw adds one whole game. Trends estimate one sample in its original units.
    /// A comparison subtracts the same draws in the other sample and reports the gap in points.
    private static func bootstrap(_ games: Set<String>, _ right: [String: Tally],
                                  relativeTo left: [String: Tally]? = nil, scale: Double = 1)
        -> (lower: Double, upper: Double)? {
        guard !Task.isCancelled else { return nil }
        // Keep games with no qualifying observations in the sampling frame.
        let pairs = games.sorted().map { (left?[$0] ?? Tally(), right[$0] ?? Tally()) }
        var generator = TransferInterval.Generator()
        let rounds = 2_000
        var estimates = [Double]()
        estimates.reserveCapacity(rounds)
        while estimates.count < rounds {
            guard !Task.isCancelled else { return nil }
            var first = Tally(), second = Tally()
            for _ in pairs.indices {
                let (l, r) = pairs[Int.random(in: pairs.indices, using: &generator)]
                first.sum += l.sum
                first.count += l.count
                second.sum += r.sum
                second.count += r.count
            }
            // Redraw the entire round if a sample happened to get no observations.
            guard second.count > 0, left == nil || first.count > 0 else { continue }
            let baseline = first.count == 0 ? 0 : first.sum / Double(first.count)
            estimates.append((second.sum / Double(second.count) - baseline) * scale)
        }
        guard !Task.isCancelled else { return nil }
        // Match TransferInterval's nearest-rank 2.5th and 97.5th percentiles.
        estimates.sort()
        return (estimates[49], estimates[1_949])
    }

    public static func families(in items: [LibraryGame], pool: MaterialPool) -> [String] {
        var names = Set<String>()
        for item in items where MaterialPool(item) == pool && item.game.positions.first == Position() {
            if Task.isCancelled { break }
            names.insert(OpeningInsights.opening(item.game).0)
        }
        return names.sorted()
    }

    private struct Population {
        let games: [LibraryGame]
        let analyses: [String: GameAnalysis]
        let practice: Practice
        let pool: MaterialPool
        let metric: Metric
        let now: Date

        init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
             pool: MaterialPool, metric: Metric, now: Date) {
            games = pool.insightGames(in: items, days: nil, side: nil, now: now)
                .filter { ConversionInsights.Result($0) != nil }
            self.analyses = analyses
            self.practice = practice
            self.pool = pool
            self.metric = metric
            self.now = now
        }

        func filtered(_ filter: Filter) -> [LibraryGame] {
            games.filter { item in
                guard !Task.isCancelled, filter.side == nil || filter.side == item.side,
                      filter.period.includes(item.game, now: now),
                      filter.opponent?.includes(item) != false else { return false }
                guard let family = filter.opening else { return true }
                return item.game.positions.first == Position() && OpeningInsights.opening(item.game).0 == family
            }
        }

        func summarize(_ items: [LibraryGame], _ filter: Filter, _ tallies: inout [String: Tally]) async -> Sample {
            let count = items.count
            switch metric {
            case .score:
                // Results belong to whole games. A position filter cannot select a result.
                var wins = 0, draws = 0
                let examples = items.compactMap { item -> Example? in
                    guard let result = ConversionInsights.Result(item) else { return nil }
                    if result == .win { wins += 1 }
                    if result == .draw { draws += 1 }
                    tallies[item.id, default: Tally()].add(result == .win ? 1 : result == .draw ? 0.5 : 0)
                    guard let ply = item.game.moves.indices.last else { return nil }
                    return Example(GameMoment(item: item, ply: ply), result.rawValue)
                }
                let points = Double(wins) + Double(draws) / 2
                return Sample(games: count, examples: examples, value: count >= 10 ? points / Double(count) : nil,
                              counts: "\(wins) W · \(draws) D · \(count - wins - draws) L",
                              coverage: "\(count) results · \(count - examples.count) without moves")
            case .conversion:
                let report = await ConversionInsights(items: items, analyses: analyses, practice: practice, pool: pool,
                                                      phase: filter.phase, endgameType: filter.endgameType,
                                                      clock: filter.clock, material: filter.material, now: now)
                guard let row = report.rows.first(where: { $0.id == .conversion }) else {
                    return Sample(games: count, examples: [], value: nil, counts: "No winning positions", coverage: "")
                }
                let examples = row.examples.map { example in
                    tallies[example.moment.item.id, default: Tally()].add(example.success == true ? 1 : 0)
                    return Example(example.moment, example.result.rawValue, time: example.time)
                }
                return Sample(games: count, examples: examples, value: row.rate,
                              counts: "\(row.successes) wins from \(row.resolved) winning positions",
                              coverage: "\(report.evaluated) games with evaluations")
            case .tactics:
                let report = await TacticalInsights(items: items, analyses: analyses, practice: practice, pool: pool,
                                                    phase: filter.phase, endgameType: filter.endgameType,
                                                    clock: filter.clock, material: filter.material, now: now)
                let row = report.yourReplies
                let examples = row.examples.compactMap { example -> Example? in
                    guard let reply = example.reply, example.effect?.classified == true else { return nil }
                    tallies[reply.item.id, default: Tally()].add(example.effect == .full ? 1 : 0)
                    return Example(reply, example.outcome.label, time: example.time)
                }
                return Sample(games: count, examples: examples, value: row.fullRate,
                              counts: "\(row.full) of \(row.resolved) replies",
                              coverage: "\(tallies.count) games used · \(report.reviewedBothSides) games reviewed on both sides · \(row.unknown) unclear · \(row.noChance) with no real chance · \(row.forced + row.absent) forced or absent")
            case .misses, .loss:
                var examples = [Example]()
                var total = 0, misses = 0, disputed = 0
                var sum = 0.0
                for item in items {
                    if Task.isCancelled { break }
                    let job = analyses[item.id]
                    for reading in TimeUse(item).discretionary {
                        let ply = reading.id
                        let moment = GameMoment(item: item, ply: ply)
                        guard filter.clock?.includes(reading.before) != false,
                              moment.matches(phase: filter.phase, endgameType: filter.endgameType,
                                             material: filter.material) else { continue }
                        total += 1
                        guard let job, job.gameID == item.id, let move = job.results[ply] else { continue }
                        let phase = item.game.phases.at(ply)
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
                        tallies[item.id, default: Tally()].add(loss ?? (grade == .miss ? 1 : 0))
                        if grade == .miss { misses += 1 }
                        examples.append(Example(moment, grade.rawValue, time: reading.before, loss: loss, missed: grade == .miss))
                    }
                }
                let n = examples.count
                let enough = SkillSummary.supportsRate(resolved: n, distinctGames: tallies.count)
                let value = enough ? (metric == .loss ? sum : Double(misses)) / Double(n) : nil
                let counts = metric == .loss ? "\(n) measured choices" : "\(misses) misses in \(n) choices"
                return Sample(games: count, examples: examples, value: value, counts: counts,
                              coverage: "\(tallies.count) games used · \(total - n - disputed) ungraded or unmeasured · \(disputed) disputed")
            }
        }
    }

    public init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, metric: Metric, a: Filter, b: Filter, now: Date = .now) async {
        let population = Population(items: items, analyses: analyses, practice: practice, pool: pool, metric: metric, now: now)
        // Score ignores turn filters even if another measure left them selected.
        let sameGames = a.period == b.period && a.side == b.side && a.opening == b.opening && a.opponent == b.opponent
        sameSamples = a == b || (metric == .score && sameGames)
        let first = population.filtered(a), second = sameGames ? first : population.filtered(b)
        let firstIDs = Set(first.map(\.id)), secondIDs = sameGames ? firstIDs : Set(second.map(\.id))
        sharedGames = firstIDs.intersection(secondIDs).count
        var left = [String: Tally](), right = [String: Tally]()
        self.a = await population.summarize(first, a, &left)
        self.b = sameSamples ? self.a : await population.summarize(second, b, &right)
        gap = sameSamples ? nil : Self.compare(self.a, self.b, metric: metric, games: firstIDs.union(secondIDs),
                                               left: left, right: right)
    }

    package struct Trends: Sendable {
        package struct Point: Identifiable, Sendable {
            package let interval: DateInterval
            package let sample: Sample
            package let contributors: Int
            package let lower, upper: Double?
            package var id: Date { interval.start }
        }

        package let points: [Point]
        package let undated: Int

        package init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                     pool: MaterialPool, metric: Metric, filter: Filter, period: ReportPeriod,
                     now: Date = .now, calendar: Calendar = .current) async {
            let population = Population(items: items, analyses: analyses, practice: practice,
                                        pool: pool, metric: metric, now: now)
            var filter = filter
            filter.period = .all
            let games = population.filtered(filter)
            undated = games.count { $0.game.playedAt == nil }

            // The population is newest first, excludes future games and puts undated games last.
            // Consume each dated game once, keeping the calendar boundaries half-open.
            var remaining = games[...]
            var cursor = now
            var series = [Point]()
            for _ in 0..<(period == .week ? 12 : 6) {
                if Task.isCancelled { break }
                let interval = period.interval(containing: cursor, calendar: calendar)
                let group = remaining.prefix { item in
                    guard let date = item.game.playedAt else { return false }
                    return interval.start <= date && date < interval.end
                }
                remaining = remaining.dropFirst(group.count)
                cursor = interval.start.addingTimeInterval(-1)
                var tallies = [String: Tally]()
                let sample = await population.summarize(Array(group), filter, &tallies)
                let range: (lower: Double, upper: Double)?
                if let value = sample.value, metric.supportsRange(value, contributors: tallies.count) {
                    range = CompareInsights.bootstrap(Set(group.map(\.id)), tallies)
                } else {
                    range = nil
                }
                series.append(Point(interval: interval, sample: sample, contributors: tallies.count,
                                    lower: range?.lower, upper: range?.upper))
            }
            points = Task.isCancelled ? [] : Array(series.reversed())
        }
    }
}
