import Foundation

extension MaterialPool {
    func insightGames(in items: [LibraryGame], days: Int?, side: BoardPerspective?, now: Date) -> [LibraryGame] {
        var seen = Set<String>()
        return items.filter {
            (side == nil || $0.side == side) && MaterialPool($0) == self &&
                $0.game.played(inLast: days, now: now) && seen.insert($0.game.id).inserted
        }.sorted { ($0.game.playedAt ?? .distantPast, $0.id) > ($1.game.playedAt ?? .distantPast, $1.id) }
    }
}

/// Descriptive counts for one pool and period. Each played choice counts once,
/// including repeated positions, even when it belongs to multiple skill themes.
public struct TimeInsights: Sendable {
    public enum Metric: String, CaseIterable, Sendable {
        case remaining = "Time left"
        case spent = "Time spent"

        func bands(for pool: MaterialPool) -> [(label: String, centiseconds: Range<Int>)] {
            switch self {
            case .remaining:
                let longer = (TimeUse.controlSeconds(pool.control)?.base ?? 0) > 300
                let upper = longer
                    ? [("5 min or more", 30_000..<Int.max), ("2 to under 5 min", 12_000..<30_000)]
                    : [("2 min or more", 12_000..<Int.max)]
                return upper + [("1 to under 2 min", 6_000..<12_000), ("30 to under 60 s", 3_000..<6_000),
                                ("10 to under 30 s", 1_000..<3_000), ("Under 10 s", 0..<1_000)]
            case .spent:
                return [("Under 1 s", 0..<100), ("1 to under 3 s", 100..<300),
                        ("3 to under 10 s", 300..<1_000), ("10 to under 30 s", 1_000..<3_000),
                        ("30 s or more", 3_000..<Int.max)]
            }
        }
    }

    public struct Example: Identifiable, Sendable {
        public let moment: GameMoment
        public let missed: Bool
        public let time: Int
        public var id: Exercise { moment.id }
    }

    public struct Bucket: Identifiable, Sendable {
        public let id: Int
        public let label: String
        public let examples: [Example]
        public let games: Int
        public let misses: Int
        public var count: Int { examples.count }
        public var rate: Double? {
            guard SkillSummary.supportsRate(resolved: count, distinctGames: games) else { return nil }
            return Double(misses) / Double(count)
        }
    }

    public let games: Int
    public private(set) var missingClock = 0
    public private(set) var disputed = 0
    public private(set) var ungraded = 0
    public let buckets: [Bucket]
    public var graded: Int { buckets.reduce(0) { $0 + $1.count } }
    public var total: Int { graded + missingClock + disputed + ungraded }

    public init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, days: Int? = nil, side: BoardPerspective? = nil, phase: Skill? = nil,
                metric: Metric, now: Date = .now) {
        let distinct = pool.insightGames(in: items, days: days, side: side, now: now)
        games = distinct.count
        let bands = metric.bands(for: pool)
        var rows = Array(repeating: [Example](), count: bands.count)
        for item in distinct {
            if Task.isCancelled { break }
            let job = analyses[item.id].flatMap { $0.gameID == item.id ? $0 : nil }
            for reading in TimeUse(item).discretionary.reversed() {
                let ply = reading.id
                let moment = GameMoment(item: item, ply: ply)
                let stage = TacticalProbe.phase(moment.position, ply: ply)
                guard phase == nil || stage == phase else { continue }
                // A valid pre-move clock can survive a missing final increment.
                guard let time = metric == .remaining ? reading.before : reading.charged,
                      let index = bands.firstIndex(where: { $0.centiseconds.contains(time) }) else {
                    missingClock += 1
                    continue
                }
                if job?.disputed(ply) == true || practice.contested(.skill(stage), at: moment.id) {
                    disputed += 1
                    continue
                }
                guard let job, job.results[ply] != nil, let grade = job.grade(at: ply) else {
                    ungraded += 1
                    continue
                }
                rows[index].append(Example(moment: moment, missed: grade == .miss, time: time))
            }
        }
        buckets = bands.indices.map { index in
            let examples = rows[index]
            return Bucket(id: index, label: bands[index].label, examples: examples,
                          games: Set(examples.lazy.map { $0.moment.item.id }).count,
                          misses: examples.count(where: \.missed))
        }
    }
}
