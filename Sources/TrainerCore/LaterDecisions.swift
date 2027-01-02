import Foundation

/// Counts for a single skill in the selected period. Each skill has its own
/// original feedback date. Never pool overlapping opportunities across skills.
public struct LaterDecisions: Identifiable, Sendable {
    public struct Choice: Identifiable, Sendable {
        public let moment: GameMoment
        public let grade: Assessment.Grade?
        public var id: Exercise { moment.id }
    }

    public let id: DecisionContext
    public let feedback: Date
    public let source: GameMoment
    public let original: Attempt?
    public let recall: Attempt?
    public private(set) var games = 0
    public private(set) var complete = 0
    public private(set) var excluded = 0
    public private(set) var repeats = 0
    public private(set) var choices = [Choice]()
    public var graded: Int { choices.count { $0.grade != nil } }
    public var sound: Int { choices.count { $0.grade == .sound } }

    // A passed review must be for this exercise and precede the start of
    // each game. This is a count of examples, never evidence of a trend.
    public var missesAfterRecall: [GameMoment] {
        guard let recall else { return [] }
        return choices.compactMap { row in
            guard row.grade == .miss, let start = row.moment.item.game.startedAt, start > recall.submitted else { return nil }
            return row.moment
        }
    }

    private init(_ id: DecisionContext, feedback: Date, source: GameMoment, answer: UUID,
                 practice: Practice, through end: Date) {
        self.id = id
        self.feedback = feedback
        self.source = source
        original = practice.attempts.first { $0.id == answer && $0.exercise == source.id }
        recall = practice.attempts.first {
            $0.exercise == source.id && $0.wasDueReview == true && $0.puzzle?.retry != true &&
            $0.score == .sound && $0.submitted > feedback && $0.submitted < end
        }
    }

    static func defense(_ ledger: TransferReport, practice: Practice, through end: Date) -> Self? {
        // The original ledger matched only the engine. One later move with
        // the same search settings cannot establish a match for the totals.
        guard ledger.method == 1 || ledger.method == 2,
              let feedback = ledger.feedback, feedback < end, !ledger.invalidated,
              let source = ledger.source, let answer = ledger.answerID else { return nil }
        var result = Self(.material, feedback: feedback, source: source, answer: answer,
                          practice: practice, through: end)
        let later = ledger.later
        result.games = later.items.count
        result.complete = later.complete
        result.repeats = later.repeats.count
        result.excluded = later.excluded
        result.choices = later.rows.reversed().map { row in
            Choice(moment: row.moment, grade: row.review.resolved ? (row.review.outcome == .protected ? .sound : .miss) : nil)
        }
        return result
    }

    /// Being in check with multiple legal replies is a fact of legal replay.
    /// Identify the choice before consulting the player's move or any grade.
    static func checks(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                       pool: MaterialPool, window: DateInterval, now: Date) -> Self? {
        let context = DecisionContext.skill(.check)
        guard let anchor = practice.skillBaselines?.first(where: {
            $0.pool == pool && $0.skills.contains(context) && !$0.source.unfamiliar &&
            $0.policy == SkillBaseline.method && $0.detector == MaterialReview.version && $0.rules == ReviewedMove.rulesVersion
        }), anchor.feedback < window.end, anchor.feedback <= now,
            case let .personal(exercise, answer) = anchor.source, case let .game(id, ply) = exercise,
            let item = games.first(where: { $0.id == id }), MaterialPool(item) == pool,
            item.transferEligible, !practice.insightDisputed(exercise),
            let original = analyses[id]?.results[ply], anchor.matches(original),
            SkillReport.examples(item: item, ply: ply, analyses: analyses, includeMotifs: false)[.check]?.grade != nil
        else { return nil }

        var result = Self(context, feedback: anchor.feedback, source: GameMoment(item: item, ply: ply),
                          answer: answer, practice: practice, through: min(window.end, now))
        let cutoff = min(now, anchor.feedback.addingTimeInterval(90 * 86400))
        guard window.start <= cutoff else { return result }
        var history = TransferExposure(games: games.indexed, practice: practice, includesLabViews: true)
        var visited = Set<String>()
        for game in games.sorted(by: TransferExposure.earlier) {
            if Task.isCancelled { return nil }
            guard visited.insert(game.game.id).inserted else { continue }
            let end = game.game.finishedAt ?? game.imported
            let start = game.game.startedAt ?? end
            guard start < window.end, start <= cutoff else { continue }
            let eligible = MaterialPool(game) == pool && game.transferEligible &&
                start > anchor.feedback && end <= cutoff && end >= window.start && end < window.end
            let received = max(game.imported, game.game.sync?.received ?? game.imported)
            let knownAt = end <= anchor.feedback && received > anchor.feedback ? received : end
            var prior = Set<String>()
            let job = analyses[game.id]
            var checked = 0
            let plies = game.playerPlies
            for index in plies {
                let board = game.game.positions[index]
                let matched = eligible && job?.results[index].map(anchor.matches) == true
                if matched { checked += 1 }
                // Only an earlier check can repeat this position.
                guard board.inCheck, board.legalMoves.count > 1 else { continue }
                let repeated = history.record(board, start: start, knownAt: knownAt, prior: &prior)
                guard eligible else { continue }
                let moment = GameMoment(item: game, ply: index)
                if job?.disputed(index) == true || practice.insightDisputed(moment.id) {
                    result.excluded += 1
                } else if repeated {
                    result.repeats += 1
                } else {
                    result.choices.append(Choice(moment: moment, grade: matched ? moment.grade(in: analyses) : nil))
                }
            }
            if eligible {
                result.games += 1
                if checked > 0 && checked == plies.count { result.complete += 1 }
            }
        }
        result.choices.reverse()
        return result
    }
}

private extension SkillBaseline {
    func matches(_ row: ReviewedMove) -> Bool {
        guard let profile, let budgets, budgets.count == 2 else { return false }
        return !row.stale && row.engine == engine && row.assessment.searchProfile == profile &&
            row.assessment.comparisonBudgets == budgets
    }
}

/// A single example within one skill's denominator. The review may be a
/// miss. It must belong to the same exercise and predate the game's start.
package struct LaterComparison: Sendable {
    package let skill: LaterDecisions
    package let original: Attempt
    package let review: Attempt?
    package let later: LaterDecisions.Choice
    package let finished: Date

    init?(_ skill: LaterDecisions, practice: Practice, analyses: [String: GameAnalysis],
          involving exercises: Set<Exercise>? = nil) {
        guard let original = skill.original, original.score != nil, original.submitted <= skill.feedback,
              let end = skill.source.item.game.finishedAt, end <= skill.feedback,
              let source = analyses[skill.source.item.id]?.results[skill.source.ply], !source.stale,
              let profile = source.assessment.searchProfile,
              let budgets = source.assessment.comparisonBudgets, budgets.count == 2 else { return nil }
        for choice in skill.choices where choice.grade != nil {
            guard !Task.isCancelled else { return nil }
            let moment = choice.moment
            if let exercises, !exercises.contains(skill.source.id), !exercises.contains(moment.id) { continue }
            guard let start = moment.item.game.startedAt, start > skill.feedback,
                  let finish = moment.item.game.finishedAt,
                  moment.position.legalMoves.count > 1,
                  let row = analyses[moment.item.id]?.results[moment.ply], !row.stale,
                  row.engine == source.engine, row.assessment.searchProfile == profile,
                  row.assessment.comparisonBudgets == budgets else { continue }
            self.skill = skill
            self.original = original
            self.later = choice
            self.finished = finish
            self.review = practice.attempts.last {
                $0.exercise == skill.source.id && $0.wasDueReview == true && $0.puzzle?.retry != true &&
                    $0.score != nil && $0.submitted > skill.feedback && $0.submitted < start
            }
            return
        }
        return nil
    }
}

extension Practice {
    /// A recap can point to a pre-existing comparison. Never treat games
    /// played before the just-finished session as evidence of its effect.
    package func laterComparison(for session: DailySession, games: [LibraryGame],
                                 analyses: [String: GameAnalysis], now: Date = .now) -> LaterComparison? {
        guard session.finished, !games.isEmpty else { return nil }
        let ids = Set(session.results.compactMap { result -> UUID? in
            guard result.completed, case .attempt(let id, _) = result.review else { return nil }
            return id
        })
        guard !ids.isEmpty else { return nil }
        let index = games.indexed
        let exercises = Set(attempts.lazy.filter { ids.contains($0.id) && $0.score != nil }.map(\.exercise))
        let pools = Set(exercises.compactMap { $0.gameID.flatMap { index[$0] }.map(MaterialPool.init) })
        let window = DateInterval(start: .distantPast, end: now)
        for pool in pools.sorted(by: { $0.label < $1.label }) {
            guard !Task.isCancelled else { return nil }
            if hasBaseline(pool) {
                let report = TransferReport(games: games, analyses: analyses, practice: self, pool: pool, now: now)
                if let defense = LaterDecisions.defense(report, practice: self, through: now),
                   let example = LaterComparison(defense, practice: self, analyses: analyses, involving: exercises) {
                    return example
                }
            }
            if let checks = LaterDecisions.checks(games: games, analyses: analyses, practice: self,
                                                  pool: pool, window: window, now: now),
               let example = LaterComparison(checks, practice: self, analyses: analyses, involving: exercises) {
                return example
            }
        }
        return nil
    }
}
