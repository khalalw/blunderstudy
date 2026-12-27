import Foundation

public enum TrainingMode: String, Codable, CaseIterable, Sendable {
    case daily = "Daily practice", thinking = "Thinking practice"
    case practical = "Practical", precision = "Precision", puzzles = "Personal puzzles"
    case punishment = "Punish my mistakes", prevention = "Prevention", lab = "Endgame Lab"
}

extension PracticeSet {
    func trainingMode(_ item: Exercise) -> TrainingMode {
        if thinking != nil { return .thinking }
        if mixed != nil { return decisionMode == .practical ? .practical : .precision }
        if puzzleSet != nil { return .puzzles }
        if pairs?[item]?.fromDaily == false { return item.isPunishment ? .punishment : .prevention }
        return .daily
    }
}

// One occasion per selected board, including selections that never reached the screen.
// Dates describe wall time. Ordinals resolve equal dates and survive pause and relaunch.
struct TrainingObservation: Codable, Sendable, Equatable {
    enum Origin: Hashable, Codable, Sendable {
        case exercise(Exercise)
        case lab(LabSource)

        var gameID: String? {
            switch self {
            case .exercise(let exercise): exercise.gameID
            case .lab(let source): source.gameID
            }
        }
    }

    struct Event: Codable, Sendable, Equatable {
        enum Kind: String, Codable, Sendable {
            case selected, displayed, recognized, committed, hint, retry, feedback, solution, closed
        }
        let kind: Kind
        let at: Date
        let order: Int
    }

    let id: UUID
    let session: UUID
    let origin: Origin
    let mode: TrainingMode
    let board: String
    let family: String
    let pool: MaterialPool?
    let guided: Bool
    let retry: Bool
    let policy: Int
    let detector: Int
    let rules: Int
    var events = [Event]()
    var context: String?
    // Ply relative to this exercise's start. Legacy decisions have no entry.
    // Immediate retries cannot replace any part of the graded first line.
    var interactions: [Int: TrainingContext]?
    var latestRetry: TrainingContext?

    mutating func record(_ input: TrainingContext, ply: Int) {
        if interactions == nil { interactions = [:] }
        if interactions?[ply] == nil { interactions?[ply] = input }
    }
    var priorBoard: Bool?
    var priorFamily: Bool?
    var due: Date?
    var scheduled: Bool?
    var move: String?
    var answer: UUID?
    var activeSeconds: Double?
    var soundness: Soundness?
    var invitation: Invitation?
    // Older answers may have been displayed before we tracked a graded verdict.
    var skillMethod: Int?
    var gradedFeedback: Date?
    var skills: Set<DecisionContext>?

    func has(_ kind: Event.Kind) -> Bool { events.contains { $0.kind == kind } }
}

struct ObservationLog: Codable, Sendable, Equatable {
    var records = [TrainingObservation]()
    var changes: [ChangedVisit]?
    var studyViews: [StudyViewRecord]?
    var order = 0
    struct Reveal: Codable, Sendable, Equatable {
        let exercise: Exercise
        let board: String
        let at: Date
        let order: Int
    }
    var reveals = [Reveal]()

    mutating func disclose(_ key: String, except id: UUID? = nil, at now: Date) {
        for i in records.indices where records[i].id != id && records[i].board == key &&
            records[i].has(.displayed) && !records[i].has(.closed) {
            mark(i, .solution, at: now)
        }
    }

    mutating func reveal(_ exercise: Exercise, board: Position, at now: Date) {
        disclose(board.practiceKey, at: now)
        order += 1
        reveals.append(Reveal(exercise: exercise, board: board.practiceKey, at: now, order: order))
    }

    func valid(in games: [String: LibraryGame]) -> Bool {
        var copy = self
        return copy.isolateInvalid(in: games) == 0
    }

    mutating func isolateInvalid(in games: [String: LibraryGame]) -> Int {
        var ids = Set<UUID>(), sequence = Set<Int>()
        let original = (changes?.count ?? 0) + records.count + reveals.count
        // These visits are ordered lessons. A missing prerequisite invalidates its dependents.
        for (index, visit) in (changes ?? []).enumerated() {
            guard visit.valid, ChangedPosition.allCases.indices.contains(index),
                  ChangedPosition.allCases[index] == visit.proof.position, ids.insert(visit.id).inserted else {
                changes = changes.map { Array($0.prefix(index)) }
                break
            }
        }
        let limit = order
        records.removeAll { row in
            guard !ids.contains(row.id), (row.policy == 1 || (row.policy == 2 && row.mode == .lab)),
                  row.invitation?.valid != false, row.events.first?.kind == .selected,
                  row.has(.committed) == (row.move != nil),
                  row.has(.displayed) == (row.priorBoard != nil && row.priorFamily != nil),
                  row.activeSeconds.map({ $0.isFinite && $0 >= 0 }) ?? true else { return true }
            var last = 0
            for event in row.events {
                guard event.order > last, event.order <= limit, !sequence.contains(event.order) else { return true }
                last = event.order
            }
            if case .exercise(let exercise) = row.origin {
                guard let decision = Decision(exercise, library: games),
                      row.board == decision.position.practiceKey,
                      row.move.map({ decision.position.parse($0)?.uci == $0 }) ?? true else { return true }
            } else if let id = row.origin.gameID, games[id] == nil { return true }
            ids.insert(row.id)
            sequence.formUnion(row.events.lazy.map(\.order))
            return false
        }
        reveals.removeAll { reveal in
            reveal.order <= 0 || reveal.order > limit || reveal.exercise.practiceKey(in: games) != reveal.board ||
                !sequence.insert(reveal.order).inserted
        }
        return original - (changes?.count ?? 0) - records.count - reveals.count
    }

    mutating func mark(_ index: Int, _ kind: TrainingObservation.Event.Kind, at date: Date) {
        if kind != .retry && records[index].has(kind) { return }
        order += 1
        if kind == .closed, records[index].pending != nil {
            records[index].invitation?.state = .abandoned
            records[index].invitation?.action = nil
        } else if [.solution, .hint, .feedback, .recognized].contains(kind), records[index].invitation?.state == .selected {
            records[index].invitation?.state = .ineligible
        }
        records[index].events.append(.init(kind: kind, at: date, order: order))
    }

    mutating func select(_ origin: TrainingObservation.Origin, session: UUID, mode: TrainingMode,
                         position: Position, family: String, pool: MaterialPool?,
                         guided: Bool, retry: Bool, now: Date) {
        records.append(TrainingObservation(id: UUID(), session: session, origin: origin, mode: mode,
            board: position.practiceKey, family: family, pool: pool, guided: guided, retry: retry,
            policy: mode == .lab ? 2 : 1, detector: MaterialReview.version, rules: ReviewedMove.rulesVersion,
            skillMethod: mode == .lab ? SkillBaseline.method : SkillBaseline.personalMethod))
        mark(records.count - 1, .selected, at: now)
    }

    func index(_ session: UUID?, _ origin: TrainingObservation.Origin) -> Int? {
        guard let session else { return nil }
        return records.lastIndex { $0.session == session && $0.origin == origin && !$0.has(.closed) }
    }
}

extension Practice {
    /// A paused decision already shown to the player resumes directly on their turn.
    public var awaitingFirstDisplay: Bool {
        guard let i = currentObservation else { return false }
        return measurements?.records[i].has(.displayed) == false
    }

    var currentObservation: Int? {
        guard let set = active, let exercise = set.current else { return nil }
        return measurements?.index(set.observationID, .exercise(exercise))
    }

    public var awaitingLabDisplay: Bool {
        guard let i = labObservation else { return false }
        return measurements?.records[i].has(.displayed) == false
    }

    var labObservation: Int? {
        guard let run = lab.current else { return nil }
        return measurements?.index(run.id, .lab(run.seed.source))
    }

    // Called inside the same transaction as the session change. No views are inferred
    // from a selected item, scheduled reminder or an engine job.
    mutating func trackChanges(from old: Practice, games: some GameLookup, analyses: [String: GameAnalysis],
                               now: Date = .now, context: TrainingContext? = nil) {
        let changedSet = old.active?.observationID != active?.observationID
        if changedSet || old.active?.items != active?.items || old.active?.cursor != active?.cursor {
            if let previous = old.active, let session = previous.observationID {
                for item in previous.items.dropFirst(previous.cursor) where
                    changedSet || active?.items.dropFirst(active?.cursor ?? 0).contains(item) != true {
                    if let i = measurements?.index(session, .exercise(item)) {
                        measurements?.mark(i, .closed, at: now)
                    }
                }
            }
            if let set = active, let session = set.observationID {
                for item in set.items.dropFirst(set.cursor) where changedSet || old.active?.items.contains(item) != true {
                    guard let decision = Decision(item, library: games) else { continue }
                    let pair = set.pairs?[item]
                    let source = item.gameID.flatMap { games.game(withID: $0) }
                    // Bind both roles to the position before the mistake, including transpositions.
                    let root = item.isPunishment ? decision.previous ?? decision.position : decision.position
                    if measurements == nil { measurements = ObservationLog() }
                    measurements?.select(.exercise(item), session: session, mode: set.trainingMode(item),
                        position: decision.position, family: root.practiceKey, pool: source.map(MaterialPool.init),
                        guided: pair?.guided == true, retry: set.retryOf != nil || set.unscored, now: now)
                }
            }
        }
        if let i = currentObservation, let set = active, let exercise = set.current {
            let answer = self.answer
            let thought = set.thinking?.answer.flatMap { id in thoughts.last { $0.id == id } }
            let first = thought?.draft.line.first ?? answer?.uci ?? set.run?.prefix.first ?? set.run?.pending
            if let first, measurements?.records[i].move == nil {
                measurements?.records[i].move = first
                measurements?.records[i].due = old.schedule[exercise]?.due
                if measurements?.records[i].activeSeconds == nil {
                    measurements?.records[i].activeSeconds = thought?.draft.seconds ?? set.run?.seconds ?? answer?.puzzle?.run.seconds
                }
                measurements?.mark(i, .committed, at: thought?.submitted ?? answer?.submitted ?? now)
            }
            if measurements?.records[i].move != nil, measurements?.records[i].scheduled == nil {
                measurements?.records[i].scheduled = old.schedule[exercise]?.card != nil
            }
            if first != nil, old.answer == nil, old.active?.run == nil, old.active?.thinking?.answer == nil,
               let decision = Decision(exercise, library: games) {
                captureRoot(i, decision: decision, analyses: analyses)
            }
            if let id = set.submitted ?? set.thinking?.answer, measurements?.records[i].answer != id {
                measurements?.records[i].answer = id
                if let result = answer?.assessment ?? thought?.checks[0], let board = Decision(exercise, library: games)?.position {
                    attachSoundness(result, answer: id, board: board)
                }
            }
            if answer?.hint != nil { measurements?.mark(i, .hint, at: now) }
            if let context, let previous = old.active, old.currentObservation == i {
                if let retry = previous.retry, let next = set.retry {
                    if retry.run != next.run || retry.outcome != next.outcome || retry.showingHint != next.showingHint {
                        measurements?.records[i].latestRetry = context
                    }
                } else if previous.submitted != set.submitted || previous.run != set.run ||
                            old.confidencePrompt == nil && confidencePrompt != nil {
                    measurements?.records[i].record(context, ply: previous.run?.ply ?? 0)
                }
            }
            // A timed takeback alone isn't a retry. Count the player's next move.
            let previous = old.active?.retry
            if let retry = set.retry, retry.awaitingRetryInput != true,
               previous?.awaitingRetryInput == true ||
                (retry.outcome == nil && (previous == nil || previous?.outcome == .missed)) {
                measurements?.mark(i, .retry, at: now)
            }
        }
        if old.lab.current?.id != lab.current?.id {
            if let i = old.labObservation { measurements?.mark(i, .closed, at: now) }
            if let run = lab.current {
                let source = run.seed.source.gameID.flatMap { games.game(withID: $0) }
                if measurements == nil { measurements = ObservationLog() }
                measurements?.select(.lab(run.seed.source), session: run.id, mode: .lab,
                    position: run.seed.line.board, family: run.seed.line.board.labFamily,
                    pool: source.map(MaterialPool.init), guided: run.selection == .chosen,
                    retry: run.selection == .retry, now: run.started)
            }
        }
        if let i = labObservation, let run = lab.current {
            if let context, let previous = old.lab.current, previous.id == run.id,
               previous.ply != run.ply || previous.pending != run.pending || previous.hints?.count != run.hints?.count ||
                old.labConfidencePrompt == nil && labConfidencePrompt != nil {
                measurements?.records[i].record(context, ply: previous.ply - previous.start)
            }
            if measurements?.records[i].soundness == nil, let first = run.decisions.first, first.ply == run.start {
                measurements?.records[i].soundness = run.seed.line.board.legalMoves.count == 1 ? Soundness(.forced) : first.soundness
            }
            if measurements?.records[i].answer == nil, run.ply > run.start || run.pending != nil {
                measurements?.records[i].answer = run.id
            }
            if (run.ply > run.start || run.pending != nil || labConfidencePrompt != nil),
               measurements?.records[i].scheduled == nil {
                measurements?.records[i].scheduled = run.selection == .due
            }
            if run.assisted { measurements?.mark(i, .hint, at: now) }
            if let feedback = run.feedback, measurements?.records[i].has(.feedback) == false {
                let observationID = measurements?.records[i].id
                measurements?.mark(i, .feedback, at: feedback)
                measurements?.disclose(run.seed.line.board.practiceKey, except: observationID, at: feedback)
            }
            if measurements?.records[i].move == nil, run.ply > run.start || run.pending != nil {
                measurements?.records[i].move = run.ply > run.start ? run.line.moves[run.start].uci : run.pending
                measurements?.records[i].due = old.lab.cards[run.seed.key]?.card.due
                measurements?.mark(i, .committed, at: run.submitted ?? now)
            }
        }
    }

    mutating func display(_ i: Int, position: Position, games index: some GameLookup, now: Date,
                          rate: Int?, draw: Int) {
        guard let record = measurements?.records[i], !record.has(.displayed),
              position.practiceKey == record.board else { return }
        let earlier = measurements?.records ?? []
        func matches(_ item: Exercise) -> Bool {
            if case .exercise(item) = record.origin { return true }
            guard let past = item.practicePosition(in: index),
                  past.turn == position.turn, past.pieces == position.pieces else { return false }
            return past.practiceKey == record.board
        }
        let key = position.referenceKey.base64EncodedString()
        let revealed = measurements?.reveals.contains { $0.board == record.board } == true
        let studied = measurements?.studyViews?.contains { $0.board == record.board } == true
        let changed = changedVisits.contains { $0.proof.line.board.practiceKey == record.board }
        let relatedChange = !changedVisits.isEmpty && position.needsTables && ChangedPosition.families.contains(position.labFamily)
        let seen = changed || studied || revealed || earlier.contains { $0.board == record.board && $0.has(.displayed) } ||
            attempts.contains { matches($0.exercise) } || (mixedViews ?? []).contains { matches($0.exercise) } ||
            (lab.views ?? []).contains { $0.key == key }
        measurements?.records[i].priorBoard = seen
        let related = seen || relatedChange || (mixedViews ?? []).contains { $0.exercise.practiceKey(in: index) == record.family } || earlier.contains { $0.family == record.family && $0.has(.displayed) } ||
            (lab.views ?? []).contains { $0.family == record.family }
        measurements?.records[i].priorFamily = related
        if record.mode == .thinking, let set = active?.thinking {
            measurements?.records[i].context = set.draft.context(mode: set.mode, clock: set.clock)
        } else if case .lab(let source) = record.origin, let seed = lab.current?.seed {
            measurements?.records[i].context = source.pool + " · " + seed.goal.rawValue
        }
        let eligible = !record.retry && !record.guided && position.legalMoves.count > 1 &&
            !record.has(.committed) && !record.has(.hint) && !record.has(.solution) && !record.has(.feedback)
        measurements?.records[i].invitation = Invitation(eligible: eligible, rate: rate ?? record.mode.confidenceRate, draw: min(99, max(0, draw)))
        measurements?.mark(i, .displayed, at: now)
    }
}

public extension Library {
    func revealedSolution(_ exercise: Exercise) {
        guard let decision = Decision(exercise, library: gamesByID), exercise.gameID != nil else { return }
        edit {
            if $0.measurements == nil { $0.measurements = ObservationLog() }
            $0.measurements?.reveal(exercise, board: decision.position, at: .now)
        }
    }

    func displayExercise(_ exercise: Exercise, session: UUID? = nil, now: Date = .now,
                         rate: Int? = nil, draw: Int = Int.random(in: 0..<100)) {
        guard let set = practice.active, set.current == exercise, set.submitted == nil,
              set.thinking?.answer == nil, let decision = Decision(exercise, library: gamesByID) else { return }
        guard let i = practice.currentObservation else { sawDecision(exercise, session: session); return }
        guard practice.measurements?.records[i].has(.displayed) == false else { return }
        edit {
            $0.display(i, position: decision.position, games: gamesByID, now: now, rate: rate, draw: draw)
            if exercise.gameID != nil { $0.sawDecision(exercise, session: session, now: now) }
        }
    }

    func displayLab(_ run: LabRun, rate: Int? = nil, draw: Int = Int.random(in: 0..<100)) {
        guard lab.current?.id == run.id, let i = practice.labObservation,
              practice.measurements?.records[i].has(.displayed) == false else { return }
        edit { $0.display(i, position: run.seed.line.board, games: gamesByID, now: .now, rate: rate, draw: draw) }
    }

    func displayedFeedback(_ id: UUID, solution: Bool = false) {
        let event: TrainingObservation.Event.Kind = solution ? .solution : .feedback
        guard let log = practice.measurements, let i = log.records.lastIndex(where: { $0.answer == id }) else { return }
        let row = log.records[i]
        guard !row.has(event) || log.records.contains(where: {
            $0.id != row.id && $0.board == row.board && $0.has(.displayed) && !$0.has(.closed) && !$0.has(.solution)
        }) else { return }
        edit {
            $0.measurements?.mark(i, event, at: .now)
            $0.measurements?.disclose(row.board, except: row.id, at: .now)
        }
    }
}
