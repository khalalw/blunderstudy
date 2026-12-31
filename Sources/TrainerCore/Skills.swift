import Foundation

public enum Skill: String, CaseIterable, Hashable, Codable, Sendable {
    case opening = "Opening", middle = "Middlegame", end = "Endgame", check = "In check"
    case fork = "Fork", pin = "Pin", skewer = "Skewer", mate = "Checkmate"

    var materialTactic: Bool { self == .fork || self == .pin || self == .skewer }

    public var explanation: String {
        switch self {
        case .opening: "Early decisions before development, exchanges or contact between the two sides end the opening."
        case .middle: "Begins when one side has fewer than four pieces on its back rank, the mixedness score exceeds 150, or ten or fewer queens, rooks, bishops and knights remain in total."
        case .end: "Begins when both sides together have six or fewer queens, rooks, bishops and knights."
        case .check: "You had a choice of moves to get out of check."
        case .fork: "One piece threatens two non-pawn targets and wins material in both searches."
        case .pin: "A piece shields its king or a more valuable piece. Both searches show a gain from the pin."
        case .skewer: "A king or more valuable piece moves out of the way, exposing a piece behind it. Both searches show a gain."
        case .mate: "Immediate mates and longer mating lines found by both unrestricted searches. Older analyses cover mate in one."
        }
    }
}

/// Geometry is fixed without access to the answer, PGN tags or engine grade.
/// An available tactic might be unsound. Only recommend the checked engine line.
struct TacticalProbe {
    let options: [Skill: [Move]]

    // Keep the original test for saved puzzle proofs and turns selected before game phases.
    static func phase(_ board: Position, ply: Int) -> Skill {
        withUnsafeBytes(of: board.native.state.pieces) { pieces in
            var material = 0
            for piece in pieces {
                switch piece {
                case UInt8(ascii: "Q"), UInt8(ascii: "q"): material += 9
                case UInt8(ascii: "R"), UInt8(ascii: "r"): material += 5
                case UInt8(ascii: "B"), UInt8(ascii: "b"), UInt8(ascii: "N"), UInt8(ascii: "n"): material += 3
                default: continue
                }
                if material > 20 { return ply < 20 ? .opening : .middle }
            }
            return .end
        }
    }

    // Match the exact UCI bytes against legal moves without formatting each one.
    private static func match(_ uci: String, in moves: [Move]) -> Move? {
        guard (4...5).contains(uci.utf8.count) else { return nil }
        let bytes = Array(uci.utf8)
        func square(_ offset: Int) -> Int? {
            let file = Int(bytes[offset]) - Int(UInt8(ascii: "a"))
            let rank = Int(bytes[offset + 1]) - Int(UInt8(ascii: "1"))
            guard (0..<8).contains(file), (0..<8).contains(rank) else { return nil }
            return rank * 8 + file
        }
        guard let from = square(0), let to = square(2) else { return nil }
        let promotion = bytes.count == 5 ? bytes[4] : nil
        return moves.first { $0.from == from && $0.to == to && $0.promotion?.asciiValue == promotion }
    }

    init(_ board: Position, ply: Int, includeMotifs: Bool = true, candidate: String? = nil) {
        self.init(board, phase: Self.phase(board, ply: ply), includeMotifs: includeMotifs, candidate: candidate)
    }

    init(_ board: Position, phase: Skill, includeMotifs: Bool = true, candidate: String? = nil) {
        let moves = board.legalMoves
        guard moves.count > 1 else { options = [:]; return }
        var result: [Skill: [Move]] = [phase: []]
        if board.inCheck { result[.check] = [] }
        guard includeMotifs else { options = result; return }
        // Keep every exact mate, even when the saved choice was a different move.
        let selected = candidate.flatMap { Self.match($0, in: moves) }
        let candidateOnly = candidate != nil && board.native.firstMate == nil
        for move in moves {
            let matches = candidate == nil || move == selected
            if candidateOnly && !matches { continue }
            let next = board.playing(move)
            if next.inCheck && next.legalMoves.isEmpty { result[.mate, default: []].append(move) }
            guard matches else { continue }
            let shapes = TacticalShape.candidates(on: board, move: move, after: next, includeExisting: true)
            for skill in Set(shapes.map(\.skill)) { result[skill, default: []].append(move) }
        }
        options = result
    }
}

public struct SkillExample: Sendable, Identifiable {
    public let moment: GameMoment
    public let grade: Assessment.Grade?
    public let option: String?
    public let engineChoice: Bool
    public let matingLine: [String]?
    public let tactic: TacticResult?
    public var id: Exercise { moment.id }
}

public struct SkillSummary: Sendable, Identifiable {
    public let id: Skill
    public let examples: [SkillExample]
    public let sound: Int
    public let misses: Int
    public let distinctGames: Int
    public var resolved: Int { sound + misses }
    static func supportsRate(resolved: Int, distinctGames: Int) -> Bool {
        resolved >= 10 && distinctGames >= 3
    }
    public var rate: Double? {
        guard Self.supportsRate(resolved: resolved, distinctGames: distinctGames) else { return nil }
        return Double(sound) / Double(resolved)
    }

    init(_ id: Skill, _ examples: [SkillExample]) {
        self.id = id
        self.examples = examples
        var games = Set<String>()
        var sound = 0, misses = 0
        for example in examples {
            guard let grade = example.grade else { continue }
            if grade == .sound { sound += 1 } else { misses += 1 }
            games.insert(example.moment.item.id)
        }
        self.sound = sound
        self.misses = misses
        distinctGames = games.count
    }
}

public struct SkillReport: Sendable {
    static func emptyMessage(hasEnough: Bool) -> String {
        hasEnough ? "Nothing stands out from your usual mistakes." : "Not enough analyzed games yet."
    }

    public var hasEnoughForRecurrence: Bool { patterns.contains { $0.resolved >= WeaknessComparison.minimumChances } }
    public var emptyMessage: String { Self.emptyMessage(hasEnough: hasEnoughForRecurrence) }
    public let groups: [SkillSummary]
    /// Rank above-average miss rates within one player, clock, rated status,
    /// source and period.
    public let recommendation: SkillSummary?
    public let recurring: [SkillSummary]
    public let patterns: [DecisionPattern]
    private static func recurringGroups(_ groups: [SkillSummary], patterns: [DecisionPattern]) -> [SkillSummary] {
        // Use the pattern's first encounters for recommendations. The chart
        // continues to show all of the player's observations.
        groups.compactMap { group -> SkillSummary? in
            guard let pattern = patterns.first(where: { $0.id == .skill(group.id) && $0.recurring }) else { return nil }
            let decisions = Set(pattern.examples.map(\.id))
            return SkillSummary(group.id, group.examples.reversed().filter { decisions.contains($0.id) })
        }.sorted { ($0.rate ?? 1) < ($1.rate ?? 1) }
    }

    public let total: Int
    public let checked: Int
    public let disputed: Int

    /// Use the same evidence at feedback time and in Progress. Exact mating
    /// moves can appear for inspection even without a graded engine choice.
    static func examples(item: LibraryGame, ply: Int, analyses: [String: GameAnalysis],
                         includeMotifs: Bool = true, legacyPhase: Bool = false) -> [Skill: SkillExample] {
        guard item.game.moves.indices.contains(ply), item.game.positions[ply].turn == item.side,
              let job = analyses[item.id], !job.disputed(ply), let review = job.results[ply] else { return [:] }
        let moment = GameMoment(item: item, ply: ply)
        let board = moment.position
        let phase = legacyPhase ? TacticalProbe.phase(board, ply: ply) : item.game.phases.at(ply)
        var options = TacticalProbe(board, phase: phase, includeMotifs: includeMotifs,
                                    candidate: review.assessment.best).options
        let line = review.assessment.mateOpportunity
        if includeMotifs, !options.isEmpty, options[.mate] == nil, let line, board.isMatingLine(line),
           let first = line.first, let move = board.parse(first) {
            options[.mate] = [move]
        }
        let grade = moment.grade(in: analyses)
        var rows = [Skill: SkillExample]()
        for (skill, moves) in options {
            let supported = moves.first { $0.uci == review.assessment.best }
            // Candidate geometry alone is too noisy. Require the same
            // move in discovery and both comparisons, or exact mate.
            let verified = supported != nil && grade != nil && review.assessment.witness != nil
            if !moves.isEmpty && !verified && skill != .mate { continue }
            var tactic: TacticResult?
            if skill.materialTactic {
                guard let proof = TacticalOpportunity.confirmed(skill, in: moment, assessment: review.assessment) else { continue }
                tactic = proof.result(in: moment, assessment: review.assessment)
            }
            let option = supported ?? moves.first
            rows[skill] = SkillExample(moment: moment, grade: grade, option: option.map { board.san($0) },
                                       engineChoice: verified,
                                       matingLine: skill == .mate && line?.first == option?.uci ? line : nil, tactic: tactic)
        }
        return rows
    }

    public init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice = Practice(),
                confirmedEndings: Set<Exercise> = []) {
        self.init(items: items, analyses: analyses, practice: practice, confirmedEndings: confirmedEndings, workers: 1)
    }

    init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
         confirmedEndings: Set<Exercise>, workers: Int) {
        var examples = [Skill: [SkillExample]]()
        var decisions = [String: Assessment.Grade]()
        var checked = 0, total = 0, disputed = 0
        var seen = Set<String>()
        let distinct = items.filter { seen.insert($0.game.id).inserted }.sorted {
            ($0.game.playedAt ?? .distantFuture, $0.id) < ($1.game.playedAt ?? .distantFuture, $1.id)
        }
        // Board probes are independent. Bound temporary rows and merge in game
        // and ply order so the earliest graded encounter still sets the baseline.
        struct Evidence: Sendable {
            var total: Int
            var checked = 0, disputed = 0
            var grades = [(String, Assessment.Grade)]()
            var examples = [Skill: [SkillExample]]()
        }
        @Sendable func collect(_ item: LibraryGame) -> Evidence {
            let plies = item.playerPlies
            var result = Evidence(total: plies.count)
            guard let job = analyses[item.id] else { return result }
            for ply in plies {
                if Task.isCancelled { break }
                guard job.results[ply] != nil else { continue }
                result.checked += 1
                if job.disputed(ply) { result.disputed += 1; continue }
                let rows = Self.examples(item: item, ply: ply, analyses: analyses)
                if let grade = rows.values.first?.grade {
                    result.grades.append((item.game.positions[ply].practiceKey, grade))
                }
                for (skill, row) in rows {
                    result.examples[skill, default: []].append(row)
                }
            }
            return result
        }
        let width = distinct.count < 32 ? 1 : workers
        for start in stride(from: 0, to: distinct.count, by: 32) {
            let batch = Array(distinct[start...].prefix(32))
            guard let results = try? Library.validationMap(batch, workers: width, transform: collect) else { break }
            for result in results {
                total += result.total
                checked += result.checked
                disputed += result.disputed
                for (key, grade) in result.grades where decisions[key] == nil { decisions[key] = grade }
                for (skill, rows) in result.examples { examples[skill, default: []] += rows }
            }
        }
        self.checked = checked
        self.total = total
        self.disputed = disputed
        patterns = DecisionPattern.build(items: distinct, groups: examples, decisions: decisions,
                                         analyses: analyses, practice: practice, confirmedEndings: confirmedEndings)
        groups = Skill.allCases.map { skill in
            var rows = examples.removeValue(forKey: skill) ?? []
            if practice.patternEdits != nil {
                rows.removeAll { practice.contested(.skill(skill), at: $0.id) }
            }
            rows.reverse()
            return SkillSummary(skill, rows)
        }
        recurring = Self.recurringGroups(groups, patterns: patterns)
        recommendation = recurring.first
    }
}
