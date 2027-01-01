import Foundation
import FSRS

public struct OpeningID: Codable, Hashable, Sendable {
    let pool: MaterialPool
    let key: String
}

struct Preparation: Codable, Sendable, Equatable {
    let move: String
    var card: Card?
    var latestRecall: TrainingContext?
}

public struct OpeningEntry: Identifiable, Sendable {
    public let id: OpeningID
    public let games: [GameMoment]
    public let prepared: Move?
    public let due: Date?
    public let drill: GameMoment?
    public internal(set) var misses = 0
    public internal(set) var afterOpening = [GameMoment]()
    var priority: Int { games.count + 2 * misses }
    public var example: GameMoment { games[0] }
    public var position: Position { example.position }
    public var path: [Move] { Array(example.item.game.moves.prefix(example.ply)) }
    public var notation: String { example.item.game.san.prefix(example.ply).joined(separator: " ") }

    public func visibleProblems(hidden: Set<String>) -> [GameMoment] {
        guard !hidden.isEmpty else { return afterOpening }
        return afterOpening.filter { !hidden.contains($0.position.practiceKey) }
    }

    public func ready(at date: Date) -> Bool {
        prepared != nil && drill != nil && (due ?? .distantPast) <= date
    }
}

/// Group by the resulting decision. Different move orders retain all their original links.
public struct OpeningCoverage: Sendable {
    public let entries: [OpeningEntry]

    public init(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, side: BoardPerspective, days: Int?, now: Date = .now) {
        var grouped = [OpeningID: [GameMoment]]()
        var seen = Set<String>()
        var earlyMisses = [String: GameMoment]()
        for item in games where item.side == side && MaterialPool(item) == pool {
            if Task.isCancelled { break }
            guard item.game.positions.first == Position(), seen.insert(item.game.id).inserted else { continue }
            if let finish = item.game.playedAt {
                guard finish <= now, days.map({ now.timeIntervalSince(finish) <= Double($0) * 86400 }) ?? true else { continue }
            } else if days != nil { continue }
            // Count a game once even if several of its first three decisions
            // beyond the opening went wrong. Keep the first link for review.
            if let start = item.game.phases.openingEnd, let job = analyses[item.id], job.gameID == item.id,
               let ply = item.playerPlies.lazy.filter({ $0 >= start }).prefix(3).first(where: {
                   job.grade(at: $0) == .miss && !practice.insightDisputed(.game(item.id, $0))
               }) {
                earlyMisses[item.id] = GameMoment(item: item, ply: ply)
            }
            var visited = Set<OpeningID>()
            for ply in item.game.moves.indices.prefix(20) where ply > 0 && item.game.positions[ply].turn == side {
                let position = item.game.positions[ply]
                let id = OpeningID(pool: pool, key: position.practiceKey)
                guard visited.insert(id).inserted, analyses[item.id]?.disputed(ply) != true else { continue }
                grouped[id, default: []].append(GameMoment(item: item, ply: ply))
            }
        }
        let manual = practice.schedule
        entries = grouped.compactMap { id, rows in
            guard rows[0].position.legalMoves.count > 1 else { return nil }
            let ordered = rows.sorted { ($0.ply, $0.item.id) < ($1.ply, $1.item.id) }
            let saved = practice.repertoire?[id]
            let candidate = ordered.first { row in
                row.item.automaticPractice || manual[row.id]?.manual == true
            }
            var entry = OpeningEntry(id: id, games: ordered, prepared: saved.flatMap { rows[0].position.parse($0.move) },
                                     due: saved?.card?.due, drill: candidate)
            entry.misses = ordered.count { $0.grade(in: analyses) == .miss && !practice.insightDisputed($0.id) }
            entry.afterOpening = ordered.compactMap { row in
                guard let miss = earlyMisses[row.item.id], row.ply < (row.item.game.phases.openingEnd ?? 0) else { return nil }
                return miss
            }
            return entry
        }.sorted {
            (-$0.games.count, $0.example.ply, $0.id.key) < (-$1.games.count, $1.example.ply, $1.id.key)
        }
    }

    /// A miss adds the weight of two more encounters. Chapter replies
    /// remain available to preview even without a separate drill response.
    public func rankedGaps(hidden: Set<String>) -> [OpeningEntry] {
        entries.filter { $0.prepared == nil && !$0.overlaps(hidden) }.sorted {
            return (-$0.priority, -$0.misses, $0.example.ply, $0.id.key) < (-$1.priority, -$1.misses, $1.example.ply, $1.id.key)
        }
    }

    public func due(at now: Date = .now) -> [OpeningEntry] {
        entries.filter { $0.ready(at: now) }.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }
}

public extension Practice {
    mutating func prepare(_ move: Move?, for entry: OpeningEntry) {
        guard let move else {
            repertoire?[entry.id] = nil
            return
        }
        guard entry.position.legalMoves.contains(move), repertoire?[entry.id]?.move != move.uci else { return }
        if repertoire == nil { repertoire = [:] }
        repertoire?[entry.id] = Preparation(move: move.uci)
    }

    /// Recall and chess quality are separate questions. Record recall once, even offline.
    @discardableResult
    mutating func recall(_ move: Move, for entry: OpeningEntry, now: Date = .now, context: TrainingContext? = nil) -> Bool {
        guard let row = entry.drill,
              row.item.automaticPractice || schedule[row.id]?.manual == true,
              var saved = repertoire?[entry.id], saved.move == entry.prepared?.uci,
              (saved.card?.due ?? .distantPast) <= now, entry.position.legalMoves.contains(move) else { return false }
        let old = saved.card ?? FSRSDefaults().createEmptyCard(now: now)
        let recalled = saved.move == move.uci
        guard var next = try? Self.scheduler.next(card: old, now: now, grade: recalled ? .good : .again).card else {
            return false
        }
        if !recalled {
            next.due = now.addingTimeInterval(86400)
            next.scheduledDays = 1
        }
        saved.card = next
        saved.latestRecall = context
        repertoire?[entry.id] = saved
        return true
    }

    internal mutating func pruneRepertoire(in games: [LibraryGame]) {
        guard let repertoire, !repertoire.isEmpty else { return }
        var remaining = Set<OpeningID>()
        for item in games where item.game.positions.first == Position() {
            let pool = MaterialPool(item)
            for i in item.game.moves.indices.prefix(20) where i > 0 && item.game.positions[i].turn == item.side {
                remaining.insert(OpeningID(pool: pool, key: item.game.positions[i].practiceKey))
            }
        }
        self.repertoire = repertoire.filter { remaining.contains($0.key) }
    }
}
