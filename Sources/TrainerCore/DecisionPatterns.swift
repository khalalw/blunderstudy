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

    // A check or phase follows from the board. No new inferred motif is
    // promoted to automatic targeting without independent adjudication.
    public var provisional: Bool {
        switch self {
        case .skill(.check), .skill(.end), .skill(.opening), .skill(.middle), .conversion, .holding: false
        default: true
        }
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
        patternEdits?[exercise]?.last { $0.context == context }?.disputed == true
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
        disputed = rows.filter(\.disputed).count
        let graded = rows.filter { !$0.disputed && $0.grade != nil }
        resolved = graded.count
        games = Set(graded.map { $0.moment.item.id }).count
        let missed = graded.filter { $0.grade == .miss }
        misses = missed.count
        missGames = Set(missed.map { $0.moment.item.id }).count
        let first = graded.filter { !$0.heldOut && $0.moment.item.game.playedAt != nil }
        let recent = graded.filter(\.heldOut)
        earlier = first.count
        earlierMisses = first.filter { $0.grade == .miss }.count
        later = recent.count
        laterMisses = recent.filter { $0.grade == .miss }.count
        let priorGames = Set(first.filter { $0.grade == .miss }.map { $0.moment.item.id })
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

    static func build(items: [LibraryGame], groups: [SkillSummary], decisions: [String: Assessment.Grade],
                      analyses: [String: GameAnalysis], practice: Practice, confirmedEndings: Set<Exercise>) -> [DecisionPattern] {
        guard let first = items.first else { return [] }
        let pool = MaterialPool(first)
        guard items.allSatisfy({ MaterialPool($0) == pool }) else { return [] }
        // Hold back the newest fifth of dated games, including ties at the
        // boundary. Unknown finish times never supply chronological evidence.
        let dates = items.compactMap { $0.game.playedAt }.sorted(by: >)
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
        for group in groups {
            for row in group.examples where row.option == nil || row.engineChoice {
                if Task.isCancelled { return [] }
                let moment = row.moment, ply = moment.ply
                append(.skill(group.id), moment, row.grade)
                // Every real choice belongs to exactly one phase.
                guard [.opening, .middle, .end].contains(group.id), let job = analyses[moment.item.id],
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
        let mistakes = decisions.values.filter { $0 == .miss }.count
        var comparisons = [DecisionContext: WeaknessComparison]()
        var patterns = rows.map { context, observations in
            let ordered = observations.sorted {
                ($0.moment.item.game.playedAt ?? .distantFuture, $0.moment.item.id, $0.moment.ply)
                < ($1.moment.item.game.playedAt ?? .distantFuture, $1.moment.item.id, $1.moment.ply)
            }
            var seen = Set<String>()
            let distinct = ordered.filter { seen.insert($0.moment.position.practiceKey).inserted }
            // Exclude the whole decision even if the context has its own grade
            // (e.g. the player saved a piece but made another mistake).
            let excluded = seen.compactMap { decisions[$0] }
            let pattern = Self(id: context, rows: distinct, repeats: observations.count - distinct.count)
            let theme = FocusPool.Theme(chances: pattern.resolved, misses: pattern.misses)
            comparisons[context] = WeaknessComparison(theme: theme, other: decisions.count - excluded.count,
                                                       otherMisses: mistakes - excluded.count { $0 == .miss })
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
        let index = Dictionary(uniqueKeysWithValues: games.map { ($0.id, $0) })
        let schedule = practice.schedule
        let holds = practice.familyHolds(at: now)
        let pending = schedule.filter { $0.value.due > now }.keys
        let reserved = Set((Array(pending) + Array(holds)).compactMap { $0.practiceKey(in: index) })
        let used = Set(practice.attempts.map(\.exercise))
        let pool = examples.filter { row in
            guard row.grade != nil, !row.disputed, !practice.contested(id, at: row.id),
                  let item = index[row.moment.item.id],
                  item.automaticPractice || schedule[row.id]?.manual == true,
                  row.id.eligibleForStudy(in: index, analyses: analyses),
                  !reserved.contains(row.moment.position.practiceKey), !practice.usesPuzzle(row.id),
                  let decision = Decision(row.id, library: [item]), decision.savedReview(in: analyses) != nil
            else { return false }
            return true
        }.sorted {
            (schedule[$0.id]?.due ?? .distantFuture, used.contains($0.id) ? 1 : 0)
            < (schedule[$1.id]?.due ?? .distantFuture, used.contains($1.id) ? 1 : 0)
        }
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
