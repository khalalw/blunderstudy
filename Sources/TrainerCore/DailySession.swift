import Foundation

/// A daily turn has exactly one native owner. Keep grades, engine lines and
/// scheduler cards with that owner even after the turn closes.
public enum DailyTurn: Hashable, Codable, Sendable {
    case personal(UUID), reference(UUID), ending(UUID), study(UUID)
}

public enum DailyKind: String, Codable, Sendable {
    case decision, puzzle, practical, reference, ending, sample, study
}

public struct DailyResult: Codable, Sendable, Equatable {
    static let replayReason = "Extra practice without a new grade."
    public let kind: DailyKind
    public let due: Bool
    public let reason: String
    public let seconds: Double
    public let completed: Bool
    var review: DailyReview?
}

/// A set's observation ID is not the answer ID. For study recall the prompt
/// itself owns the first reply, so retain it when closing the slot.
enum DailyReview: Codable, Sendable, Equatable {
    case attempt(UUID, DecisionContext?)
    case reference(UUID)
    case ending(UUID)
    case study(StudyReturn)
}

struct DailyUse: Codable, Sendable, Equatable {
    var game: String?
    var relatedGames: Set<String>?
    var allGames: Set<String> {
        var result = relatedGames ?? []
        if let game { result.insert(game) }
        return result
    }
    var sources: Set<String>?
    var board: String?
    var sibling: String?
    var precedingBoard: String?
    var family: String?
    var focus: DecisionContext?
    var skill: ExampleSkill?
    // Feedback may stay open past the next review date.
    var selectedAt: Date?
}

struct DailySlot: Codable, Sendable, Equatable {
    let kind: DailyKind
    let due: Bool
    let reason: String
    var use = DailyUse()
    var replay = false
    var skill: ExampleSkill?
    var referenceKey: String?
    var study: StudyReturn?
    // Suppress study matches for later decisions in a paused combination.
    var protectedBoards: Set<String>?
}

public enum DailyEmphasis: String, Codable, Sendable {
    case balanced, games, variety, catchUp
}

public struct DailySession: Identifiable, Codable, Sendable, Equatable {
    public private(set) var id = UUID()
    public let minutes: Int
    public let count: Int
    public var unlimited: Bool { minutes == 0 }
    public var completed: Int { results.filter(\.completed).count }
    public internal(set) var elapsed = 0.0
    public internal(set) var currentSeconds = 0.0
    var playable: Double?
    public internal(set) var playableSeconds: Double {
        get { playable ?? 0 }
        set { playable = newValue }
    }
    public internal(set) var current: DailyTurn?
    public internal(set) var finished = false
    public internal(set) var results = [DailyResult]()
    /// Changes once per transition, independent of checkpoint writes.
    public internal(set) var nextID = UUID()
    /// Display only after the player has committed.
    public var reason: String? { slot?.reason }
    public var isScheduledReview: Bool { slot?.due == true }

    public var focusedStudy: Bool { studiesOnly == true }
    public var studyAnswered: Bool { slot?.study?.finished == true }
    public var studyAnswer: String? { slot?.study?.answer }
    var studiesOnly: Bool?
    // Earlier study sessions allowed both first attempts and reviews.
    var studyGroup: StudyReviewGroup?
    let samples: Bool
    let seed: UInt64
    var emphasis: DailyEmphasis?
    var slot: DailySlot?
    var used = [DailyUse]()
    var referencesUnavailable = false

    private enum CodingKeys: String, CodingKey {
        case emphasis, studiesOnly, studyGroup, id, minutes, count, elapsed, currentSeconds, playable = "playableSeconds"
        case current, finished, results, nextID, samples, seed, slot, used, referencesUnavailable
    }

    var remaining: Double { unlimited ? .infinity : Double(minutes * 60) - elapsed }

    func matches(_ other: Self?) -> Bool {
        id == other?.id && nextID == other?.nextID && current == other?.current && !finished && other?.finished == false
    }

    mutating func removeGame(_ id: String) {
        used.removeAll { $0.game == id }
        for i in used.indices { used[i].relatedGames?.remove(id) }
        if slot?.use.allGames.contains(id) == true { clearSlot() }
    }

    mutating func clearSlot() {
        slot = nil
        current = nil
        currentSeconds = 0
        playableSeconds = 0
        nextID = UUID()
    }
}

extension Practice {
    /// Only saved sessions from before the Play split can own a Lab run.
    public var dailyOwnsLab: Bool {
        if case .ending = daily?.current { return true }
        return false
    }

    var validDaily: Bool {
        guard let daily else { return true }
        guard (0...180).contains(daily.minutes), daily.count > 0,
              daily.elapsed.isFinite, daily.elapsed >= 0, daily.elapsed < Double(Int.max),
              daily.currentSeconds >= 0, daily.currentSeconds <= daily.elapsed,
              daily.playableSeconds.isFinite, daily.playableSeconds >= 0,
              !daily.finished || (daily.current == nil && daily.slot == nil) else { return false }
        switch daily.current {
        case nil:
            // A reference ID is persisted before its first, idempotent draw.
            return active == nil && (daily.slot == nil || daily.slot?.kind == .reference)
        case .personal(let id):
            guard let set = active, set.observationID == id,
                  set.items.count == 1, set.current == set.items.first,
                  daily.slot?.use.game == set.current?.gameID else { return false }
            switch daily.slot?.kind {
            case .puzzle: return set.puzzleSet != nil
            case .practical: return set.mixed != nil
            case .decision, .sample: return set.puzzleSet == nil && set.mixed == nil
            default: return false
            }
        case .study(let id):
            guard let current = daily.slot?.study, current.cardID == id, daily.slot?.kind == .study,
                  let card = studyCards?.first(where: { $0.id == id }), daily.slot?.use.board == card.decision.key
            else { return false }
            let answers = current.responses ?? card.decision.answers
            guard !answers.isEmpty, Set(card.decision.answers).isSubset(of: answers),
                  let position = try? Position(fen: card.decision.key + " 0 1"),
                  answers.allSatisfy({ position.parse($0)?.uci == $0 }),
                  current.answer.map({ position.parse($0)?.uci == $0 }) ?? true else { return false }
            return active == nil && !(current.revealed && current.answer != nil)
        case .ending(let id):
            return lab.current?.id == id && active == nil && daily.slot?.kind == .ending
        case .reference(let id):
            return id == daily.nextID && active == nil && daily.slot?.kind == .reference
        }
    }

    func dailyPace(_ kind: DailyKind) -> Double {
        let times = (dailyCosts?[kind] ?? []).filter { (5...1800).contains($0) }.sorted()
        if times.count >= 3 {
            let median = (times[(times.count - 1) / 2] + times[times.count / 2]) / 2
            return kind == .ending ? min(1200, max(180, median)) : min(360, max(40, median))
        }
        switch kind {
        case .decision, .sample: return pace(personal: kind == .decision)
        case .puzzle, .reference: return 120
        case .practical: return 100
        case .ending: return 300
        case .study: return 45
        }
    }

    mutating func addDailyTime(_ seconds: Double) {
        guard seconds.isFinite, seconds > 0, daily?.current != nil else { return }
        daily?.elapsed += seconds
        daily?.currentSeconds += seconds
        if dailyOwnsLab { labRecord?.current?.seconds += seconds }
    }

    mutating func closeDailyTurn(completed: Bool, finish: Bool, now: Date) {
        guard var session = daily else { return }
        if var slot = session.slot, let turn = session.current {
            // An older saved prompt may still be on screen after the upgrade.
            // A skip or an ungraded answer must not immediately draw it again.
            if slot.use.selectedAt == nil {
                if !completed { slot.use.selectedAt = now }
                else if case .personal = turn { slot.use.selectedAt = answer?.submitted ?? now }
            }
            var review: DailyReview?
            if completed && !slot.replay {
                switch turn {
                case .personal:
                    if let id = active?.submitted, answer?.id == id { review = .attempt(id, slot.use.focus) }
                case .reference(let id): review = .reference(id)
                case .ending(let id): review = .ending(id)
                case .study:
                    if let study = slot.study, study.finished { review = .study(study) }
                }
            }
            if case .ending = session.current {
                labRecord?.leave(end: true, now: now)
            } else if case .personal = session.current {
                if answer != nil { advance() }
                self.finish()
            }
            session.results.append(DailyResult(kind: slot.kind, due: slot.due, reason: slot.reason,
                                               seconds: session.currentSeconds, completed: completed, review: review))
            if completed, !slot.replay, (5...1800).contains(session.currentSeconds) {
                var times = dailyCosts?[slot.kind] ?? []
                times.append(session.currentSeconds)
                if dailyCosts == nil { dailyCosts = [:] }
                dailyCosts?[slot.kind] = Array(times.suffix(21))
            }
            session.used.append(slot.use)
        }
        session.clearSlot()
        session.finished = finish || session.remaining <= 0 || (session.emphasis == .catchUp && session.results.count >= 3)
        daily = session
    }
}

public extension Library {
    /// Deltas are active seconds since the last successful checkpoint.
    @discardableResult
    func checkpointToday(_ session: DailySession, seconds: Double, playableSeconds: Double = 0) -> Bool {
        guard session.matches(practice.daily), session.current != nil, seconds.isFinite, seconds >= 0,
              playableSeconds.isFinite, playableSeconds >= 0 else { return false }
        if seconds == 0 && playableSeconds == 0 { return true }
        return edit {
            $0.addDailyTime(seconds)
            $0.daily?.playableSeconds += playableSeconds
        }
    }

    @discardableResult
    func advanceToday(_ session: DailySession, seconds: Double, completed: Bool = true, finish: Bool = false,
                      abandonPendingLab: Bool = false, now: Date = .now, lookahead: DailyLookahead? = nil) -> Bool {
        guard session.matches(practice.daily), seconds.isFinite, seconds >= 0,
              practice.confidencePrompt == nil,
              practice.active?.run?.pending == nil else { return false }
        if let retry = practice.active?.retry, retry.outcome == nil && retry.run.pending != nil { return false }
        if case .ending(let id) = session.current {
            guard let run = lab.current, run.id == id, practice.labConfidencePrompt == nil else { return false }
            if run.waiting != nil || run.pending != nil {
                guard abandonPendingLab && !completed && finish else { return false }
            }
        }
        if completed {
            switch session.current {
            case .personal:
                guard practice.answer != nil else { return false }
            case .ending:
                guard lab.current?.finished != nil else { return false }
            case .study: guard practice.daily?.studyAnswered == true else { return false }
            case .reference: break // The reference store owns its committed result.
            case nil: return false
            }
        } else if session.current == nil && !finish {
            guard practice.daily?.slot?.kind == .reference else { return false }
            return edit {
                $0.daily?.referencesUnavailable = true
                $0.closeDailyTurn(completed: false, finish: false, now: now)
            }
        }
        finishPendingWrite()
        let before = practiceSnapshot
        let saved = edit {
            $0.addDailyTime(seconds)
            $0.closeDailyTurn(completed: completed, finish: finish, now: now)
        }
        if saved && completed { lookahead?.closed(self, from: before) }
        else { lookahead?.cancel() }
        return saved
    }

    @discardableResult
    func endToday(_ session: DailySession) -> Bool {
        guard session.finished, practice.daily?.id == session.id, practice.daily?.finished == true else { return false }
        return edit { $0.daily = nil }
    }
}
