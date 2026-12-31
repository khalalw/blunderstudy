import Foundation

private extension Game {
    // Include the decision that ends the opening, even if it was the last move played.
    var openingMoves: Range<Int> { 0..<(phases.openingEnd ?? moves.count) }
}

/// Compare each player's position when the game first leaves the opening.
public struct OpeningInsights: Sendable {
    public struct RepeatedMiss: Identifiable, Sendable {
        public let example: GameMoment
        public let games: Int
        public var id: Exercise { example.id }
    }

    public struct Example: Identifiable, Sendable {
        public let item: LibraryGame
        public let result: ConversionInsights.Result
        public let better: Bool?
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
        public fileprivate(set) var examples = [Example]()
        public fileprivate(set) var wins = 0, draws = 0
        public fileprivate(set) var evaluated = 0, better = 0, short = 0
        public fileprivate(set) var choices = 0, graded = 0, misses = 0
        public fileprivate(set) var recurring = [RepeatedMiss]()
        fileprivate var gradedGames = 0

        public var id: String { side.rawValue + "|" + name }
        public var games: Int { examples.count }
        public var score: Double? {
            guard games >= 10 else { return nil }
            return (Double(wins) + Double(draws) / 2) / Double(games)
        }
        public var betterRate: Double? {
            guard evaluated >= 10 else { return nil }
            return Double(better) / Double(evaluated)
        }
        public var missRate: Double? {
            guard SkillSummary.supportsRate(resolved: graded, distinctGames: gradedGames) else { return nil }
            return Double(misses) / Double(graded)
        }
    }

    public let rows: [Row]

    public init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, days: Int? = nil, side: BoardPerspective? = nil, now: Date = .now) async {
        let games = pool.insightGames(in: items, days: days, side: side, now: now).filter {
            $0.game.positions.first == Position() && ConversionInsights.Result($0) != nil
        }
        let verified = await EndgameTables.shared.confirmedChoices(
            items: games, analyses: analyses, includeContinuations: true, bothSides: true, openingOnly: true)
        var groups = [String: Row]()
        var repeats = [String: [Miss: RepeatedMiss]]()
        for item in games {
            if Task.isCancelled { rows = []; return }
            guard let result = ConversionInsights.Result(item) else { continue }
            let game = item.game
            let (name, path) = Self.opening(game)
            let initial = Row(name: name, side: item.side, path: path)
            let key = initial.id
            let job = analyses[item.id].flatMap { $0.gameID == item.id ? $0 : nil }
            let better = job.flatMap { Self.better(item, $0, practice, verified) }
            let example = Example(item: item, result: result, better: better)
            Self.add(example, job, practice, verified, row: &groups[key, default: initial],
                     repeats: &repeats[key, default: [:]])
        }
        for (key, mistakes) in repeats {
            groups[key]?.recurring = mistakes.values.filter { $0.games >= 3 }.sorted {
                (-$0.games, $0.example.ply, $0.example.item.id) < (-$1.games, $1.example.ply, $1.example.item.id)
            }
        }
        rows = groups.values.sorted { (-$0.games, $0.name, $0.id) < (-$1.games, $1.name, $1.id) }
    }

    private struct Miss: Hashable {
        let position: String
        let move: Move
    }

    private static func add(_ example: Example, _ job: GameAnalysis?, _ practice: Practice,
                            _ verified: Set<Exercise>, row: inout Row, repeats: inout [Miss: RepeatedMiss]) {
        let item = example.item
        let game = item.game
        row.examples.append(example)
        switch example.result {
        case .win: row.wins += 1
        case .draw: row.draws += 1
        case .loss: break
        }
        if example.endedEarly { row.short += 1 }
        if let ahead = example.better {
            row.evaluated += 1
            if ahead { row.better += 1 }
        }

        var seen = Set<Miss>()
        let previous = row.graded
        for ply in game.openingMoves where game.positions[ply].turn == item.side {
            let board = game.positions[ply]
            guard board.legalMoves.count > 1 else { continue }
            row.choices += 1
            let moment = GameMoment(item: item, ply: ply)
            guard let job, job.results[ply] != nil, let grade = job.grade(at: ply),
                  accepted(moment, job, practice, verified) else { continue }
            row.graded += 1
            guard grade == .miss else { continue }
            row.misses += 1
            let miss = Miss(position: board.practiceKey, move: game.moves[ply])
            guard seen.insert(miss).inserted else { continue }
            let prior = repeats[miss]
            repeats[miss] = RepeatedMiss(example: prior?.example ?? moment, games: (prior?.games ?? 0) + 1)
        }
        if row.graded > previous { row.gradedGames += 1 }
    }

    private static func opening(_ game: Game) -> (String, [Move]) {
        // Full-game tags and cached names may describe a variation reached much later.
        for ply in (0...game.openingMoves.upperBound).reversed() {
            guard let label = OpeningNames.byPosition[game.positions[ply].referenceKey] else { continue }
            let name = label.components(separatedBy: " · ").last ?? label
            let family = String(name.prefix { $0 != ":" })
            return (family, Array(game.moves.prefix(ply)))
        }
        return ("Other openings", [])
    }

    private static func accepted(_ moment: GameMoment, _ job: GameAnalysis, _ practice: Practice,
                                 _ verified: Set<Exercise>) -> Bool {
        let ply = moment.ply
        guard !job.disputed(ply) else { return false }
        if moment.ours {
            let stage = moment.item.game.phases.at(ply)
            if practice.contested(.skill(stage), at: moment.id) { return false }
            if let root = job.ending(at: ply)?.before?.labOutcome, root != .loss,
               practice.contested(root == .win ? .conversion : .holding, at: moment.id) { return false }
        }
        return !job.hasEnding(at: ply) || verified.contains(moment.id)
    }

    private static func better(_ item: LibraryGame, _ job: GameAnalysis, _ practice: Practice,
                               _ verified: Set<Exercise>) -> Bool? {
        guard item.game.phases.openingEnd != nil, let ply = item.game.openingMoves.last,
              let move = job.reportMove(at: ply) else { return nil }
        let moment = GameMoment(item: item, ply: ply)
        let result = move.assessment
        guard result.playedLine.first == item.game.moves[ply].uci,
              accepted(moment, job, practice, verified) else { return nil }
        if let ending = job.ending(at: ply) {
            // The table child is from the new side to move.
            return ending.played.map { (moment.ours ? $0.labOutcome.opposite : $0.labOutcome) == .win }
        }
        // Both searches are from the perspective of the player who ended the opening.
        guard result.exactReview != true, let scores = result.scores, scores.valid,
              abs(scores.earlyPlayed - scores.played) <= 300 else { return nil }
        if let evidence = result.reviewEvidence {
            guard evidence.valid else { return nil }
            func ahead(_ score: ReviewEvaluation) -> Bool {
                let sign = moment.ours ? 1 : -1
                if let mate = score.mate { return mate * sign > 0 }
                return (score.centipawns ?? 0) * sign >= 50
            }
            let first = ahead(evidence.early.played)
            return first == ahead(evidence.late.played) ? first : nil
        }
        guard scores.usable else { return nil }
        func ahead(_ score: Int) -> Bool { (moment.ours ? score : 2000 - score) >= 1150 }
        let first = ahead(scores.earlyPlayed)
        return first == ahead(scores.played) ? first : nil
    }
}
