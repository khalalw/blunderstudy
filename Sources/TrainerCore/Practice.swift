import Foundation

public struct Attempt: Identifiable, Codable, Sendable, Equatable {
    private struct Fields: Codable, Sendable, Equatable {
        let id: UUID
        let exercise: Exercise
        let submitted: Date
        let uci: String?
        var hint: String?
        var pair: PairAssignment?
        let san: String
        var assessment: Assessment?
        var reflection: String?
        var revisit: Bool
        var intervalDays: Int?
        var activeSeconds: Double?
        var wasDueReview: Bool?
        var manualOverride: Bool?
        var puzzleSet: UUID?
        var puzzle: PuzzleResult?
        var mixed: MixedAttempt?
    }

    // Storage never escapes Attempt. Shared fields are read-only and Sendable.
    // Every write goes through update, which first detaches a shared copy.
    private final class Storage: @unchecked Sendable {
        var fields: Fields
        init(_ fields: Fields) { self.fields = fields }
    }

    private var storage: Storage

    init(id: UUID, exercise: Exercise, submitted: Date, uci: String?, hint: String? = nil,
         pair: PairAssignment? = nil, san: String, assessment: Assessment? = nil, reflection: String? = nil,
         revisit: Bool = false, intervalDays: Int? = nil, activeSeconds: Double? = nil,
         wasDueReview: Bool? = nil, manualOverride: Bool? = nil, puzzleSet: UUID? = nil,
         puzzle: PuzzleResult? = nil, mixed: MixedAttempt? = nil) {
        storage = Storage(Fields(id: id, exercise: exercise, submitted: submitted, uci: uci, hint: hint,
            pair: pair, san: san, assessment: assessment, reflection: reflection, revisit: revisit,
            intervalDays: intervalDays, activeSeconds: activeSeconds, wasDueReview: wasDueReview,
            manualOverride: manualOverride, puzzleSet: puzzleSet, puzzle: puzzle, mixed: mixed))
    }

    public init(from decoder: Decoder) throws {
        storage = Storage(try Fields(from: decoder))
    }

    public func encode(to encoder: Encoder) throws {
        try storage.fields.encode(to: encoder)
    }

    public static func == (lhs: Attempt, rhs: Attempt) -> Bool {
        lhs.storage === rhs.storage || lhs.storage.fields == rhs.storage.fields
    }

    private mutating func update(_ change: (inout Fields) -> Void) {
        if !isKnownUniquelyReferenced(&storage) { storage = Storage(storage.fields) }
        change(&storage.fields)
    }

    public var id: UUID { storage.fields.id }
    public var exercise: Exercise { storage.fields.exercise }
    public var submitted: Date { storage.fields.submitted }
    public var uci: String? { storage.fields.uci }
    /// A request for help is a scored miss, never an invented move or engine evaluation.
    public internal(set) var hint: String? {
        get { storage.fields.hint }
        set { update { $0.hint = newValue } }
    }
    public internal(set) var pair: PairAssignment? {
        get { storage.fields.pair }
        set { update { $0.pair = newValue } }
    }
    public var san: String { storage.fields.san }
    public var assessment: Assessment? {
        get { storage.fields.assessment }
        set { update { $0.assessment = newValue } }
    }
    public var reflection: String? {
        get { storage.fields.reflection }
        set { update { $0.reflection = newValue } }
    }
    public var revisit: Bool {
        get { storage.fields.revisit }
        set { update { $0.revisit = newValue } }
    }
    public var intervalDays: Int? {
        get { storage.fields.intervalDays }
        set { update { $0.intervalDays = newValue } }
    }
    var activeSeconds: Double? {
        get { storage.fields.activeSeconds }
        set { update { $0.activeSeconds = newValue } }
    }
    // Only mark a successful scheduler update on an existing, due FSRS card.
    var wasDueReview: Bool? {
        get { storage.fields.wasDueReview }
        set { update { $0.wasDueReview = newValue } }
    }
    var manualOverride: Bool? {
        get { storage.fields.manualOverride }
        set { update { $0.manualOverride = newValue } }
    }
    public internal(set) var puzzleSet: UUID? {
        get { storage.fields.puzzleSet }
        set { update { $0.puzzleSet = newValue } }
    }
    public internal(set) var puzzle: PuzzleResult? {
        get { storage.fields.puzzle }
        set { update { $0.puzzle = newValue } }
    }
    public internal(set) var mixed: MixedAttempt? {
        get { storage.fields.mixed }
        set { update { $0.mixed = newValue } }
    }

    public var score: Assessment.Grade? { pair?.guided == true ? nil : (hint == nil ? assessment?.grade : .miss) }
    public var moves: [String] {
        if hint != nil { return puzzle?.run.prefix ?? [] }
        return puzzle?.moves ?? [uci].compactMap { $0 }
    }

    public var due: Date {
        submitted.addingTimeInterval(Double(intervalDays ?? 1) * 86_400)
    }
}

public struct PracticeSet: Codable, Sendable, Equatable {
    var observationID: UUID? = UUID()
    var continuous: ContinuousReview?
    var dueOnly: Bool?
    public var reviewsOnly: Bool { dueOnly == true }
    // Older sets may still draw a replacement from the entire library.
    var fromInsights: Bool?
    package var skipOnly: Bool { reviewsOnly || fromInsights == true }

    public var unlimited: Bool { continuous != nil }
    public var unscored: Bool { continuous?.repeating == true }
    public var reviewed: Int { (continuous?.previous ?? 0) + cursor }
    struct SkillSession: Codable, Sendable, Equatable {
        let skill: ExampleSkill?
    }
    var skillSession: SkillSession?
    // Only the current personal pick. Older saved sessions have no reason.
    var weaknessReason: String?
    public var ongoingPuzzles: Bool { skillSession != nil }
    public var needsMore: Bool { current == nil && (continuous?.finished == false || ongoingPuzzles) }
    public fileprivate(set) var items: [Exercise]
    public let minutes: Int
    var elapsed: Double?
    var currentSeconds: Double?
    public fileprivate(set) var cursor = 0
    public fileprivate(set) var submitted: UUID?
    public fileprivate(set) var puzzleSet: UUID?
    public fileprivate(set) var run: PuzzleRun?
    public fileprivate(set) var retry: ImmediateRetry?
    public fileprivate(set) var retryOf: UUID?
    public fileprivate(set) var combinationsOnly: Bool?
    public fileprivate(set) var mixed: UUID?
    public fileprivate(set) var decisionMode: DecisionMode?
    public internal(set) var thinking: ThinkingSet?
    var pairs: [Exercise: PairAssignment]?
    public var pair: PairAssignment? { current.flatMap { pairs?[$0] } }

    public var current: Exercise? { items.indices.contains(cursor) ? items[cursor] : nil }

    mutating func replaceDecision(_ item: Exercise, with peer: Exercise) {
        guard let i = items.firstIndex(of: item), pairs?[item] == nil else { return }
        items[i] = peer
    }

    mutating func removeQueuedReview(_ exercise: Exercise) {
        // Preserve the current board and its attempt, even when its own date changes.
        guard reviewsOnly, let index = items.firstIndex(of: exercise), index > cursor else { return }
        items.remove(at: index)
        pairs?[exercise] = nil
    }
}

public struct Practice: Codable, Sendable, Equatable {
    public internal(set) var daily: DailySession?
    var dailyCosts: [DailyKind: [Double]]?
    var measurements: ObservationLog?
    var gameAccounts: [Exercise: [GameAccount]]?
    var patternEdits: [Exercise: [PatternEdit]]?
    var comparisons: [EpisodeView]?
    var pairDisputes: [Exercise: Date]?
    var reservations: [Exercise: Date]?
    var puzzleAlternatives: Set<Exercise>?
    var thinkingHistory: [ThinkingAttempt]?
    var mixedViews: [MixedView]?
    var mixedDisputes: [Exercise: Date]?
    var labRecord: LabBook?
    var registrations: [TransferAnchor]?
    var skillBaselines: [SkillBaseline]?
    var repertoire: [OpeningID: Preparation]?
    var preparationResults: [String: PreparationResult]?
    var notebook: [Study]?
    var studyCards: [StudyCard]?
    public internal(set) var active: PracticeSet?
    public internal(set) var attempts: [Attempt] = []
    var historyLengths: [Int]?

    /// A daily recap or a set between positions still occupies the session.
    /// A standalone Lab run has its own launch and exposure rules.
    package var hasSavedSession: Bool { daily != nil || active != nil }

    public var answer: Attempt? {
        if let replay = active?.continuous?.answer { return replay }
        guard let id = active?.submitted, let last = attempts.last, last.id == id else { return nil }
        return last
    }

    public init() {}

    // Nil means a legacy library. Derive its schedule once, before changing any attempts.
    // Persistence must keep nil distinct from a deliberately emptied schedule.
    var reminders: [Exercise: Reminder]?
    var schedule: [Exercise: Reminder] {
        if let reminders { return reminders }
        var result = [Exercise: Reminder]()
        for attempt in attempts {
            result[attempt.exercise] = attempt.revisit ? Reminder(due: attempt.due, manual: true) : nil
        }
        return result
    }

    private mutating func preserveLegacySchedule() {
        if reminders == nil { reminders = schedule }
    }

    mutating func updateReminder(for exercise: Exercise, _ change: (Reminder?) -> Reminder?) {
        preserveLegacySchedule()
        let next = change(reminders?[exercise])
        reminders?[exercise] = next
    }

    mutating func start(items: [Exercise], minutes: Int, games: [LibraryGame] = [],
                        analyses: [String: GameAnalysis] = [:], now: Date = .now, fromInsights: Bool = false) {
        guard active == nil, !items.isEmpty else { return }
        var pairs = [Exercise: PairAssignment]()
        let index = games.indexed
        var exposure: Set<String>?
        var selected = [Exercise]()
        let holds = familyHolds(at: now)
        let protected = labProtectedBoards
        for item in items where !holds.contains(item) && !selected.contains(item) {
            if item.matchesAnyBoard(protected, in: index) { continue }
            if let sibling = item.sibling, selected.contains(sibling) { continue }
            // A named report or game gives away the source before the set begins.
            if let task = assignment(item, mode: .mixed, fromDaily: !fromInsights, guided: false, delay: nil,
                                     games: index, analyses: analyses, exposure: &exposure, now: now) {
                pairs[item] = task
            } else if item.isPunishment { continue }
            selected.append(item)
        }
        guard !selected.isEmpty else { return }
        active = PracticeSet(fromInsights: fromInsights ? true : nil, items: selected, minutes: minutes,
                             pairs: pairs.isEmpty ? nil : pairs)
    }

    public mutating func startMixed(_ deck: MixedDeck, count: Int) {
        guard active == nil, !deck.items.isEmpty, (1...10).contains(count) else { return }
        active = PracticeSet(items: Array(deck.items.prefix(count)).shuffled(), minutes: 0, mixed: UUID(), decisionMode: deck.mode)
    }

    /// Recheck after a background save or reopening an older session. Redraw
    /// only unanswered decisions, preserving moves, retries and reminders.
    mutating func recheckDecisionAnswers(in games: [String: LibraryGame], analyses: [String: GameAnalysis]) {
        guard var set = active, set.thinking == nil, set.mixed == nil, set.puzzleSet == nil,
              set.current != nil else { return }
        let committed = set.submitted != nil || set.run != nil || set.retry != nil || confidencePrompt != nil
        let first = set.cursor + (committed ? 1 : 0)
        for i in (first..<set.items.count).reversed() {
            let exercise = set.items[i]
            guard set.pairs?[exercise] == nil,
                  Decision(exercise, library: games)?.practiceAnswer(in: analyses) == nil else { continue }
            set.items.remove(at: i)
            if i == set.cursor { set.currentSeconds = nil }
        }
        if set.items.isEmpty && (daily != nil || !set.needsMore) {
            active = nil
            daily?.clearSlot()
        } else {
            active = set
        }
    }

    public mutating func skipUnavailableMixed(_ exercise: Exercise) {
        guard var set = active, set.mixed != nil, set.current == exercise, set.submitted == nil else { return }
        set.items.remove(at: set.cursor)
        active = set
    }

    mutating func startPuzzles(_ deck: PersonalPuzzles, count: Int) {
        guard active == nil, !deck.items.isEmpty, (1...10).contains(count) else { return }
        active = PracticeSet(items: Array(deck.items.prefix(count)).shuffled(), minutes: 0, puzzleSet: UUID())
        active?.combinationsOnly = deck.combinationsOnly
    }

    mutating func addSkillPuzzle(_ exercise: Exercise, skill: ExampleSkill?, combinationsOnly: Bool) {
        if active == nil {
            active = PracticeSet(skillSession: .init(skill: skill), items: [exercise], minutes: 0,
                                 puzzleSet: UUID(), combinationsOnly: combinationsOnly)
        } else if let set = active, set.ongoingPuzzles, set.current == nil, !set.items.contains(exercise) {
            active?.items.append(exercise)
        }
    }

    public mutating func finishSkillPuzzles() {
        guard active?.ongoingPuzzles == true, confidencePrompt == nil, active?.run?.pending == nil else { return }
        if answer != nil { advance() }
        guard var set = active else { return }
        set.items = Array(set.items.prefix(set.cursor))
        set.run = nil
        set.skillSession = nil
        active = set
    }

    public mutating func skipUnavailablePuzzle(_ exercise: Exercise) {
        guard var set = active, usesPuzzle(exercise), set.current == exercise, set.submitted == nil else { return }
        set.items.remove(at: set.cursor)
        set.run = nil
        active = set
    }

    /// Swap a recognized example without submitting an answer or changing its due date.
    @discardableResult
    public mutating func replaceRemembered(library: [LibraryGame], analyses: [String: GameAnalysis],
                                           now: Date = .now) -> Bool {
        guard confidencePrompt == nil, var set = active, let current = set.current, set.submitted == nil,
              set.run == nil, set.retryOf == nil else { return false }
        if let i = currentObservation { measurements?.mark(i, .recognized, at: now) }
        if set.ongoingPuzzles {
            // Keep the seen board in the exclusion list without recording an attempt.
            active?.weaknessReason = nil
            active?.cursor += 1
            return true
        }
        if set.unlimited || set.skipOnly {
            // Fixed sets must never draw a replacement from outside their selection.
            set.items.remove(at: set.cursor)
            set.pairs?[current] = nil
            active = set
            return true
        }
        if let task = set.pair {
            let key = task.episode.id
            sawDecision(current, session: key, now: now)
            let prompts = set.pairs
            set.items = Array(set.items.prefix(set.cursor)) + set.items.dropFirst(set.cursor).filter { prompts?[$0]?.episode.id != key }
            active = set
            return true
        }
        if let session = set.mixed {
            sawDecision(current, session: session, now: now)
            if let index = mixedViews?.lastIndex(where: { $0.session == session && $0.exercise == current }) {
                mixedViews?[index].recognized = true
            }
            let exclude = set.items + (mixedViews ?? []).filter { $0.session == session }.map(\.exercise)
            let deck = MixedDeck(games: library, analyses: analyses, practice: self, now: now, excluding: exclude,
                                 mode: set.decisionMode ?? .precision)
            guard let replacement = deck.items.first else { return false }
            set.items[set.cursor] = replacement
            active = set
            return true
        }
        let byID = library.indexed
        let keys = Set(set.items.compactMap { Decision($0, library: byID)?.position.practiceKey })
        let remaining = library.filter { item in !set.items.contains(where: { $0.gameID == item.id }) }
        let available = remaining.indexed
        let options = set.puzzleSet != nil
            ? PersonalPuzzles(games: library, analyses: analyses, practice: self, now: now, excluding: set.items,
                              combinationsOnly: set.combinationsOnly == true).items
            : queue(personal: current.gameID != nil, library: remaining, minutes: 15, now: now, analyses: analyses)
        guard let replacement = options.first(where: {
            guard !set.items.contains($0), let next = Decision($0, library: available) else { return false }
            return !keys.contains(next.position.practiceKey)
        }) else { return false }
        var exposure: Set<String>?
        if set.puzzleSet == nil, let task = assignment(replacement, mode: .mixed, fromDaily: true, guided: false, delay: nil,
                                                       games: byID, analyses: analyses, exposure: &exposure, now: now) {
            if set.pairs == nil { set.pairs = [:] }
            set.pairs?[replacement] = task
        } else if replacement.isPunishment { return false }
        set.items[set.cursor] = replacement
        active = set
        return true
    }

    @discardableResult
    public mutating func submit(_ move: Move, library: some GameLookup, analyses: [String: GameAnalysis] = [:],
                                now: Date = .now, decisionSeconds: Double = 0) -> Bool {
        guard confidencePrompt == nil, active?.thinking == nil, active?.submitted == nil, active?.run == nil, let exercise = active?.current,
              let decision = Decision(exercise, library: library),
              decision.position.legalMoves.contains(move) else { return false }
        if active?.pair != nil || exercise.isPunishment {
            return playPuzzle(move, exercise: exercise, expectedPly: 0, seconds: 0,
                              library: library, analyses: analyses, now: now)
        }
        if usesPuzzle(exercise), let plan = plan(for: exercise, library: library, analyses: analyses), plan.line.count > 1 {
            return playPuzzle(move, exercise: exercise, expectedPly: 0, seconds: 0,
                              library: library, analyses: analyses, now: now)
        }
        let mixed = mixedAttempt(for: exercise, library: library, analyses: analyses)
        guard active?.mixed == nil || mixed != nil else { return false }
        let time = (active?.currentSeconds ?? 0) + (decisionSeconds.isFinite ? max(0, decisionSeconds) : 0)
        if let i = currentObservation, measurements?.records[i].move == nil { measurements?.records[i].activeSeconds = time }
        if invite(currentObservation, move: move.uci, action: .decision, seconds: time,
                  due: schedule[exercise]?.due, now: now) { return true }
        let id = UUID()
        preserveLegacySchedule()
        let scheduled = reminders?[exercise] != nil
        commit(Attempt(id: id, exercise: exercise, submitted: now, uci: move.uci,
                       san: decision.position.san(move), revisit: scheduled, puzzleSet: active?.puzzleSet, mixed: mixed))
        if let result = decision.instantAssessment(move, mixed: mixed, set: active, library: library, analyses: analyses) {
            record(result, for: id, library: library, analyses: analyses)
        }
        return true
    }

    /// A repeat survives a pause, but can never become an attempt or a review grade.
    private mutating func commit(_ attempt: Attempt) {
        if active?.unscored == true {
            active?.continuous?.answer = attempt
        } else {
            attempts.append(attempt)
        }
        active?.submitted = attempt.id
    }

    public mutating func update(_ id: UUID, change: (inout Attempt) -> Void) {
        guard answer?.id == id, active?.unscored != true else { return }
        let old = attempts[attempts.count - 1]
        change(&attempts[attempts.count - 1])
        let current = attempts[attempts.count - 1]
        if old.revisit != current.revisit || old.intervalDays != current.intervalDays {
            scheduleReview(current.exercise, days: current.revisit ? current.intervalDays ?? 1 : nil, now: current.submitted)
        }
    }

    public mutating func record(_ assessment: Assessment, for id: UUID, library: some GameLookup,
                                analyses: [String: GameAnalysis] = [:], disputed: Bool = false) {
        if active?.continuous?.answer?.id == id {
            active?.continuous?.answer?.accept(assessment, library: library)
            return
        }
        guard let index = attempts.lastIndex(where: { $0.id == id }),
              let root = attempts[index].accept(assessment, library: library) else { return }
        attachSoundness(assessment, answer: id, board: root)
        let effects = attempts[index].grading(in: self, root: root, disputed: disputed)
        if let review = effects.review {
            grade(attempts[index], result: review, library: library, analyses: analyses)
            attempts[index].revisit = schedule[attempts[index].exercise] != nil
        }
        if let retry = effects.retry { active?.retry = retry }
    }

    public mutating func sawPairFeedback(_ id: UUID, now: Date = .now) {
        guard let i = attempts.lastIndex(where: { $0.id == id }), attempts[i].pair?.feedback == nil else { return }
        attempts[i].pair?.feedback = now
    }

    public mutating func addTime(_ seconds: Double) {
        guard var set = active, set.current != nil, set.minutes > 0, seconds.isFinite, seconds > 0 else { return }
        set.elapsed = (set.elapsed ?? 0) + seconds
        set.currentSeconds = (set.currentSeconds ?? 0) + seconds
        active = set
    }

    public func pace(personal: Bool) -> Double {
        observedPace(personal: personal) ?? 100
    }

    /// Keep the fallback budget separate from an estimate based on actual decisions.
    func observedPace(personal: Bool) -> Double? {
        let times = attempts.reversed().lazy.filter { ($0.exercise.gameID != nil) == personal }
            .compactMap(\.activeSeconds).filter { (5...600).contains($0) }.prefix(21).sorted()
        guard times.count >= 3 else { return nil }
        let median = (times[(times.count - 1) / 2] + times[times.count / 2]) / 2
        return min(240, max(40, median))
    }

    public func capacity(minutes: Int, personal: Bool) -> Int {
        let count = Int(Double(min(180, max(1, minutes)) * 60) / pace(personal: personal))
        return max(1, min(personal ? 270 : Sample.all.count, count))
    }

    public mutating func advance(seconds: Double = 0) {
        guard let answer else { return }
        addTime(seconds)
        if var set = active, set.minutes > 0, let elapsed = set.elapsed {
            attempts[attempts.count - 1].activeSeconds = set.currentSeconds
            set.currentSeconds = nil
            let remaining = Double(set.minutes) * 60 - elapsed
            if remaining < pace(personal: answer.exercise.gameID != nil) / 2 {
                set.items = Array(set.items.prefix(set.cursor + 1))
            }
            active = set
        }
        active?.retry = nil
        active?.weaknessReason = nil
        active?.cursor += 1
        active?.submitted = nil
        active?.continuous?.answer = nil
        active?.run = nil
    }

    public mutating func finishUnlimited() {
        guard active?.unlimited == true, confidencePrompt == nil, active?.run == nil else { return }
        if answer != nil { advance() }
        guard var set = active else { return }
        set.items = Array(set.items.prefix(set.cursor))
        set.pairs = set.pairs?.filter { set.items.contains($0.key) }
        set.continuous?.finished = true
        active = set
    }

    public mutating func advanceThinking(_ id: UUID) {
        guard let set = active?.thinking, set.answer == id else { return }
        active?.cursor += 1
        active?.thinking?.used = set.used + set.draft.seconds
        active?.thinking?.draft = ThinkingDraft(display: set.draft.display, lineLimit: set.draft.lineLimit)
        active?.thinking?.answer = nil
    }

    public mutating func finish() { active = nil }

    public mutating func removeGame(_ id: String) {
        daily?.removeGame(id)
        notebook?.removeAll { $0.gameID == id }
        reconcileStudyCards()
        measurements?.studyViews?.removeAll { $0.gameID == id }
        measurements?.reveals.removeAll { $0.exercise.gameID == id }
        measurements?.records.removeAll { $0.origin.gameID == id }
        gameAccounts = gameAccounts?.filter { $0.key.gameID != id }
        patternEdits = patternEdits?.filter { $0.key.gameID != id }
        comparisons?.removeAll { $0.source.gameID == id }
        pairDisputes = pairDisputes?.filter { $0.key.gameID != id }
        reservations = reservations?.filter { $0.key.gameID != id }
        puzzleAlternatives = puzzleAlternatives?.filter { $0.gameID != id }
        thinkingHistory?.removeAll { $0.exercise.gameID == id }
        mixedViews?.removeAll { $0.exercise.gameID == id }
        mixedDisputes = mixedDisputes?.filter { $0.key.gameID != id }
        labRecord?.removeGame(id)
        removeSkillGame(id)
        registrations?.removeAll { $0.source.gameID == id }
        if var entries = registrations {
            for i in entries.indices {
                entries[i].baseline.remove(id)
                entries[i].known.remove(id)
            }
            registrations = entries
        }
        reminders = schedule.filter { $0.key.gameID != id }
        attempts.removeAll { $0.exercise.gameID == id }
        if active?.items.contains(where: { $0.gameID == id }) == true { active = nil }
    }
}

public extension Practice {
    /// A verified second answer takes this position out of future puzzle sets.
    var ambiguousPuzzles: Set<Exercise> {
        var retired = puzzleAlternatives ?? []
        for answer in attempts where answer.score == .sound {
            if (answer.puzzle?.run.pending != nil && answer.pair?.line(for: answer.exercise).alternatives == nil) ||
                (answer.mixed?.proof.uniqueness != nil && answer.mixed?.proof.best != answer.uci) {
                retired.insert(answer.exercise)
            }
        }
        return retired
    }

    func plan(for exercise: Exercise, library: some GameLookup, analyses: [String: GameAnalysis]) -> PuzzlePlan? {
        guard !ambiguousPuzzles.contains(exercise),
              let decision = Decision(exercise, library: library) else { return nil }
        if let prompt = active?.pair, active?.current == exercise {
            guard !pairDisputed(exercise), let job = analyses[prompt.episode.gameID],
                  job.episode(at: prompt.episode.ply)?.id == prompt.episode.id else { return nil }
            let line = prompt.line(for: exercise)
            return line.trainable ? line.plan(decision.position) : nil
        }
        if exercise.isPunishment { return nil }
        if let run = active?.run, active?.current == exercise {
            return savedPlan(for: exercise, run: run, decision: decision, library: library, analyses: analyses)
        }
        guard case let .game(id, ply) = exercise, let item = library.game(withID: id),
              let job = analyses[id],
              PersonalPuzzles.verified(exercise, item: item, job: job, issued: active?.current == exercise) else { return nil }
        return job.puzzlePlan(at: ply, root: decision.position)
    }

    // An in-flight or deferred combination can predate single-solution screening.
    // Only finish that same line if the original evidence is still valid.
    private func savedPlan(for exercise: Exercise, run: PuzzleRun, decision: Decision,
                           library: some GameLookup, analyses: [String: GameAnalysis]) -> PuzzlePlan? {
        guard case let .game(id, ply) = exercise, let item = library.game(withID: id),
              let job = analyses[id], job.puzzleChecks?[ply]?.accepted != false,
              PersonalPuzzles.candidate(exercise, item: item, job: job, issued: true),
              let solution = job.results[ply]?.assessment else { return nil }
        if let plan = job.puzzlePlan(at: ply, root: decision.position), plan.line == run.line { return plan }
        // A later extension must not change a pending answer or deferred check.
        guard let original = PuzzlePlan(root: decision.position, solution: solution), original.line == run.line else { return nil }
        return original
    }

    func usesPuzzle(_ exercise: Exercise) -> Bool {
        guard active?.mixed == nil else { return false }
        if active?.current == exercise && (active?.pair != nil || exercise.isPunishment) { return true }
        return active?.puzzleSet != nil || active?.run != nil ||
            (schedule[exercise] != nil && attempts.contains { $0.exercise == exercise && $0.puzzle != nil })
    }

    @discardableResult
    mutating func playPuzzle(_ move: Move, exercise: Exercise, expectedPly: Int, seconds: Double,
                             library: some GameLookup, analyses: [String: GameAnalysis], now: Date = .now) -> Bool {
        guard confidencePrompt == nil, active?.current == exercise, active?.submitted == nil, usesPuzzle(exercise),
              let decision = Decision(exercise, library: library),
              let plan = plan(for: exercise, library: library, analyses: analyses) else { return false }
        var run = active?.run ?? PuzzleRun(plan: plan)
        guard run.line == plan.line, run.pending == nil, run.ply == expectedPly,
              let board = run.position(from: decision.position), board.legalMoves.contains(move) else { return false }
        daily?.playableSeconds = 0
        let elapsed = seconds.isFinite ? min(86400, max(0, seconds)) : 0
        if run.ply == 0, invite(currentObservation, move: move.uci, action: .puzzle(plan.line), seconds: elapsed,
                               due: schedule[exercise]?.due, now: now) { return true }
        run.seconds += elapsed
        if run.accept(move) {
            return complete(run, plan: plan, decision: decision, check: nil,
                            library: library, analyses: analyses, now: now)
        }
        if let check = decision.instantPuzzleCheck(move, run: run, pair: active?.pair, analyses: analyses) {
            return complete(run, plan: plan, decision: decision, check: check,
                            library: library, analyses: analyses, now: now)
        }
        active?.run = run
        return true
    }

    @discardableResult
    mutating func resolvePuzzle(_ id: UUID, check: Assessment?, library: some GameLookup,
                                analyses: [String: GameAnalysis], now: Date = .now) -> Bool {
        guard let exercise = active?.current, active?.submitted == nil,
              let run = active?.run, run.requestID == id, run.pending != nil,
              let decision = Decision(exercise, library: library),
              let plan = plan(for: exercise, library: library, analyses: analyses),
              plan.line == run.line else { return false }
        return complete(run, plan: plan, decision: decision, check: check,
                        library: library, analyses: analyses, now: now)
    }

    private mutating func complete(_ run: PuzzleRun, plan: PuzzlePlan, decision: Decision,
                                   check: Assessment?, library: some GameLookup, analyses: [String: GameAnalysis], now: Date) -> Bool {
        guard let exercise = active?.current, run.position(from: decision.position) != nil else { return false }
        let result = PuzzleResult(run: run, plan: plan, root: decision.position, retry: active?.retryOf != nil)
        let assessment = result.assessment(check, root: decision.position)
        guard let first = result.moves.first, let move = decision.position.parse(first),
              assessment.map({ decision.validate($0, for: move) }) ?? (run.pending != nil && check == nil)
        else { return false }
        preserveLegacySchedule()
        let id = UUID()
        if active?.unscored != true { completedPair(exercise, now: now) }
        commit(Attempt(id: id, exercise: exercise, submitted: now, uci: first,
                       pair: active?.pair, san: decision.position.san(move), revisit: schedule[exercise] != nil,
                       puzzleSet: active?.puzzleSet, puzzle: result))
        active?.run = nil
        if let assessment { record(assessment, for: id, library: library, analyses: analyses) }
        return true
    }

    mutating func recordDeferredPuzzle(_ check: Assessment, for id: UUID, library: some GameLookup,
                                       analyses: [String: GameAnalysis]) {
        guard let attempt = answer?.id == id ? answer : attempts.last(where: { $0.id == id }), let puzzle = attempt.puzzle,
              let decision = Decision(attempt.exercise, library: library),
              validDeferred(attempt, run: puzzle.run, decision: decision, library: library, analyses: analyses),
              let result = puzzle.assessment(check, root: decision.position) else { return }
        record(result, for: id, library: library, analyses: analyses)
    }

    private func validDeferred(_ attempt: Attempt, run: PuzzleRun, decision: Decision,
                               library: some GameLookup, analyses: [String: GameAnalysis]) -> Bool {
        if let task = attempt.pair {
            return !pairDisputed(attempt.exercise) &&
                analyses[task.episode.gameID]?.episode(at: task.episode.ply)?.id == task.episode.id &&
                task.line(for: attempt.exercise).plan(decision.position)?.line == run.line
        }
        return savedPlan(for: attempt.exercise, run: run, decision: decision, library: library, analyses: analyses) != nil
    }

    mutating func retryMisses(library: some GameLookup, analyses: [String: GameAnalysis]) {
        guard active?.current == nil, let id = active?.puzzleSet else { return }
        let protected = labProtectedBoards
        let missed = attempts.filter {
            $0.puzzleSet == id && $0.score == .miss &&
            !$0.exercise.matchesAnyBoard(protected, in: library) &&
            plan(for: $0.exercise, library: library, analyses: analyses) != nil
        }.map(\.exercise)
        guard !missed.isEmpty else { return }
        active = PracticeSet(items: missed, minutes: 0, puzzleSet: UUID(), retryOf: active?.retryOf ?? id,
                             combinationsOnly: active?.combinationsOnly)
    }

    func savedRetryAnalysis(for decision: Decision, analyses: [String: GameAnalysis]) -> Assessment? {
        guard let answer else { return nil }
        return active?.retry?.savedAnalysis(for: answer, decision: decision, analyses: analyses)
    }

    /// For ordinary decisions, never use the actual game move as a fallback.
    /// Samples have an authored example. Imported games require saved evidence.
    package func decisionHint(for decision: Decision, analyses: [String: GameAnalysis]) -> Move? {
        let exercise = decision.exercise
        if active?.mixed != nil, case let .game(id, ply) = exercise {
            guard let job = analyses[id], !job.disputed(ply), let proof = job.mixed?[ply]?.qualified,
                  proof.uniqueness != nil || active?.decisionMode == .practical, !ambiguousPuzzles.contains(exercise) else { return nil }
            return decision.position.parse(proof.best)
        }
        return decision.practiceAnswer(in: analyses)
    }

    @discardableResult
    mutating func requestHint(for exercise: Exercise, expectedPly: Int, seconds: Double = 0,
                              library: some GameLookup, analyses: [String: GameAnalysis], now: Date = .now) -> Bool {
        guard confidencePrompt == nil, let set = active, set.current == exercise, set.submitted == nil,
              let decision = Decision(exercise, library: library) else { return false }
        let mixed = mixedAttempt(for: exercise, library: library, analyses: analyses)
        guard set.mixed == nil || mixed != nil else { return false }
        let run: PuzzleRun
        var puzzle: PuzzleResult?
        if usesPuzzle(exercise), let plan = plan(for: exercise, library: library, analyses: analyses) {
            guard set.combinationsOnly != true || plan.line.count > 1 else { return false }
            var current = set.run ?? PuzzleRun(plan: plan)
            guard current.line == plan.line, current.pending == nil, current.ply == expectedPly,
                  current.position(from: decision.position) != nil else { return false }
            current.seconds += seconds.isFinite ? min(86400, max(0, seconds)) : 0
            puzzle = PuzzleResult(run: current, plan: plan, root: decision.position, retry: set.retryOf != nil)
            run = current
        } else {
            guard set.pair == nil, set.puzzleSet == nil, set.run == nil, expectedPly == 0, let move = decisionHint(for: decision, analyses: analyses)
            else { return false }
            run = PuzzleRun(line: [move.uci])
        }
        preserveLegacySchedule()
        let attempt = Attempt(id: UUID(), exercise: exercise, submitted: now, uci: nil, hint: run.line[run.ply],
                              pair: set.pair, san: "Hint", revisit: schedule[exercise] != nil, puzzleSet: set.puzzleSet, puzzle: puzzle, mixed: mixed)
        if !set.unscored { completedPair(exercise, now: now) }
        commit(attempt)
        active?.run = nil
        active?.retry = ImmediateRetry(run: run, showingHint: true)
        if !set.unscored && set.retryOf == nil && set.pair?.guided != true {
            grade(attempt, result: .miss, library: library, analyses: analyses)
            attempts[attempts.count - 1].revisit = schedule[exercise] != nil
        }
        return true
    }

    @discardableResult
    mutating func retryNow(_ id: UUID, library: some GameLookup, automatic: Bool = false) -> Bool {
        guard let answer, answer.id == id, answer.exercise == active?.current,
              let root = Decision(answer.exercise, library: library)?.position,
              let retry = ImmediateRetry.takeback(for: answer, from: active?.retry, root: root, automatic: automatic)
        else { return false }
        if !automatic, active?.unscored != true { attempts[attempts.count - 1].pair?.retried = .now }
        active?.retry = retry
        return true
    }

    mutating func endRetry() { active?.retry = nil }

    mutating func showRetryHint() { active?.retry?.showHint() }

    @discardableResult
    mutating func playRetry(_ move: Move, attempt: UUID, expectedPly: Int, library: some GameLookup,
                            analyses: [String: GameAnalysis] = [:]) -> Bool {
        guard let answer, answer.id == attempt, var retry = active?.retry,
              let decision = Decision(answer.exercise, library: library) else { return false }
        let firstInput = retry.awaitingRetryInput == true
        guard retry.play(move, expectedPly: expectedPly, answer: answer, decision: decision) else { return false }
        if firstInput, active?.unscored != true { attempts[attempts.count - 1].pair?.retried = .now }
        active?.retry = retry
        if let id = retry.run.requestID,
           let local = retry.mateCheck(move, answer: answer, decision: decision, analyses: analyses) {
            return resolveRetry(id, check: local, library: library)
        }
        return true
    }

    @discardableResult
    mutating func resolveRetry(_ id: UUID, check: Assessment, library: some GameLookup) -> Bool {
        guard let answer, var retry = active?.retry,
              let root = Decision(answer.exercise, library: library)?.position,
              retry.resolve(id, check: check, root: root, mixed: answer.mixed != nil) else { return false }
        active?.retry = retry
        if active?.unscored != true, answer.retiresPuzzleOnAlternative, retry.outcome == .alternative {
            if puzzleAlternatives == nil { puzzleAlternatives = [] }
            puzzleAlternatives?.insert(answer.exercise)
        }
        return true
    }
}
