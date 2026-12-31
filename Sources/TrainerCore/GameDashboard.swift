import Foundation

extension Game {
    func played(inLast days: Int?, now: Date) -> Bool {
        guard let end = playedAt else { return days == nil }
        return end <= now && (days.map { now.timeIntervalSince(end) <= Double($0) * 86400 } ?? true)
    }
}

/// A description of completed games. Practice attempts never enter these totals.
public struct GameDashboard: Sendable {
    /// Descriptive totals only. Skills and Transfer still use exact MaterialPool keys.
    public enum Scope: Hashable, Sendable {
        case all
        case player(source: String, name: String)
        case sparring

        public var label: String {
            switch self {
            case .all: "All my games"
            case let .player(source, name): "\(source) · \(name)"
            case .sparring: "Sparring"
            }
        }

        private static func source(of item: LibraryGame) -> Self {
            if item.isSparring { return .sparring }
            let pool = MaterialPool(item)
            return .player(source: pool.source, name: pool.player)
        }

        public static func options(in games: [LibraryGame]) -> [Self] {
            var players = Set(games.map(source(of:)))
            let sparring = players.remove(.sparring) != nil
            var options: [Self] = players.isEmpty ? [] : [.all]
            if players.count > 1 { options += players.sorted { $0.label < $1.label } }
            if sparring { options.append(.sparring) }
            return options
        }

        fileprivate func includes(_ item: LibraryGame) -> Bool {
            switch self {
            case .all: !item.isSparring
            case .sparring: item.isSparring
            case .player: Self.source(of: item) == self
            }
        }
    }

    public let items: [LibraryGame]
    public let undated: Int
    public let wins: Int
    public let draws: Int
    public let losses: Int
    public let history: MaterialHistory
    public let protected: [MaterialRow]
    public let exposed: [MaterialRow]
    public let uncertain: [MaterialRow]
    public let disputed: [MaterialRow]
    public var resolved: Int { protected.count + exposed.count }

    public init(games: [LibraryGame], analyses: [String: GameAnalysis], pool: MaterialPool,
                days: Int?, now: Date = .now) {
        self.init(group: games.filter { MaterialPool($0) == pool }, analyses: analyses, days: days, now: now)
    }

    public init(games: [LibraryGame], analyses: [String: GameAnalysis], scope: Scope = .all,
                days: Int? = nil, now: Date = .now) {
        self.init(group: games.filter(scope.includes), analyses: analyses, days: days, now: now)
    }

    private init(group: [LibraryGame], analyses: [String: GameAnalysis], days: Int?, now: Date) {
        undated = group.filter { $0.game.playedAt == nil }.count
        items = group.filter { $0.game.played(inLast: days, now: now) }
            .sorted { ($0.game.playedAt ?? .distantPast) > ($1.game.playedAt ?? .distantPast) }
        wins = items.filter { $0.game.tags["Result"] == ($0.side == .white ? "1-0" : "0-1") }.count
        losses = items.filter { $0.game.tags["Result"] == ($0.side == .white ? "0-1" : "1-0") }.count
        draws = items.filter { $0.game.tags["Result"] == "1/2-1/2" }.count
        history = MaterialHistory(items: items, analyses: analyses)
        protected = history.rows.filter { !$0.disputed && $0.review.outcome == .protected }
        exposed = history.rows.filter { !$0.disputed && $0.review.outcome == .exposed }
        uncertain = history.rows.filter { !$0.disputed && !$0.review.resolved }
        disputed = history.rows.filter(\.disputed)
    }
}
