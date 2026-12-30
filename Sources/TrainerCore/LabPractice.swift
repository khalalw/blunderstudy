import Foundation
import FSRS

public struct LabDecision: Codable, Sendable, Equatable {
    public let ply: Int
    public let submitted: Date
    public let before: LabOutcome?
    public let after: LabOutcome?
    public let best: String?
    public let reply: String?
    public let evidence: String
    var estimate: LabEstimate? = nil
    var comparison: LabComparison? = nil
    public var exact: Bool { evidence == EndgameTables.catalog }

    public func kept(_ goal: LabOutcome) -> Bool? {
        guard let before, before.preserves(goal), let after else { return nil }
        return after.preserves(goal)
    }
}

public enum LabSelection: String, Codable, Sendable {
    case fresh, due, chosen, retry, leadIn, defense, unfamiliar
}

public struct LabRun: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let seed: LabExercise
    public let selection: LabSelection
    public let started: Date
    let version: Int
    var settings: LabSettings?
    public internal(set) var hints: [LabHint]?
    public internal(set) var stop: CoachStop?
    var lessonAt: Date?
    public internal(set) var token = UUID()
    public internal(set) var line: LabLine
    public internal(set) var decisions = [LabDecision]()
    public internal(set) var pending: String?
    var submitted: Date?
    var claimMove: String?
    var checks: [LabCheck]?
    var relatedTo: String?
    var previousReplies: [String:Set<String>]?
    var endedOnMiss: Bool?
    public internal(set) var result: LabOutcome?
    public internal(set) var finished: Date?
    public internal(set) var feedback: Date?
    public internal(set) var seconds: Double = 0
    mutating func play(_ move: Move, now: Date) -> Bool {
        guard canMove, ply < 8192, line.board.legalMoves.contains(move) else { return false }
        if preferences.mode == .play && !line.board.needsTables {
            checks = (checks ?? []) + [LabCheck(id: UUID(), ply: ply, submitted: now)]
            push(move, now: now)
        } else {
            pending = move.uci
            submitted = now
        }
        return true
    }

    public var firstMiss: LabDecision? { decisions.first { $0.kept(seed.goal) == false } }
    public var side: BoardPerspective { seed.side }
    public var start: Int { seed.line.moves.count }
    public var ply: Int { line.moves.count }
    public var canMove: Bool { stop == nil && finished == nil && waiting == nil && line.board.turn == side && pending == nil }
    public var needsWork: Bool { stop == nil && finished == nil && waiting == nil && !canMove }

    init(seed: LabExercise, selection: LabSelection, now: Date, settings: LabSettings = LabSettings()) {
        self.settings = settings
        id = UUID()
        self.seed = seed
        self.selection = selection
        started = now
        version = 2
        line = seed.line
    }

    var valid: Bool {
        guard (checks ?? []).allSatisfy({ $0.ply >= start && $0.ply < ply && line.boards[$0.ply].turn == side }),
              (pending == nil) == (submitted == nil),
              !stoppedOnMiss || (finished != nil && result == nil && decisions.last?.ply == ply - 1 &&
                                 decisions.last?.kept(seed.goal) == false),
              (hints ?? []).allSatisfy({ hint in
                  (start...max(start, ply)).contains(hint.ply) && hint.ply <= ply &&
                  line.boards[hint.ply].turn == side && line.boards[hint.ply].legalMoves.contains { $0.from == hint.square }
              }),
              pending == nil || (finished == nil && stop == nil),
              stop == nil || (preferences.mode == .coach && !decisions.isEmpty && line.board.turn != side),
              finished != nil || (line.ended == nil && result == nil),
              seed.valid, line.boards.first == seed.line.boards.first,
              line.moves.starts(with: seed.line.moves), line.moves.count <= 8192,
              decisions.allSatisfy({ $0.ply >= start && $0.ply < ply && line.boards[$0.ply].turn == side }),
              pending == nil || (line.board.turn == side && line.board.legalMoves.contains { $0.uci == pending })
        else { return false }
        return true
    }

    mutating func push(_ move: Move, now: Date) {
        line.append(move)
        if let end = line.ended {
            result = line.board.turn == side ? end : end.opposite
            finished = now
        }
    }

    func exercise(at index: Int) -> LabExercise {
        if index == start { return seed }
        let grade = decisions.first { $0.ply == index }
        return LabExercise(source: seed.source, line: line.prefix(index), goal: seed.goal,
                           evidence: grade?.evidence ?? seed.evidence, estimate: grade?.estimate,
                           savedByPlayer: seed.savedByPlayer, studyID: seed.studyID,
                           referenceLichessID: seed.referenceLichessID)
    }
}

public enum LabWork: Sendable {
    case checked(LabDecision)
    case reply(Move)
    case claim
}

extension EndgameTables {
    func decision(in line: LabLine, move: Move, submitted: Date, coach: Bool) throws -> LabDecision {
        let options = try choices(line)
        let before = options.before
        let after = options.results[move]
        var reply: String?
        if let before, let after, !after.preserves(before) {
            var child = line
            child.append(move)
            if child.ended == nil { reply = try choices(child).best?.uci }
        }
        return LabDecision(ply: line.moves.count, submitted: submitted, before: before, after: after,
                           best: options.best?.uci, reply: reply, evidence: Self.catalog,
                           comparison: coach ? LabComparison(options, board: line.board, played: move) : nil)
    }

    public func advance(_ run: LabRun) throws -> LabWork {
        guard run.needsWork else { throw LabError.invalid }
        if let uci = run.pending {
            guard let move = run.line.board.parse(uci), let submitted = run.submitted else { throw LabError.invalid }
            return .checked(try decision(in: run.line, move: move, submitted: submitted,
                                         coach: run.preferences.mode == .coach))
        }
        let options = try choices(run.line)
        if options.before != .win && options.before != nil && (run.line.claimable || !run.line.intendedClaims.isEmpty) {
            return .claim
        }
        let chosen = run.preferences.difficulty == .maximum ? options.best : options.defense(avoiding: run.avoiding)
        guard let reply = chosen ?? options.principal else { throw LabError.unavailable }
        return .reply(reply)
    }
}

struct LabCard: Codable, Sendable, Equatable {
    let exercise: LabExercise
    var card: Card
    var path: LabPath?
}

public struct LabBook: Codable, Sendable, Equatable {
    public internal(set) var current: LabRun?
    public internal(set) var history = [LabRun]()
    var catalog: LabCatalog?
    var views: [LabView]?
    var baselines: [LabBaseline]?
    var cards = [String:LabCard]()
    public func due(at date: Date = .now) -> [LabExercise] {
        cards.values.filter { $0.card.due <= date }.sorted {
            ($0.card.due, $0.exercise.key) < ($1.card.due, $1.exercise.key)
        }.map(\.exercise)
    }

    var valid: Bool {
        current?.valid != false && history.allSatisfy(\.valid) &&
            cards.allSatisfy { $0.key == $0.value.exercise.key && $0.value.exercise.valid } &&
            catalog?.entries.allSatisfy { $0.seed.valid } != false
    }

    mutating func removeGame(_ id: String) {
        let removed = Set(history.filter { $0.seed.source.gameID == id }.map(\.id))
        if current?.seed.source.gameID == id {
            baselines?.removeAll { $0.run == current?.id }
            current = nil
        }
        views?.removeAll { $0.source.gameID == id }
        baselines?.removeAll { removed.contains($0.run) }
        baselines = baselines?.map {
            var anchor = $0
            anchor.games.remove(id)
            anchor.known.remove(id)
            anchor.analyzed.remove(id)
            return anchor
        }
        history.removeAll { $0.seed.source.gameID == id }
        catalog?.entries.removeAll { $0.seed.source.gameID == id }
        if let old = catalog?.deferred { catalog?.deferred = old.filter { $0.key.gameID != id } }
        cards = cards.filter { $0.value.exercise.source.gameID != id }
    }

    mutating func schedule(_ exercise: LabExercise, success: Bool, at date: Date, in run: LabRun) {
        guard run.selection != .retry, exercise.key != run.relatedTo else { return }
        let previous = cards[exercise.key]
        if let previous {
            guard run.selection == .due, run.seed.key == exercise.key, previous.card.due <= run.started,
                  previous.card.due <= date else { return }
        } else if success { return }
        let old = previous?.card ?? FSRSDefaults().createEmptyCard(now: date)
        guard var card = try? Practice.scheduler.next(card: old, now: date, grade: success ? .good : .again).card else { return }
        if !success {
            card.due = date.addingTimeInterval(86400)
            card.scheduledDays = 1
        }
        cards[exercise.key] = LabCard(exercise: exercise, card: card, path: previous?.path)
    }

    mutating func resolve(_ work: LabWork, in run: inout LabRun, now: Date) -> Bool {
        guard run.needsWork else { return false }
        switch work {
        case .checked(let verdict):
            guard let uci = run.pending, let move = run.line.board.parse(uci),
                  verdict.ply == run.ply, verdict.submitted == run.submitted else { return false }
            record(verdict, in: &run)
            run.pending = nil
            run.submitted = nil
            run.push(move, now: now)
            run.finishDecision(verdict, now: now)
        case .reply(let move):
            guard run.pending == nil, run.line.board.turn != run.side,
                  run.line.board.legalMoves.contains(move) else { return false }
            run.push(move, now: now)
        case .claim:
            guard run.pending == nil, run.line.claimable || !run.line.intendedClaims.isEmpty else { return false }
            run.claimMove = run.line.intendedClaims.first?.uci
            run.result = .draw
            run.finished = now
        }
        return true
    }
}

extension Practice {
    public var lab: LabBook { labRecord ?? LabBook() }
    mutating func editLab(_ change: (inout LabBook) -> Void) {
        if labRecord == nil { labRecord = LabBook() }
        change(&labRecord!)
    }
}

public extension Library {
    var lab: LabBook { practice.lab }

    // Older daily sessions own their ending until that turn closes.
    var standaloneLab: LabRun? { practice.dailyOwnsLab ? nil : lab.current }
    var labCheckPending: Bool { lab.current?.waiting != nil || lab.current?.pending != nil }
    var hasPausedLab: Bool {
        guard !labOnScreen, let run = standaloneLab else { return false }
        return run.finished == nil || labCheckPending
    }

    var labBlocksBackgroundWork: Bool { labOnScreen }
    var labBlocksOtherPractice: Bool { labOnScreen || practice.dailyOwnsLab }

    func labHidesFeedback(on board: Position) -> Bool {
        let protected = practice.labProtectedBoards
        return !protected.isEmpty && protected.contains(board.practiceKey)
    }

    func validForLab(_ exercise: LabExercise) -> Bool {
        // A paused puzzle can block a new launch. Once playing, the Lab
        // protects its own board too, so don't apply the preview gate again.
        exercise.valid && exercise.eligible(in: games, practice: practice, analyses: analyses) &&
            (lab.current != nil || canPreviewLab(exercise.line.board))
    }

    func chooseLab(_ candidates: [LabExercise]) -> LabExercise? {
        let seen = lab.seenPositions
        let fresh = candidates.filter { !seen.contains($0.line.key) && validForLab($0) }
        return fresh.first { $0.source.gameID != nil } ?? fresh.first ??
            candidates.filter { validForLab($0) && $0.line.key != lab.history.last?.seed.line.key }.randomElement()
    }

    @discardableResult
    func startLab(_ exercise: LabExercise, selection: LabSelection = .fresh, relatedTo: String? = nil,
                  settings: LabSettings = LabSettings(), now: Date = .now) -> Bool {
        guard lab.current == nil, validForLab(exercise) else { return false }
        if selection == .due {
            guard let card = lab.cards[exercise.key], card.card.due <= now, card.exercise.source == exercise.source,
                  card.exercise.line.boards[0] == exercise.line.boards[0],
                  card.exercise.line.moves == exercise.line.moves else { return false }
        }
        if let relatedTo {
            guard let path = lab.cards[relatedTo]?.path, path.available <= now,
                  path.stage == selection || (selection == .defense && path.stage == .leadIn) else { return false }
        }
        return edit { practice in
            practice.editLab { $0.start(exercise, selection: selection, relatedTo: relatedTo, settings: settings, now: now) }
        }
    }

    @discardableResult
    internal func mutateLab(_ token: UUID, context: TrainingContext? = nil, _ change: (inout LabBook, inout LabRun) -> Bool) -> Bool {
        var book = lab
        guard var run = book.current, run.token == token, change(&book, &run) else { return false }
        run.token = UUID()
        book.current = run
        return edit(context: context) {
            $0.labRecord = book
            if case .ending = $0.daily?.current { $0.daily?.current = .ending(run.id) }
        }
    }

    @discardableResult
    func playLab(_ move: Move, token: UUID, now: Date = .now, seconds: Double = 0,
                 context: TrainingContext? = nil) -> Bool {
        guard practice.labConfidencePrompt == nil, let run = lab.current, run.token == token,
              run.canMove, run.ply < 8192, run.line.board.legalMoves.contains(move) else { return false }
        var next = practice
        let elapsed = seconds.isFinite ? max(0, seconds) : 0
        if run.ply == run.start, next.invite(next.labObservation, move: move.uci, action: .lab,
            seconds: run.seconds + elapsed, due: lab.cards[run.seed.key]?.card.due, now: now) {
            next.labRecord?.current?.seconds += elapsed
            return edit(context: context) { $0 = next }
        }
        return mutateLab(token, context: context) { _, run in run.play(move, now: now) }
    }

    @discardableResult
    func applyLab(_ work: LabWork, token: UUID, now: Date = .now) -> Bool {
        guard !Task.isCancelled, let run = lab.current, validForLab(run.seed) else { return false }
        return mutateLab(token) { book, run in book.resolve(work, in: &run, now: now) }
    }

    @discardableResult
    func claimLab(_ token: UUID, by intended: Move? = nil, now: Date = .now) -> Bool {
        mutateLab(token) { _, run in
            guard practice.labConfidencePrompt == nil, run.canMove, intended.map({ run.line.intendedClaims.contains($0) }) ?? run.line.claimable else { return false }
            run.claimMove = intended?.uci
            run.result = .draw
            run.finished = now
            return true
        }
    }

    func labFeedback(_ token: UUID, now: Date = .now) {
        mutateLab(token) { book, run in
            guard run.feedback == nil, run.waiting == nil, run.finished != nil || run.stop != nil else { return false }
            run.feedback = now
            book.register(run, games: games, analyses: analyses, now: now)
            return true
        }
    }

    @discardableResult
    func retryLab(_ token: UUID, seconds: Double = 0, now: Date = .now) -> Bool {
        mutateLab(token) { book, run in
            guard run.waiting == nil, run.finished != nil || run.stop == .slip, let at = run.retryPly else { return false }
            if seconds.isFinite { run.seconds += max(0, seconds) }
            if run.finished == nil { run.finished = now }
            book.archive(run, at: now)
            run = LabRun(seed: run.exercise(at: at), selection: .retry, now: now, settings: run.preferences)
            return true
        }
    }

    @discardableResult
    func leaveLab(_ token: UUID, end: Bool, seconds: Double = 0, now: Date = .now) -> Bool {
        guard lab.current?.token == token, !end || !practice.dailyOwnsLab else { return false }
        guard edit({ $0.labRecord?.leave(end: end, seconds: seconds, now: now) }) else { return false }
        labOnScreen = false
        return true
    }
}

extension LabBook {
    mutating func start(_ exercise: LabExercise, selection: LabSelection, relatedTo: String?, settings: LabSettings, now: Date) {
        if exercise.source.collection != nil && selection == .chosen { insert(exercise) }
        var run = LabRun(seed: exercise, selection: selection, now: now, settings: settings)
        run.relatedTo = relatedTo
        if selection == .defense { run.previousReplies = priorReplies(to: exercise) }
        current = run
    }

    mutating func leave(end: Bool, seconds: Double = 0, now: Date) {
        guard var run = current else { return }
        if seconds.isFinite { run.seconds += max(0, seconds) }
        run.token = UUID()
        if end {
            if run.finished == nil { run.finished = now }
            for check in run.checks ?? [] {
                run.decisions.append(LabDecision(ply: check.ply, submitted: check.submitted, before: nil,
                                                 after: nil, best: nil, reply: nil, evidence: "Interrupted"))
            }
            if let uci = run.pending, let move = run.line.board.parse(uci), let submitted = run.submitted {
                run.decisions.append(LabDecision(ply: run.ply, submitted: submitted, before: nil,
                                                 after: nil, best: nil, reply: nil, evidence: "Interrupted"))
                run.push(move, now: now)
            }
            run.checks = nil
            run.pending = nil
            run.submitted = nil
            archive(run, at: now)
            current = nil
        } else {
            // Invalidate an in-flight result even if its worker ignores cancellation.
            run.checks = run.checks?.map { LabCheck(id: UUID(), ply: $0.ply, submitted: $0.submitted) }
            current = run
        }
    }
}
