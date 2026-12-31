import Foundation

public enum GameReason: String, Codable, CaseIterable, Sendable {
    case missed = "Missed a threat"
    case calculation = "Miscalculated a reply"
    case evaluation = "Misjudged the position"
    case deliberate = "Accepted the risk"
    case other = "Other"
}

/// An account is scoped to the historical choice. Nothing is inferred from
/// clock time, engine scores or a later practice attempt.
public struct GameAccount: Codable, Sendable, Equatable {
    public let reason: GameReason?
    public let note: String
    public let date: Date
}

public enum DecisionContext: Hashable, Codable, Sendable {
    case skill(Skill)
    case material
    case conversion
    case holding
    case sampled(MixedKind)

    public var title: String {
        switch self {
        case .skill(let skill): skill.rawValue
        case .material: "Piece under attack"
        case .conversion: "Converting a win"
        case .holding: "Holding a draw"
        case .sampled(let kind): kind.rawValue
        }
    }

    public var test: String {
        switch self {
        case .skill(let skill): skill.explanation
        case .material: "A newly attacked piece and a checked consequence. Count escapes and losses separately."
        case .conversion: "A local table shows a win before the move. Did the move keep it?"
        case .holding: "A local table shows a draw before the move. Did the move hold it?"
        case .sampled: "Only positions verified for mixed practice. The original move is graded separately."
        }
    }

    public var exact: Bool { self == .conversion || self == .holding }

    var isPhase: Bool {
        switch self {
        case .skill(.opening), .skill(.middle), .skill(.end): true
        default: false
        }
    }

    // A check or phase follows from the legal history. No new inferred motif is
    // promoted to automatic targeting without independent adjudication.
    public var provisional: Bool {
        !isPhase && self != .skill(.check) && !exact
    }
}

struct PatternEdit: Codable, Sendable, Equatable {
    let context: DecisionContext
    let disputed: Bool
    let date: Date
}

public extension Practice {
    func accounts(for exercise: Exercise) -> [GameAccount] { gameAccounts?[exercise] ?? [] }

    mutating func explain(_ exercise: Exercise, reason: GameReason?, note: String, now: Date = .now) {
        guard case .game = exercise else { return }
        let text = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        let last = accounts(for: exercise).last
        guard last?.reason != reason || (last?.note ?? "") != text else { return }
        if gameAccounts == nil { gameAccounts = [:] }
        gameAccounts?[exercise, default: []].append(GameAccount(reason: reason, note: text, date: now))
    }

    func contested(_ context: DecisionContext, at exercise: Exercise) -> Bool {
        // A decision has one phase. Preserve its correction even if a new rule changes the label.
        patternEdits?[exercise]?.last {
            $0.context == context || (context.isPhase && $0.context.isPhase)
        }?.disputed == true
    }

    mutating func toggleFinding(_ context: DecisionContext, at exercise: Exercise, now: Date = .now) {
        guard case .game = exercise else { return }
        let changed = PatternEdit(context: context, disputed: !contested(context, at: exercise), date: now)
        if patternEdits == nil { patternEdits = [:] }
        patternEdits?[exercise, default: []].append(changed)
    }
}

public struct PatternExample: Sendable, Identifiable {
    public let context: DecisionContext
    public let moment: GameMoment
    public let grade: Assessment.Grade?
    public let disputed: Bool
    public let heldOut: Bool
    public let reply: ReplyEffect?
    public var id: Exercise { moment.id }
    public var won: Bool {
        moment.item.game.tags["Result"] == (moment.item.side == .white ? "1-0" : "0-1")
    }
}

extension Assessment {
    /// A mistake elsewhere cannot turn a verified defense into a missed save.
    /// Preserve table proofs and older observations without matched scores.
    func defenseGrade(for decision: Grade?) -> Grade? {
        guard let attack = material, attack.resolved else { return nil }
        guard attack.outcome == .exposed else { return .sound }
        return attack.tableProof != nil || !hasTrainingScores ? .miss : decision
    }
}

public struct DecisionPattern: Sendable, Identifiable {
    public let id: DecisionContext
    public let examples: [PatternExample]
    public let repeats: Int
    public let misses: Int
    public let resolved: Int
    public let games: Int
    public let disputed: Int
    public let missGames: Int
    public private(set) var recurring = false
    public let earlier: Int
    public let earlierMisses: Int
    public let later: Int
    public let laterMisses: Int
    private let repeatedLater: Bool
    public var eligibleForFocus: Bool { recurring && !id.provisional && repeatedLater }
    public var unclear: Int { examples.count - resolved - disputed }

    private init(id: DecisionContext, rows: [PatternExample], repeats: Int) {
        self.id = id
        examples = rows.reversed()
        self.repeats = repeats
        var disputed = 0, resolved = 0, misses = 0
        var earlier = 0, earlierMisses = 0, later = 0, laterMisses = 0
        var games = Set<String>(), missGames = Set<String>(), priorGames = Set<String>()
        for row in rows {
            if row.disputed { disputed += 1; continue }
            guard let grade = row.grade else { continue }
            let game = row.moment.item.id
            resolved += 1
            games.insert(game)
            if grade == .miss {
                misses += 1
                missGames.insert(game)
            }
            if row.heldOut {
                later += 1
                if grade == .miss { laterMisses += 1 }
            } else if row.moment.item.game.playedAt != nil {
                earlier += 1
                if grade == .miss {
                    earlierMisses += 1
                    priorGames.insert(game)
                }
            }
        }
        self.disputed = disputed
        self.resolved = resolved
        self.misses = misses
        self.games = games.count
        self.missGames = missGames.count
        self.earlier = earlier
        self.earlierMisses = earlierMisses
        self.later = later
        self.laterMisses = laterMisses
        repeatedLater = earlier >= 10 && priorGames.count >= 3 && laterMisses > 0
    }

    /// Correct for the whole group before applying the independent-game
    /// minimum or the extra requirements for automatic practice.
    static func significantThemes(_ comparisons: [DecisionContext: WeaknessComparison]) -> Set<DecisionContext> {
        let tests = comparisons.compactMapValues { comparison -> Double? in
            guard comparison.theme.chances >= WeaknessComparison.minimumChances else { return nil }
            return WeaknessComparison.probability([comparison], atLeast: comparison.theme.misses)
        }
        return WeaknessComparison.passingHolm(tests).filter { context in
            guard let comparison = comparisons[context] else { return false }
            return WeaknessComparison.aboveAverage([comparison])
        }
    }

    static func build(items: [LibraryGame], groups: [Skill: [SkillExample]], decisions: [String: Assessment.Grade],
                      analyses: [String: GameAnalysis], practice: Practice, confirmedEndings: Set<Exercise>) -> [DecisionPattern] {
        guard let first = items.first else { return [] }
        let pool = MaterialPool(first)
        guard items.allSatisfy({ MaterialPool($0) == pool }) else { return [] }
        // Hold back the newest fifth of dated games, including ties at the
        // boundary. Unknown finish times never supply chronological evidence.
        let dates = items.reversed().compactMap { $0.game.playedAt }
        let split = dates.count >= 5 ? dates[(dates.count - 1) / 5] : nil
        var rows = [DecisionContext: [PatternExample]]()
        func append(_ context: DecisionContext, _ moment: GameMoment, _ grade: Assessment.Grade?) {
            var later = false
            if let split, let date = moment.item.game.playedAt { later = date >= split }
            let effect = practice.pairDisputed(moment.id) ? nil : analyses[moment.item.id]?.episode(at: moment.ply)?.effect
            let disputed = practice.contested(context, at: moment.id)
            rows[context, default: []].append(PatternExample(context: context, moment: moment, grade: grade,
                disputed: disputed, heldOut: later, reply: effect))
        }
        for skill in Skill.allCases {
            for row in groups[skill] ?? [] where row.option == nil || row.engineChoice {
                if Task.isCancelled { return [] }
                let moment = row.moment, ply = moment.ply
                append(.skill(skill), moment, row.grade)
                // Every real choice belongs to exactly one phase.
                guard DecisionContext.skill(skill).isPhase, let job = analyses[moment.item.id],
                      let assessment = job.results[ply]?.assessment else { continue }
                if let material = assessment.material, material.current, !material.targets.isEmpty {
                    append(.material, moment, assessment.defenseGrade(for: row.grade))
                }
                if confirmedEndings.contains(row.id), let check = job.ending(at: ply), let goal = check.before?.labOutcome, goal != .loss {
                    let grade: Assessment.Grade? = check.played.map { $0.labOutcome.opposite.preserves(goal) ? .sound : .miss }
                    append(goal == .win ? .conversion : .holding, moment, grade)
                }
                if let sample = job.mixed?[ply], let proof = sample.qualified, !practice.mixedDisputed(row.id) {
                    let grade = proof.exact || !assessment.hasTrainingScores ? sample.original : row.grade
                    append(.sampled(proof.kind), moment, grade)
                }
            }
        }
        let mistakes = decisions.values.count { $0 == .miss }
        var comparisons = [DecisionContext: WeaknessComparison]()
        var patterns = rows.map { context, observations in
            // SkillReport walks games in date and ID order, then plies in order.
            // Only the contexts collected across phases need to merge those runs.
            let ordered: [PatternExample]
            if case .skill = context {
                ordered = observations
            } else {
                ordered = observations.sorted {
                    ($0.moment.item.game.playedAt ?? .distantFuture, $0.moment.item.id, $0.moment.ply)
                    < ($1.moment.item.game.playedAt ?? .distantFuture, $1.moment.item.id, $1.moment.ply)
                }
            }
            var seen = Set<String>()
            // Exclude the whole decision even if the context has its own grade
            // (e.g. the player saved a piece but made another mistake).
            var excluded = 0, excludedMisses = 0
            let distinct = ordered.filter { row in
                let key = row.moment.position.practiceKey
                guard seen.insert(key).inserted else { return false }
                if let grade = decisions[key] {
                    excluded += 1
                    if grade == .miss { excludedMisses += 1 }
                }
                return true
            }
            let pattern = Self(id: context, rows: distinct, repeats: observations.count - distinct.count)
            let theme = FocusPool.Theme(chances: pattern.resolved, misses: pattern.misses)
            comparisons[context] = WeaknessComparison(theme: theme, other: decisions.count - excluded,
                                                       otherMisses: mistakes - excludedMisses)
            return pattern
        }
        let significant = significantThemes(comparisons)
        for index in patterns.indices {
            patterns[index].recurring = patterns[index].missGames >= 3 && significant.contains(patterns[index].id)
        }
        return patterns.sorted {
            func order(_ p: Self) -> (Int, Double, String) {
                let rate = Double(p.earlierMisses) / Double(max(1, p.earlier))
                return (p.eligibleForFocus ? 0 : p.recurring ? 1 : 2, -rate, p.id.title)
            }
            return order($0) < order($1)
        }
    }

    public func reviewItems(practice: Practice, games: [LibraryGame], analyses: [String: GameAnalysis],
                            now: Date = .now) -> [Exercise] {
        let review = ReportPractice(practice, games: games, analyses: analyses, now: now)
        let pool = examples.filter { row in
            row.grade != nil && !row.disputed && !practice.contested(id, at: row.id) && review.allows(row.moment)
        }.sorted { review.priority($0.id) < review.priority($1.id) }
        var gamesUsed = Set<String>(), result = [Exercise]()
        for i in 0..<5 {
            let grade: Assessment.Grade = i.isMultiple(of: 2) ? .miss : .sound
            let available = pool.filter { !gamesUsed.contains($0.moment.item.id) }
            guard let row = available.first(where: { $0.grade == grade }) ?? available.first else { break }
            gamesUsed.insert(row.moment.item.id)
            result.append(row.id)
        }
        return result
    }
}

/// Patterns, Insights and Lab play-outs share the same source and schedule checks.
struct ReportPractice {
    let practice: Practice
    let index: [String: LibraryGame]
    let analyses: [String: GameAnalysis]
    let schedule: [Exercise: Practice.Reminder]
    let reserved: Set<String>
    let used: Set<Exercise>

    init(_ practice: Practice, games: [LibraryGame], analyses: [String: GameAnalysis], now: Date) {
        self.practice = practice
        self.analyses = analyses
        let index = games.indexed
        self.index = index
        schedule = practice.schedule
        let holds = practice.familyHolds(at: now)
        let pending = schedule.filter { $0.value.due > now }.keys
        reserved = practice.labProtectedBoards.union(holds.union(pending).compactMap { $0.practiceKey(in: index) })
        used = Set(practice.attempts.map(\.exercise))
    }

    func priority(_ id: Exercise) -> (Date, Int) {
        (schedule[id]?.due ?? .distantFuture, used.contains(id) ? 1 : 0)
    }

    func available(_ moment: GameMoment) -> Bool {
        let id = moment.id
        guard let item = index[moment.item.id], item.automaticPractice || schedule[id]?.manual == true else { return false }
        return !reserved.contains(moment.position.practiceKey) && !practice.usesPuzzle(id)
    }

    func allows(_ moment: GameMoment) -> Bool {
        available(moment) && moment.id.eligibleForStudy(in: index, analyses: analyses) &&
            practice.hasDecisionAnswer(moment.id, in: index, analyses: analyses)
    }
}

extension Practice {
    func insightDisputed(_ id: Exercise) -> Bool {
        pairDisputed(id) || mixedDisputed(id) ||
            patternEdits?[id]?.contains(where: { contested($0.context, at: id) }) == true
    }

    /// An insight can link to an opponent's turn or an ungraded board. Draw
    /// only from player choices in the selected sample with a current answer.
    package func insightItems(_ moments: [GameMoment], games: [LibraryGame], analyses: [String: GameAnalysis],
                              now: Date = .now) -> [Exercise] {
        guard !Task.isCancelled, !hasSavedSession, let first = moments.first else { return [] }
        let pool = MaterialPool(first.item)
        let review = ReportPractice(self, games: games, analyses: analyses, now: now)
        var checked = Set<String>()
        var choices = [Assessment.Grade: [Exercise]]()
        for moment in moments {
            if Task.isCancelled { return [] }
            guard let item = review.index[moment.item.id], item.side == moment.item.side else { continue }
            // A re-import can have the same provider ID but a different move list.
            if checked.insert(item.id).inserted {
                guard item.game.raw == moment.item.game.raw, MaterialPool(item) == pool else { return [] }
            }
            let id = moment.id
            guard item.game.moves.indices.contains(moment.ply), item.game.positions[moment.ply].turn == item.side,
                  let grade = moment.grade(in: analyses), !insightDisputed(id) else { continue }
            choices[grade, default: []].append(id)
        }

        // A sample can contain many thousands of turns. Verify saved lines
        // only until we have a short, mixed set of independent decisions.
        var candidates = choices.mapValues { ids in
            if review.used.isEmpty && review.schedule.isEmpty { return ids.makeIterator() }
            return ids.sorted { review.priority($0) < review.priority($1) }.makeIterator()
        }
        let prior = StudyAttempts(attempts)
        var gamesUsed = Set<String>(), boards = Set<String>()
        func next(_ grade: Assessment.Grade) -> Exercise? {
            while let id = candidates[grade]?.next() {
                if Task.isCancelled { return nil }
                guard case let .game(game, ply) = id, !gamesUsed.contains(game),
                      let item = review.index[game] else { continue }
                let moment = GameMoment(item: item, ply: ply)
                let key = moment.position.practiceKey
                guard !boards.contains(key), moment.position.legalMoves.count > 1,
                      !droppedGameReview(id, in: review.index, analyses: analyses, prior: prior),
                      review.allows(moment) else { continue }
                gamesUsed.insert(game)
                boards.insert(key)
                return id
            }
            return nil
        }
        var result = [Exercise]()
        for slot in 0..<5 {
            let miss = slot.isMultiple(of: 2)
            guard let choice = next(miss ? .miss : .sound) ?? next(miss ? .sound : .miss) else { break }
            result.append(choice)
        }
        return Task.isCancelled ? [] : result
    }
}
