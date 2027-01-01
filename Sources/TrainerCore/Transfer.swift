import Foundation

/// One registration per pool at the first displayed, graded defense exercise.
struct TransferAnchor: Codable, Sendable, Equatable {
    let pool: MaterialPool
    let feedback: Date
    let source: Exercise
    let detector: Int
    let engine: String
    var baseline: Set<String>
    var known: Set<String>
    let attemptID: UUID
    let coverage: Int
    var profile: AnalysisProfile?
    var budgets: [Int]?
    // Method 1 matches the search profile and budgets. Method 2 also
    // counts dated Lab board views when determining prior exposure.
    var method: Int?
}

extension LibraryGame {
    var hasProgramTag: Bool {
        ["WhiteTitle", "BlackTitle", "WhiteType", "BlackType"].contains {
            ["bot", "program", "computer"].contains(game.tags[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "")
        }
    }

    var transferEligible: Bool {
        guard synced, automaticPractice, game.lichess?.humanPlayers != false,
              game.tags["WhiteBerserk"] == nil, game.tags["BlackBerserk"] == nil,
              let start = game.startedAt, let finish = game.finishedAt,
              start < finish, game.positions.first == Position(), game.tags["TimeControl"] != nil,
              !hasProgramTag else { return false }
        return true
    }
}

public extension Practice {
    func hasBaseline(_ pool: MaterialPool) -> Bool {
        registrations?.contains(where: { $0.pool == pool && $0.detector == MaterialReview.version }) == true
    }

    mutating func sawFeedback(_ id: UUID, games: [LibraryGame], analyses: [String: GameAnalysis], now: Date = .now) {
        guard let attempt = attempts.last(where: { $0.id == id }), attempt.submitted <= now,
              attempt.pair?.guided != true, attempt.assessment?.stable == true, attempt.assessment?.grade != nil,
              case let .game(gameID, ply) = attempt.exercise,
              let item = games.first(where: { $0.id == gameID }), item.transferEligible,
              let job = analyses[gameID], !job.disputed(ply), let row = job.results[ply],
              let review = row.assessment.material, review.detector == MaterialReview.version, review.resolved
        else { return }
        let pool = MaterialPool(item)
        // Reopening an answer that already established an earlier detector's
        // baseline is not a new exposure under the current detector.
        guard !hasBaseline(pool), registrations?.contains(where: { $0.attemptID == id }) != true else { return }
        let baseline = games.filter { other in
            guard other.transferEligible, MaterialPool(other) == pool, let end = other.game.finishedAt else { return false }
            return end <= now && end >= now.addingTimeInterval(-90 * 86400) && other.imported <= now
        }
        if registrations == nil { registrations = [] }
        registrations?.append(TransferAnchor(pool: pool, feedback: now, source: attempt.exercise,
            detector: review.detector, engine: row.engine, baseline: Set(baseline.map(\.id)),
            known: Set(games.map(\.id)), attemptID: id,
            coverage: MaterialHistory(items: baseline, analyses: analyses).complete,
            profile: row.assessment.searchProfile, budgets: row.assessment.comparisonBudgets, method: 2))
    }
}

/// A picker groups equivalent clocks. Comparisons keep each account, site and
/// exact clock separate, including when a previous registration is disputed.
public struct TransferGroup: Identifiable, Sendable {
    public let pool: MaterialPool
    public var id: MaterialPool { pool }
    public var clock: String { LibraryGame.clockLabel(pool.control, source: pool.source) }
    public let registered: Bool
    public let games: Int

    public static func available(in games: [LibraryGame], practice: Practice) -> [Self] {
        let registered = Set((practice.registrations ?? []).filter { $0.detector == MaterialReview.version }.map(\.pool))
        var counts = [MaterialPool: Int]()
        var seen = Set<String>()
        for item in games where seen.insert(item.game.id).inserted {
            if Task.isCancelled { return [] }
            let pool = MaterialPool(item)
            if item.transferEligible {
                counts[pool, default: 0] += 1
            } else if registered.contains(pool), counts[pool] == nil {
                counts[pool] = 0
            }
        }
        return counts.map { Self(pool: $0.key, registered: registered.contains($0.key), games: $0.value) }
            .sorted {
                if $0.pool.control == $1.pool.control { return $0.pool.label < $1.pool.label }
                return $0.pool.control.localizedStandardCompare($1.pool.control) == .orderedAscending
            }
    }

    public static func matching(_ groups: [Self], control: String?) -> [Self] {
        guard let control else { return groups }
        return groups.filter { $0.pool.control == control }
    }
}

public struct TransferPeriod: Sendable {
    public internal(set) var items = [LibraryGame]()
    public internal(set) var complete = 0
    public internal(set) var rows = [MaterialRow]()
    public internal(set) var repeats = [MaterialRow]()
    public internal(set) var excluded = 0
    public var resolved: Int { rows.filter { $0.review.resolved }.count }
    public var saves: Int { rows.filter { $0.review.outcome == .protected }.count }
    public var uncertain: Int { rows.count - resolved }
    public var distinct: Int { Set(rows.filter { $0.review.resolved }.map { $0.item.id }).count }
    public var enough: Bool {
        resolved >= 30 && distinct >= 20 && complete * 10 >= items.count * 9 && uncertain * 10 <= rows.count
    }
}

/// A descriptive ledger, deliberately without a causal or directional estimate.
public struct TransferReport: Sendable {
    private(set) var method: Int?
    private(set) var source: GameMoment?
    private(set) var answerID: UUID?
    public var includesLabViews: Bool { method == 2 }
    public private(set) var before = TransferPeriod()
    public private(set) var later = TransferPeriod()
    public private(set) var feedback: Date?
    public private(set) var coverageAtStart = 0
    public private(set) var excludedGames = 0
    public private(set) var trained = 0
    public private(set) var invalidated = false
    public private(set) var interval: TransferInterval?
    public private(set) var windowComplete = false

    public init(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, now: Date = .now, laterWindow: DateInterval? = nil) {
        guard let anchor = practice.registrations?.first(where: { $0.pool == pool && $0.detector == MaterialReview.version }) else { return }
        method = anchor.method
        feedback = anchor.feedback
        coverageAtStart = anchor.coverage
        guard case let .game(source, ply) = anchor.source,
              let job = analyses[source], !job.disputed(ply),
              let original = job.results[ply], original.engine == anchor.engine,
              anchor.method == nil || (original.assessment.searchProfile == anchor.profile &&
                original.assessment.comparisonBudgets == anchor.budgets),
              original.assessment.material?.resolved == true, original.assessment.material?.detector == anchor.detector,
              !practice.insightDisputed(anchor.source),
              let item = games.first(where: { $0.id == source && $0.transferEligible && MaterialPool($0) == pool }),
              item.game.moves.indices.contains(ply), item.game.positions[ply].turn == item.side
        else { invalidated = true; return }

        self.source = GameMoment(item: item, ply: ply)
        answerID = anchor.attemptID
        let byID = games.indexed
        var history = TransferExposure(games: byID, practice: practice, includesLabViews: includesLabViews)
        var excluded = Set<String>()
        for attempt in practice.attempts {
            if Task.isCancelled { return }
            if case let .game(id, index) = attempt.exercise, let game = byID[id], MaterialPool(game) == pool,
               attempt.submitted >= anchor.feedback || attempt.id == anchor.attemptID,
               let review = analyses[id]?.results[index]?.assessment.material,
               review.detector == anchor.detector, review.resolved,
               analyses[id]?.disputed(index) == false, attempt.assessment?.grade != nil { trained += 1 }
        }
        let cutoff = anchor.feedback.addingTimeInterval(90 * 86400)
        windowComplete = now >= cutoff && laterWindow == nil
        var visited = Set<String>()
        for item in games.sorted(by: TransferExposure.earlier) {
            if Task.isCancelled { return }
            guard visited.insert(item.game.id).inserted else { continue }
            let end = item.game.finishedAt ?? item.imported
            let start = item.game.startedAt ?? end
            let baseline = anchor.baseline.contains(item.id)
            let matches = MaterialPool(item) == pool
            // Filter the reported games only. Earlier boards still determine familiarity.
            let inWindow = laterWindow.map { end >= $0.start && end < $0.end } ?? true
            let eligible = matches && item.transferEligible && end <= now && (baseline || inWindow) &&
                (baseline ? end <= anchor.feedback : start > anchor.feedback && end <= cutoff)
            if matches && inWindow && !eligible { excluded.insert(item.id) }
            var period = TransferPeriod()
            var prior = Set<String>()
            let analysis = analyses[item.id]
            var checks = 0
            let knownAt = !anchor.known.contains(item.id) && end <= anchor.feedback ? item.imported : end
            for index in item.playerPlies {
                let familiar = history.record(item.game.positions[index], start: start, knownAt: knownAt, prior: &prior)
                guard eligible, let result = analysis?.results[index], result.engine == anchor.engine,
                      anchor.method == nil || (result.assessment.searchProfile == anchor.profile &&
                        result.assessment.comparisonBudgets == anchor.budgets),
                      let review = result.assessment.material, review.detector == anchor.detector else { continue }
                checks += 1
                guard !review.targets.isEmpty, review.outcome != .neutral else { continue }
                if analysis?.disputed(index) == true || review.example == nil ||
                    practice.insightDisputed(.game(item.id, index)) {
                    period.excluded += 1
                    continue
                }
                let row = MaterialRow(item: item, ply: index, review: review, disputed: false)
                if familiar { period.repeats.append(row) } else { period.rows.append(row) }
            }
            if eligible {
                period.items = [item]
                period.complete = checks > 0 && checks == item.playerPlies.count ? 1 : 0
                if baseline { before.add(period) } else { later.add(period) }
            }
        }
        excludedGames = excluded.count
        if windowComplete && (anchor.method == 1 || anchor.method == 2) {
            interval = TransferInterval(before: before, later: later)
        }
    }
}

private extension TransferPeriod {
    mutating func add(_ game: Self) {
        items += game.items
        complete += game.complete
        rows += game.rows
        repeats += game.repeats
        excluded += game.excluded
    }
}

struct TransferExposure {
    private var firstSeen = [String: Date]()
    private let changedAt: Date?

    static func earlier(_ lhs: LibraryGame, _ rhs: LibraryGame) -> Bool {
        (lhs.game.startedAt ?? lhs.imported, lhs.id) < (rhs.game.startedAt ?? rhs.imported, rhs.id)
    }

    init(games byID: [String: LibraryGame], practice: Practice, includesLabViews: Bool) {
        // Track the first known exposure across clocks, practice and imported games.
        changedAt = practice.changedVisits.first?.displayed
        for observation in practice.measurements?.records ?? [] {
            guard let at = observation.events.first(where: { $0.kind == .displayed })?.at else { continue }
            firstSeen[observation.board] = min(firstSeen[observation.board] ?? .distantFuture, at)
        }
        for view in practice.measurements?.studyViews ?? [] {
            firstSeen[view.board] = min(firstSeen[view.board] ?? .distantFuture, view.at)
        }
        if includesLabViews {
            for view in practice.lab.views ?? [] {
                if Task.isCancelled { return }
                guard let key = view.practiceKey else { continue }
                firstSeen[key] = min(firstSeen[key] ?? .distantFuture, view.at)
            }
        }
        for reveal in practice.measurements?.reveals ?? [] {
            firstSeen[reveal.board] = min(firstSeen[reveal.board] ?? .distantFuture, reveal.at)
        }
        for attempt in practice.attempts {
            if Task.isCancelled { return }
            guard let decision = Decision(attempt.exercise, library: byID) else { continue }
            let key = decision.position.practiceKey
            firstSeen[key] = min(firstSeen[key] ?? .distantFuture, attempt.submitted)
        }
    }

    mutating func record(_ board: Position, start: Date, knownAt: Date, prior: inout Set<String>) -> Bool {
        let key = board.practiceKey
        let related = changedAt.map { $0 <= start && board.needsTables &&
            ChangedPosition.families.contains(board.labFamily) } ?? false
        let familiar = related || (firstSeen[key] ?? .distantFuture) <= start || !prior.insert(key).inserted
        firstSeen[key] = min(firstSeen[key] ?? .distantFuture, knownAt)
        return familiar
    }
}
