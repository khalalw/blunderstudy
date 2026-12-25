import Foundation

/// Seconds, with a Fischer increment after each move.
public struct SparringTimeControl: Equatable, Sendable {
    public let base: Int
    public let increment: Int

    public init?(base: Int, increment: Int) {
        guard (1...10_800).contains(base), (0...60).contains(increment) else { return nil }
        self.base = base
        self.increment = increment
    }

    var budget: Double { Double(base + 40 * increment) }
    var speed: Int {
        switch budget {
        case ..<150: 0
        case ..<480: 1
        case ..<1000: 2
        default: 3
        }
    }
}

/// Only the board before the decision and the last played move are visible.
/// A recapture is an available reply, independently of the move eventually selected.
struct TimingContext: Sendable {
    let move: Int
    let forced: Bool
    let inCheck: Bool
    let recapture: Bool
    let options: Int

    init(board: Position, previous: Position?, last: Move?) {
        move = board.fullmoveNumber
        let legal = board.legalMoves
        forced = legal.count == 1
        inCheck = board.inCheck
        options = legal.count < 12 ? 0 : (legal.count < 28 ? 1 : 2)
        if let last, let previous,
           previous.pieces[last.to] != " " ||
           (previous.pieces[last.from].lowercased() == "p" && last.from % 8 != last.to % 8) {
            recapture = legal.contains { $0.to == last.to }
        } else { recapture = false }
    }

    init(_ game: Game, ply: Int) {
        self.init(board: game.positions[ply], previous: ply > 0 ? game.positions[ply - 1] : nil,
                  last: ply > 0 ? game.moves[ply - 1] : nil)
    }
}

/// A transient, local sample of clock charges. No identifiers or positions are retained.
public struct SparringTiming: Sendable {
    private struct Key: Hashable {
        let speed: Int
        let pressure: Int
        var phase: Int?
        var forced: Bool?
        var recapture: Bool?
        var check: Bool?
        var options: Int?

        static func groups(_ context: TimingContext, _ control: SparringTimeControl, _ seconds: Double) -> [Key] {
            let share = seconds / Double(control.base)
            var key = Key(speed: control.speed, pressure: share <= 0.2 ? 0 : (share <= 0.6 ? 1 : 2),
                          phase: context.move <= 10 ? 0 : (context.move <= 25 ? 1 : 2),
                          forced: context.forced, recapture: context.recapture, check: context.inCheck, options: context.options)
            var keys = [key]
            key.options = nil
            keys.append(key)
            key.check = nil
            keys.append(key)
            key.recapture = nil
            keys.append(key)
            key.phase = nil
            keys.append(key)
            return keys
        }
    }

    private struct Group: Sendable {
        var charges = [Double]()
        var lastGame = -1
        var games = 0
    }

    private var groups = [Key: Group]()
    private var typicalRating: Int?

    static func opponent(_ item: LibraryGame) -> (SparringTimeControl, [ClockReading], Int?)? {
        let tags = item.game.tags
        // Even an incomplete sparring header makes human timing uncertain.
        guard !tags.keys.contains(where: { $0.lowercased().hasSuffix("sparring") }),
              item.game.lichess?.humanPlayers != false,
              !item.hasProgramTag,
              !["White", "Black"].contains(where: { tags[$0]?.lowercased().hasPrefix("lichess ai level ") == true }),
              let raw = TimeUse.control(item.game),
              let control = SparringTimeControl(base: raw.base / 100, increment: raw.increment / 100)
        else { return nil }
        let other = LibraryGame(game: item.game, side: item.side == .white ? .black : .white, imported: item.imported)
        let rows = TimeUse(other, includeForced: true).readings.filter { $0.charged != nil }
        guard !rows.isEmpty else { return nil }
        let rating = Int(tags[other.side == .white ? "WhiteElo" : "BlackElo"] ?? "")
        return (control, rows, rating)
    }

    public init(games: [LibraryGame]) {
        var ratings = [Int]()
        for (index, item) in games.enumerated() {
            if Task.isCancelled { return }
            guard let (control, rows, rating) = Self.opponent(item) else { continue }
            if let rating, (100...4000).contains(rating) { ratings.append(rating) }
            for row in rows {
                guard let charge = row.charged, let before = row.before else { continue }
                let context = TimingContext(item.game, ply: row.id)
                let normalized = Double(charge) / 100 / control.budget
                for key in Key.groups(context, control, Double(before) / 100) {
                    if groups[key]?.lastGame != index {
                        groups[key, default: Group()].games += 1
                        groups[key]?.lastGame = index
                    }
                    groups[key]?.charges.append(normalized)
                }
            }
        }
        if !ratings.isEmpty { typicalRating = ratings.sorted()[ratings.count / 2] }
    }

    func sample<R: RandomNumberGenerator>(_ context: TimingContext, control: SparringTimeControl,
                                           remaining: Double, rating: Int, using rng: inout R) -> Double {
        for key in Key.groups(context, control, remaining) {
            guard let group = groups[key], group.games >= 3, group.charges.count >= 12,
                  let draw = group.charges.randomElement(using: &rng) else { continue }
            return draw * control.budget
        }
        return PublicSparringTimes.sample(base: control.base, increment: control.increment,
                                           rating: typicalRating ?? rating, move: context.move,
                                           remaining: remaining, using: &rng)
    }

    public func delay<R: RandomNumberGenerator>(line: LabLine, control: SparringTimeControl,
                                               remaining: Duration, rating: Int, using rng: inout R) -> Duration {
        let context = TimingContext(board: line.board, previous: line.boards.dropLast().last, last: line.moves.last)
        let parts = remaining.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        return .seconds(sample(context, control: control, remaining: seconds, rating: rating, using: &rng))
    }
}
