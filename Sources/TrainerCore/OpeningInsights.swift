import Foundation

private extension Game {
    // Include the decision that ends the opening, even if it was the last move played.
    var openingMoves: Range<Int> { 0..<(phases.openingEnd ?? moves.count) }
}

/// Compare each player's position when the game first leaves the opening.
public struct OpeningInsights: Sendable {
    public enum Balance: String, Sendable {
        case better = "Better", equal = "Equal", worse = "Worse"

        fileprivate init(_ band: ReviewBalance) {
            switch band {
            case .worse: self = .worse
            case .equal: self = .equal
            case .slight, .clear, .winning: self = .better
            }
        }
    }

    public struct RepeatedMiss: Identifiable, Sendable {
        public let example: GameMoment
        public let games: Int
        public var id: Exercise { example.id }
    }

    public struct Example: Identifiable, Sendable {
        public let item: LibraryGame
        public let result: ConversionInsights.Result
        public let balance: Balance?
        let familyID: String
        public var id: String { item.id }
        public var endedEarly: Bool { item.game.phases.openingEnd == nil }
        public var review: GameMoment? {
            item.game.openingMoves.last.map { GameMoment(item: item, ply: $0) }
        }
    }

    public struct Row: Identifiable, Sendable {
        public let name: String
        public let side: BoardPerspective
        public let path: [Move]
        public let isAll: Bool
        public fileprivate(set) var examples = [Example]()
        public fileprivate(set) var wins = 0, draws = 0
        public fileprivate(set) var better = 0, equal = 0, worse = 0, short = 0
        public fileprivate(set) var choices = 0, misses = 0
        package fileprivate(set) var decisions = [GameMoment]()
        public var graded: Int { decisions.count }
        public fileprivate(set) var recurring = [RepeatedMiss]()
        fileprivate var gradedGames = 0

        public var id: String { isAll ? side.rawValue : side.rawValue + "|" + name }
        public var games: Int { examples.count }
        public var evaluated: Int { better + equal + worse }
        public var score: Double? {
            guard games >= 10 else { return nil }
            return (Double(wins) + Double(draws) / 2) / Double(games)
        }
        public var betterRate: Double? {
            guard evaluated >= 10 else { return nil }
            return Double(better) / Double(evaluated)
        }
        public var worseRate: Double? {
            guard evaluated >= 10 else { return nil }
            return Double(worse) / Double(evaluated)
        }
        public var missRate: Double? {
            guard SkillSummary.supportsRate(resolved: graded, distinctGames: gradedGames) else { return nil }
            return Double(misses) / Double(graded)
        }

        fileprivate mutating func add(_ example: Example, choices: Int, decisions: [GameMoment], misses: Int) {
            examples.append(example)
            switch example.result {
            case .win: wins += 1
            case .draw: draws += 1
            case .loss: break
            }
            if example.endedEarly { short += 1 }
            switch example.balance {
            case .better: better += 1
            case .equal: equal += 1
            case .worse: worse += 1
            case nil: break
            }
            self.choices += choices
            self.decisions.append(contentsOf: decisions)
            self.misses += misses
            if !decisions.isEmpty { gradedGames += 1 }
        }
    }

    public let rows: [Row]

    public init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, days: Int? = nil, side: BoardPerspective? = nil, now: Date = .now) async {
        let games = pool.insightGames(in: items, days: days, side: side, now: now).filter {
            $0.game.positions.first == Position() && ConversionInsights.Result($0) != nil
        }
        var groups = [String: Row]()
        var repeats = [Miss: Occurrences]()
        for item in games {
            if Task.isCancelled { rows = []; return }
            guard let result = ConversionInsights.Result(item) else { continue }
            let game = item.game
            let (name, path) = Self.opening(game)
            let family = Row(name: name, side: item.side, path: path, isAll: false)
            let all = Row(name: item.side == .white ? "White total" : "Black total",
                          side: item.side, path: [], isAll: true)
            let job = analyses[item.id].flatMap { $0.gameID == item.id ? $0 : nil }
            let balance = job.flatMap { Self.balance(item, $0, practice, at: game.phases.openingEnd) }
            let example = Example(item: item, result: result, balance: balance, familyID: family.id)
            Self.add(example, job, practice, family: family, all: all, groups: &groups, repeats: &repeats)
        }
        for count in repeats.values where count.games >= 3 {
            for (key, moment) in count.examples {
                groups[key]?.recurring.append(RepeatedMiss(example: moment, games: count.games))
            }
        }
        for key in groups.keys {
            groups[key]?.recurring.sort {
                (-$0.games, $0.example.ply, $0.example.item.id) < (-$1.games, $1.example.ply, $1.example.item.id)
            }
        }
        let totals = BoardPerspective.allCases.compactMap { groups[$0.rawValue] }
        let families = groups.values.filter { !$0.isAll }.sorted { (-$0.games, $0.name, $0.id) < (-$1.games, $1.name, $1.id) }
        rows = totals + families
    }

    private struct Miss: Hashable {
        let side: BoardPerspective
        let position: String
        let move: Move
    }

    // Count across opening families, but link to a game in the selected family.
    private struct Occurrences {
        var games = 0
        var examples = [String: GameMoment]()

        mutating func record(_ moment: GameMoment, family: String, all: String) {
            games += 1
            if examples[family] == nil { examples[family] = moment }
            if examples[all] == nil { examples[all] = moment }
        }
    }

    private static func add(_ example: Example, _ job: GameAnalysis?, _ practice: Practice,
                            family: Row, all: Row, groups: inout [String: Row], repeats: inout [Miss: Occurrences]) {
        let item = example.item
        let game = item.game
        var seen = Set<Miss>()
        var choices = 0, misses = 0
        var decisions = [GameMoment]()
        for ply in game.openingMoves where game.positions[ply].turn == item.side {
            let board = game.positions[ply]
            guard board.legalMoves.count > 1 else { continue }
            choices += 1
            let moment = GameMoment(item: item, ply: ply)
            guard let job, job.results[ply] != nil, let grade = job.grade(at: ply),
                  accepted(moment, job, practice) else { continue }
            decisions.append(moment)
            guard grade == .miss else { continue }
            misses += 1
            let miss = Miss(side: item.side, position: board.practiceKey, move: game.moves[ply])
            guard seen.insert(miss).inserted else { continue }
            repeats[miss, default: Occurrences()].record(moment, family: family.id, all: all.id)
        }
        for row in [family, all] {
            groups[row.id, default: row].add(example, choices: choices, decisions: decisions, misses: misses)
        }
    }

    static func opening(_ game: Game) -> (String, [Move]) {
        // Full-game tags and cached names may describe a variation reached much later.
        for ply in (0...game.openingMoves.upperBound).reversed() {
            guard let label = OpeningNames.byPosition[game.positions[ply].referenceKey] else { continue }
            let name = label.components(separatedBy: " · ").last ?? label
            let family = String(name.prefix { $0 != ":" })
            return (family, Array(game.moves.prefix(ply)))
        }
        return ("Other openings", [])
    }

    static func accepted(_ moment: GameMoment, _ job: GameAnalysis, _ practice: Practice) -> Bool {
        guard !job.disputed(moment.ply) else { return false }
        let phase = moment.item.game.phases.at(moment.ply)
        return !moment.ours || !practice.contested(.skill(phase), at: moment.id)
    }

    /// Both phase transitions use the same evidence on the first board of the new phase.
    static func balance(_ item: LibraryGame, _ job: GameAnalysis, _ practice: Practice, at end: Int?) -> Balance? {
        guard let end, end > 0 else { return nil }
        let last = GameMoment(item: item, ply: end - 1)
        guard accepted(last, job, practice) else { return nil }
        if let played = estimate(last, job, best: false) { return played }

        // A player-only review starts on this same board if the opponent ended the phase.
        // Its best score is already from our perspective and precedes our actual choice.
        guard !last.ours, item.game.moves.indices.contains(end) else { return nil }
        let next = GameMoment(item: item, ply: end)
        guard accepted(next, job, practice) else { return nil }
        return estimate(next, job, best: true)
    }

    static func estimate(_ moment: GameMoment, _ job: GameAnalysis, best: Bool) -> Balance? {
        guard let result = job.reportMove(at: moment.ply)?.assessment,
              result.playedLine.first == moment.item.game.moves[moment.ply].uci,
              result.exactReview != true, let scores = result.scores, scores.valid else { return nil }
        let first = best ? scores.earlyBest : scores.earlyPlayed
        let last = best ? scores.best : scores.played
        guard abs(first - last) <= 300 else { return nil }

        let early, late: Balance
        if let evidence = result.reviewEvidence {
            guard evidence.valid else { return nil }
            func classify(_ standing: ReviewStanding) -> Balance {
                let score = best ? standing.best : standing.played
                let sign = moment.ours ? 1 : -1
                if let mate = score.mate { return mate * sign > 0 ? .better : .worse }
                return Balance(ReviewBalance(centipawns: (score.centipawns ?? 0) * sign))
            }
            early = classify(evidence.early)
            late = classify(evidence.late)
        } else {
            guard scores.usable else { return nil }
            early = Balance(ReviewBalance(expected: moment.ours ? first : 2000 - first))
            late = Balance(ReviewBalance(expected: moment.ours ? last : 2000 - last))
        }
        // Keep the original test for an edge. The deeper search separates equal from worse.
        return (early == .better) == (late == .better) ? late : nil
    }
}
