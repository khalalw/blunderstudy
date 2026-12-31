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

        public init(phase: Skill? = nil, period: Period = .all) {
            self.phase = phase
            self.period = period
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

    /// ReportSnapshot runs this off the main thread. A draw includes all of a game's
    /// qualifying moves in both samples, preserving both their weight and their overlap.
    private static func compare(_ a: Sample, _ b: Sample, metric: Metric, games: Set<String>,
                                left: [String: Tally], right: [String: Tally]) -> Gap? {
        guard !Task.isCancelled, let x = a.value, let y = b.value else { return nil }
        let scale = metric == .loss ? 1.0 : 100.0
        let value = y * scale - x * scale
        guard left.count >= 20, right.count >= 20,
              x > 0, y > 0, x * scale < 100, y * scale < 100 else {
            return Gap(value: value, lower: nil, upper: nil)
        }

        // Keep games with no qualifying observations in the sampling frame.
        let pairs = games.sorted().map { (left[$0] ?? Tally(), right[$0] ?? Tally()) }
        var generator = TransferInterval.Generator()
        let rounds = 2_000
        var deltas = [Double]()
        deltas.reserveCapacity(rounds)
        while deltas.count < rounds {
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
            guard first.count > 0, second.count > 0 else { continue }
            deltas.append((second.sum / Double(second.count) - first.sum / Double(first.count)) * scale)
        }
        guard !Task.isCancelled else { return nil }
        // Match TransferInterval's nearest-rank 2.5th and 97.5th percentiles.
        deltas.sort()
        return Gap(value: value, lower: deltas[49], upper: deltas[1_949])
    }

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
                                                      phase: filter.phase, clock: filter.clock, now: now)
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
                                                    phase: filter.phase, clock: filter.clock, now: now)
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

        // Score ignores phase and clock even if another measure left them selected.
        sameSamples = a == b || (metric == .score && a.period == b.period && a.side == b.side && a.opening == b.opening)
        let first = filtered(a), second = sameSamples ? first : filtered(b)
        let firstIDs = Set(first.map(\.id)), secondIDs = Set(second.map(\.id))
        sharedGames = firstIDs.intersection(secondIDs).count
        var left = [String: Tally](), right = [String: Tally]()
        self.a = await summarize(first, a, &left)
        self.b = sameSamples ? self.a : await summarize(second, b, &right)
        gap = sameSamples ? nil : Self.compare(self.a, self.b, metric: metric, games: firstIDs.union(secondIDs),
                                               left: left, right: right)
    }
}
