import Foundation

public enum DecisionMode: String, CaseIterable, Codable, Sendable {
    case practical = "Practical"
    case precision = "Precision"
}

struct MixedReview: Codable, Sendable {
    let proof: MixedProof?
    let original: Assessment.Grade?
    let engine: String
    let checked: Date
    var version = 3

    // Retain strict proofs. Previously withheld boards need the new screen.
    var current: Bool {
        if version == 2 { return proof?.uniqueness != nil }
        guard version == 3 else { return false }
        guard let proof, proof.uniqueness == nil else { return true }
        return proof.kind == .plans && proof.choices.filter { $0.grade == .sound }.count >= 2
            && proof.choices.contains { $0.grade == .miss }
    }
    var qualified: MixedProof? { current ? proof : nil }

    func valid(_ item: LibraryGame, ply: Int) -> Bool {
        guard let decision = Decision(.game(item.id, ply), library: [item]) else { return false }
        return proof?.valid(decision) ?? (original == nil)
    }
}

enum MixedSample {
    static func phase(_ board: Position, ply: Int) -> Int { board.labEnding ? 2 : ply < 20 ? 0 : 1 }

    // Select independently of the game's continuation, result and report scores.
    // Rotate the phase receiving first priority and sample one root per phase.
    static func plies(_ item: LibraryGame, manual: Set<Exercise>) -> [Int] {
        let positions = item.game.positions
        var phases = [[Int]](repeating: [], count: 3)
        for ply in item.playerPlies {
            let saved = manual.contains(.game(item.id, ply))
            guard (item.automaticPractice && ply >= 4) || saved else { continue }
            let index = phase(positions[ply], ply: ply)
            phases[index].append(ply)
        }
        let seed = positions[0].referenceKey.reduce(0) { ($0 * 31 + Int($1)) % 65521 } +
            Int((item.imported.timeIntervalSince1970.magnitude * 1000).truncatingRemainder(dividingBy: 65521))
        return (0..<3).compactMap { offset -> Int? in
            let group = phases[(offset + seed) % 3]
            guard !group.isEmpty else { return nil }
            return group.first(where: { manual.contains(.game(item.id, $0)) }) ?? group[(seed / 3) % group.count]
        }
    }

    static func next(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                     session: UUID, now: Date, excluding: Set<Exercise> = []) -> AnalysisTicket? {
        let manual = Set(practice.schedule.filter { $0.value.manual }.keys)
        let retired = practice.ambiguousPuzzles
        var candidate: AnalysisTicket?
        var count = 0
        for item in games.sorted(by: { ($0.game.playedAt ?? $0.imported) > ($1.game.playedAt ?? $1.imported) }) {
            guard let job = analyses[item.id], job.state == .idle,
                  !job.results.isEmpty, item.automaticPractice || manual.contains(where: { $0.gameID == item.id })
            else { continue }
            if job.mixed?.contains(where: {
                $0.value.qualified?.uniqueness != nil && !job.disputed($0.key) &&
                    !retired.contains(.game(item.id, $0.key)) && !practice.mixedDisputed(.game(item.id, $0.key))
            }) == true {
                count += 1
                continue
            }
            guard candidate == nil, job.pending(in: item).isEmpty else { continue }
            for ply in plies(item, manual: manual) where job.mixed?[ply]?.current != true && !job.disputed(ply) &&
                !retired.contains(.game(item.id, ply)) &&
                !excluding.contains(.game(item.id, ply)) &&
                item.game.positions[ply].legalMoves.count > 1 {
                candidate = AnalysisTicket(gameID: item.id, ply: ply, generation: job.generation, engineSession: session)
                break
            }
        }
        if count >= 24 && MixedDeck(games: games, analyses: analyses, practice: practice, now: now, mode: .precision).fresh >= 24 {
            return nil
        }
        return candidate
    }
}

public struct MixedAttempt: Codable, Sendable, Equatable {
    public let set: UUID
    public let proof: MixedProof
    public let original: Assessment.Grade?
    public let first: Bool
    public internal(set) var mode: DecisionMode?
}

struct MixedView: Codable, Sendable, Equatable {
    let exercise: Exercise
    let session: UUID?
    let at: Date
    var recognized = false
}

public struct MixedDeck: Sendable {
    public let items: [Exercise]
    /// Today applies its own game and board exclusions before choosing the next review.
    let dueItems: [Exercise]
    public let fresh: Int
    public let checked: Int
    public let qualified: Int
    public let mode: DecisionMode
    public let several: Int

    private struct Pick {
        let exercise: Exercise
        let key: String
        let kind: MixedKind
        let phase: Int
        let original: Assessment.Grade?
        let due: Date?
        let seen: Bool
    }

    public init(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                now: Date = .now, excluding: [Exercise] = [], mode: DecisionMode = .practical, seed: UInt64? = nil) {
        self.mode = mode
        let index = Dictionary(uniqueKeysWithValues: games.map { ($0.id, $0) })
        func key(_ exercise: Exercise) -> String? { exercise.practiceKey(in: index) }
        let schedule = practice.schedule
        let puzzles = Set(practice.attempts.filter { $0.puzzle != nil }.map(\.exercise))
        let retired = Set(practice.ambiguousPuzzles.compactMap(key))
        var blocked = practice.labProtectedBoards.union(excluding.compactMap(key))
        blocked.formUnion(practice.familyHolds(at: now).compactMap(key))
        let usedGames = Set(excluding.compactMap(\.gameID))
        for (exercise, reminder) in schedule where reminder.due > now || puzzles.contains(exercise) {
            if let value = key(exercise) { blocked.insert(value) }
        }
        lazy var seen = Set(practice.attempts.compactMap { key($0.exercise) } +
                            (practice.mixedViews ?? []).compactMap { key($0.exercise) })
        var picks = [Pick]()
        var checked = 0, qualified = 0, several = 0
        for item in games where !usedGames.contains(item.id) {
            guard let job = analyses[item.id], let reviews = job.mixed else { continue }
            for (ply, review) in reviews where review.current && !job.disputed(ply) {
                let exercise = Exercise.game(item.id, ply)
                let reminder = schedule[exercise]
                guard (item.automaticPractice || reminder?.manual == true), !practice.mixedDisputed(exercise) else { continue }
                checked += 1
                guard let proof = review.qualified, let key = key(exercise), !retired.contains(key) else { continue }
                if proof.uniqueness == nil {
                    several += 1
                    if mode == .precision { continue }
                }
                qualified += 1
                guard !blocked.contains(key), exercise.eligibleForStudy(in: index, analyses: analyses) else { continue }
                let board = item.game.positions[ply]
                picks.append(Pick(exercise: exercise, key: key, kind: proof.kind,
                                  phase: MixedSample.phase(board, ply: ply), original: review.original,
                                  due: reminder?.due, seen: seen.contains(key)))
            }
        }
        self.checked = checked
        self.qualified = qualified
        self.several = several
        fresh = Set(picks.filter { !$0.seen && $0.due == nil }.map(\.key)).count
        // Resolve due collisions first, then vary evidence, game phase and original grade.
        // Shuffle the chosen subset separately so order never announces a particular task.
        var selected = [Pick]()
        var kinds = [MixedKind: Int](), phases = [Int: Int](), outcomes = [Assessment.Grade?: Int]()
        if let seed {
            var generator = DailyRandom(state: seed)
            picks.sort { $0.exercise.precedes($1.exercise) }
            picks.shuffle(using: &generator)
        } else { picks.shuffle() }
        dueItems = picks.compactMap { $0.due == nil ? nil : $0.exercise }
        while !picks.isEmpty && selected.count < 10 {
            func rank(_ p: Pick) -> (Date, Int, Int, Int, Int) {
                (p.due ?? .distantFuture, p.seen ? 1 : 0, kinds[p.kind, default: 0],
                 outcomes[p.original, default: 0], phases[p.phase, default: 0])
            }
            guard let next = picks.min(by: { rank($0) < rank($1) }) else { break }
            selected.append(next)
            kinds[next.kind, default: 0] += 1
            phases[next.phase, default: 0] += 1
            outcomes[next.original, default: 0] += 1
            picks.removeAll { $0.key == next.key || $0.exercise.gameID == next.exercise.gameID }
        }
        items = selected.map(\.exercise)
    }
}

extension Practice {
    public func mixedDisputed(_ exercise: Exercise) -> Bool { mixedDisputes?[exercise] != nil }

    public mutating func toggleMixedDispute(_ exercise: Exercise, now: Date = .now) {
        guard attempts.contains(where: { $0.exercise == exercise && $0.mixed != nil }) else { return }
        if mixedDisputes == nil { mixedDisputes = [:] }
        let restore = mixedDisputed(exercise)
        mixedDisputes?[exercise] = restore ? nil : now
    }

    func mixedAttempt(for exercise: Exercise, library: some GameLookup, analyses: [String: GameAnalysis]) -> MixedAttempt? {
        guard let id = active?.mixed, !mixedDisputed(exercise), case let .game(gameID, ply) = exercise,
              let item = library.game(withID: gameID),
              item.automaticPractice || schedule[exercise]?.manual == true,
              let job = analyses[gameID], !job.disputed(ply), let review = job.mixed?[ply],
              let proof = review.qualified, proof.uniqueness != nil || active?.decisionMode == .practical else { return nil }
        let board = item.game.positions[ply]
        let key = board.practiceKey
        func same(_ other: Exercise) -> Bool { Decision(other, library: library)?.position.practiceKey == key }
        guard !ambiguousPuzzles.contains(where: same) else { return nil }
        let seen = schedule[exercise] != nil || attempts.contains(where: { same($0.exercise) }) ||
            mixedViews?.contains(where: { ($0.session != id || $0.recognized) && same($0.exercise) }) == true ||
            lab.views?.contains(where: { $0.key == board.referenceKey.base64EncodedString() }) == true
        return MixedAttempt(set: id, proof: proof, original: review.original, first: !seen, mode: active?.decisionMode ?? .precision)
    }

    public mutating func sawDecision(_ exercise: Exercise, session: UUID?, now: Date = .now) {
        if active?.current == exercise, active?.pairs?[exercise]?.shown == nil {
            active?.pairs?[exercise]?.shown = now
        }
        if mixedViews == nil { mixedViews = [] }
        guard mixedViews?.contains(where: { $0.exercise == exercise && $0.session == session }) != true else { return }
        mixedViews?.append(MixedView(exercise: exercise, session: session, at: now))
    }

    public func mixedAvailable(_ exercise: Exercise, games: some GameLookup, analyses: [String: GameAnalysis]) -> Bool {
        mixedAttempt(for: exercise, library: games, analyses: analyses) != nil
    }
}

public extension Library {
    func sawDecision(_ exercise: Exercise, session: UUID? = nil) {
        guard ready, busy == nil, exercise.gameID != nil,
              practice.mixedViews?.contains(where: { $0.exercise == exercise && $0.session == session }) != true
        else { return }
        edit { $0.sawDecision(exercise, session: session) }
    }
}

public struct MixedReport: Sendable {
    public struct Row: Sendable {
        public let kind: MixedKind
        public fileprivate(set) var verified = 0
        public fileprivate(set) var sound = 0
        public fileprivate(set) var graded = 0
        public fileprivate(set) var excluded = 0
        public fileprivate(set) var alternatives = 0
    }
    public let rows: [Row]
    public let screened: Int
    public let originalSound: Int
    public let originalMiss: Int
    public let recognized: Int
    public let flagged: Int

    public init(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice, pool: MaterialPool, mode: DecisionMode? = nil) {
        var rows = Dictionary(uniqueKeysWithValues: MixedKind.allCases.map { ($0, Row(kind: $0)) })
        let ids = Set(games.filter { MaterialPool($0) == pool }.map(\.id))
        let retired = practice.ambiguousPuzzles
        var screened = 0, successes = 0, misses = 0, flags = 0
        for id in ids {
            guard let job = analyses[id] else { continue }
            for (ply, review) in job.mixed ?? [:] where review.current && !job.disputed(ply) {
                if practice.mixedDisputed(.game(id, ply)) { flags += 1; continue }
                screened += 1
                guard let proof = review.qualified, !retired.contains(.game(id, ply)),
                      mode != .precision || proof.uniqueness != nil else { continue }
                rows[proof.kind]?.verified += 1
                if review.original == .sound { successes += 1 }
                if review.original == .miss { misses += 1 }
            }
        }
        for attempt in practice.attempts {
            guard let mixed = attempt.mixed, case let .game(id, ply) = attempt.exercise, ids.contains(id) else { continue }
            let kind = mixed.proof.kind
            if let mode, (mixed.mode ?? .precision) != mode { continue }
            guard mixed.proof.uniqueness != nil || mixed.mode == .practical, mixed.first, attempt.hint == nil, let grade = attempt.score, attempt.assessment?.stable == true,
                  analyses[id]?.disputed(ply) == false, !practice.mixedDisputed(attempt.exercise) else {
                rows[kind]?.excluded += 1
                continue
            }
            rows[kind]?.graded += 1
            if grade == .sound {
                rows[kind]?.sound += 1
                if attempt.uci != mixed.proof.best { rows[kind]?.alternatives += 1 }
            }
        }
        self.rows = MixedKind.allCases.compactMap { rows[$0] }.filter { $0.verified + $0.graded + $0.excluded > 0 }
        self.screened = screened
        flagged = flags
        originalSound = successes
        originalMiss = misses
        recognized = (practice.mixedViews ?? []).filter { $0.recognized && ids.contains($0.exercise.gameID ?? "") }.count
    }
}
