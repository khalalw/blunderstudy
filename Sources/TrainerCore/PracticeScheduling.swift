import Foundation
import FSRS

/// A read-only snapshot. Each card belongs to its original review schedule.
public struct DueReviews: Sendable {
    public static let decisionLimit = 24
    public var decisions = [Exercise]()
    public var puzzles = [ReferencePuzzle]()
    public var studies = [StudyPrompt]()
    public var newStudies = [StudyPrompt]()
    /// Only scheduled returns contribute to the badge.
    public var count: Int { decisions.count + puzzles.count + studies.count }

    public init() {}
}

/// Saved decisions keep their schedule while waiting for a verified answer.
package struct SavedReviews: Sendable {
    package let available: [Exercise]
    package let waiting: [Exercise]
    package let dueCount: Int
}

extension Practice {
    struct Reminder: Codable, Sendable, Equatable {
        var due: Date
        var manual: Bool
        var card: Card?
    }

    public var reviewList: [Exercise] { due(at: .distantFuture) }
    public func dueDate(_ exercise: Exercise) -> Date? { schedule[exercise]?.due }

    public func due(at date: Date = .now) -> [Exercise] {
        schedule.filter { $0.value.due <= date }.sorted {
            if $0.value.due != $1.value.due { return $0.value.due < $1.value.due }
            return $0.key.precedes($1.key)
        }.map(\.key)
    }

    public mutating func scheduleReview(_ exercise: Exercise, days: Int?, now: Date = .now) {
        let due = days.map { now.addingTimeInterval(Double(max(1, $0)) * 86400) }
        updateReminder(for: exercise) { previous in
            due.map { Reminder(due: $0, manual: true, card: previous?.card) }
        }
        active?.removeQueuedReview(exercise)
        if let index = attempts.lastIndex(where: { $0.exercise == exercise }) {
            attempts[index].manualOverride = true
            attempts[index].revisit = due != nil
            attempts[index].intervalDays = days
        }
    }

    static let scheduler = FSRS(parameters: .init(requestRetention: 0.9,
        w: FSRSDefaults.defaultWv6, enableFuzz: false, enableShortTerm: false))

    // A quick correction may still be fresh in memory. Only the player's
    // original game grade qualifies, never the opponent's paired exercise.
    private func recentGameMiss(_ attempt: Attempt, library: some GameLookup, analyses: [String: GameAnalysis]) -> Bool {
        guard case let .game(id, ply) = attempt.exercise, let item = library.game(withID: id),
              let job = analyses[id], job.gameID == id, !job.disputed(ply),
              item.game.moves.indices.contains(ply), item.game.positions[ply].turn == item.side else { return false }
        let original = attempt.mixed?.proof.exact == true
            ? attempt.mixed?.original : GameMoment(item: item, ply: ply).grade(in: analyses)
        guard original == .miss else { return false }

        let window = attempt.submitted.addingTimeInterval(-48 * 3600)...attempt.submitted
        if window.contains(item.imported) || item.game.playedAt.map(window.contains) == true { return true }
        if comparisons?.contains(where: { $0.source == attempt.exercise && window.contains($0.date) }) == true { return true }

        // A bare display (including this prompt) or a background engine
        // check isn't a review. Use only actual disclosures or earlier feedback.
        guard let log = measurements else { return false }
        let board = item.game.positions[ply].practiceKey
        if log.reveals.contains(where: { $0.board == board && window.contains($0.at) }) { return true }
        return log.records.contains { row in
            row.board == board && row.answer != attempt.id && row.events.contains {
                ($0.kind == .feedback || $0.kind == .solution) && window.contains($0.at)
            }
        }
    }

    mutating func grade(_ attempt: Attempt, result: Assessment.Grade, library: some GameLookup,
                        analyses: [String: GameAnalysis]) {
        let key = attempt.exercise
        let time = attempt.submitted
        let previous = schedule[key]
        guard attempt.manualOverride != true, previous.map({ $0.due <= time }) ?? true,
              let index = attempts.lastIndex(where: { $0.exercise == key }), attempts[index].id == attempt.id else { return }
        if let id = key.gameID, previous?.manual != true,
           library.game(withID: id)?.automaticPractice != true { return }
        if previous == nil, result == .sound, !recentGameMiss(attempt, library: library, analyses: analyses) { return }
        let old = previous?.card ?? FSRSDefaults().createEmptyCard(now: time)
        guard var card = try? Self.scheduler.next(card: old, now: time,
                                                   grade: result == .miss ? .again : .good).card else { return }
        if result == .miss || previous == nil {
            card.scheduledDays = result == .miss ? 1 : 3
            card.due = time.addingTimeInterval(card.scheduledDays * 86400)
        }
        updateReminder(for: key) { existing in
            Reminder(due: card.due, manual: existing?.manual ?? false, card: card)
        }
        if previous?.card != nil { attempts[index].wasDueReview = true }
        if previous == nil, result == .sound { attempts[index].intervalDays = Int(card.scheduledDays) }
    }

    public func availableReviews(in games: [LibraryGame], analyses: [String: GameAnalysis],
                                 now: Date = .now, dueOnly: Bool = false) -> [Exercise] {
        savedReviews(in: games, analyses: analyses, now: now, dueOnly: dueOnly).available
    }

    package func savedReviews(in games: [LibraryGame], analyses: [String: GameAnalysis],
                              now: Date = .now, dueOnly: Bool = false) -> SavedReviews {
        let index = games.indexed
        let scheduled = schedule
        var available = [Exercise](), waiting = [Exercise]()
        var dueCount = 0
        for exercise in scheduledReviews(in: index, analyses: analyses, now: now, dueOnly: dueOnly) {
            if hasDecisionAnswer(exercise, in: index, analyses: analyses) {
                available.append(exercise)
                if let due = scheduled[exercise]?.due, due <= now { dueCount += 1 }
            } else {
                waiting.append(exercise)
            }
        }
        return SavedReviews(available: available, waiting: waiting, dueCount: dueCount)
    }

    private func scheduledReviews(in index: [String: LibraryGame], analyses: [String: GameAnalysis],
                                  now: Date, dueOnly: Bool) -> [Exercise] {
        let holds = familyHolds(at: now)
        let scheduled = schedule
        let protected = labProtectedBoards
        let retired = ambiguousPuzzles
        let puzzles = Set(attempts.compactMap { $0.puzzle != nil && $0.pair == nil ? $0.exercise : nil })
        var priority = Set<Exercise>()
        if dueOnly {
            var seen = Set<Exercise>()
            for row in (measurements?.records ?? []).reversed() {
                guard case .exercise(let item) = row.origin, scheduled[item] != nil,
                      let grade = row.soundness?.grade, row.unaided, seen.insert(item).inserted else { continue }
                if grade == .miss && row.invitation?.probability == 90 && !mixedDisputed(item) && !pairDisputed(item) {
                    priority.insert(item)
                }
            }
        }
        return scheduled.filter { exercise, reminder in
            guard (!dueOnly || reminder.due <= now), !holds.contains(exercise) else { return false }
            if exercise.matchesAnyBoard(protected, in: index) { return false }
            guard let id = exercise.gameID, let ply = exercise.sourcePly else { return true }
            guard let item = index[id], analyses[id]?.disputed(ply) != true,
                  item.game.moves.indices.contains(ply), item.game.positions[ply].turn == item.side else { return false }
            if exercise.isPunishment {
                guard let pair = analyses[id]?.episode(at: ply), pair.punishment.trainable,
                      !retired.contains(exercise), !pairDisputed(exercise) else { return false }
                return item.automaticPractice || scheduled[pair.prevent]?.manual == true || reminder.manual
            }
            // A due date survives the upgrade. Hold the puzzle until its
            // screen is current without turning it into a fresh v12 turn.
            if puzzles.contains(exercise), analyses[id]?.results[ply]?.assessment.material?.current == false {
                return false
            }
            return reminder.manual || item.automaticPractice
        }.sorted { lhs, rhs in
            if lhs.value.due != rhs.value.due { return lhs.value.due < rhs.value.due }
            if priority.contains(lhs.key) != priority.contains(rhs.key) { return priority.contains(lhs.key) }
            return lhs.key.precedes(rhs.key)
        }.map(\.key)
    }

    /// Withhold only automatic corrections of old game misses. Missing scores,
    /// mates and exact results have no new centipawn ruling to apply.
    func droppedGameReview(_ exercise: Exercise, in games: some GameLookup,
                           analyses: [String: GameAnalysis], prior: StudyAttempts? = nil) -> Bool {
        guard case let .game(id, ply) = exercise,
              (prior ?? StudyAttempts(attempts)).gameMissOnly.contains(exercise),
              schedule[exercise]?.manual == false,
              let item = games.game(withID: id), item.game.moves.indices.contains(ply),
              item.game.positions[ply].turn == item.side,
              let job = analyses[id], job.gameID == id, !job.disputed(ply),
              job.ending(at: ply)?.before == nil, job.mixed?[ply]?.qualified?.exact != true,
              let result = job.results[ply]?.assessment, result.stable, result.grade == .miss,
              result.exactReview != true, result.scores?.stableValues == true,
              let evidence = result.reviewEvidence, evidence.early.humanLoss != nil,
              evidence.late.humanLoss != nil else { return false }
        // A split across the threshold no longer establishes a game miss either.
        return GameMoment(item: item, ply: ply).grade(in: analyses) != .miss
    }

    /// The mixed planner also draws from decks with their own verified answers.
    func studyReviews(in games: [LibraryGame], analyses: [String: GameAnalysis], now: Date,
                      prior: StudyAttempts? = nil) -> [Exercise] {
        guard schedule.values.contains(where: { $0.due <= now }) else { return [] }
        let index = games.indexed
        let due = scheduledReviews(in: index, analyses: analyses, now: now, dueOnly: true)
        let assessed = prior ?? StudyAttempts(attempts)
        return due.filter {
            !droppedGameReview($0, in: index, analyses: analyses, prior: assessed) &&
                $0.eligibleForStudy(in: index, analyses: analyses, prior: assessed[$0])
        }
    }

    /// The badge and review shortcut only offer cards that a decision set can play.
    func todayDecisions(in games: [LibraryGame], analyses: [String: GameAnalysis], now: Date,
                        prior: StudyAttempts? = nil) -> [Exercise] {
        let index = games.indexed
        return studyReviews(in: games, analyses: analyses, now: now, prior: prior).filter {
            hasDecisionAnswer($0, in: index, analyses: analyses)
        }
    }

    /// Avoid giving away a personal card or its paired position through another source.
    func reservedReviewBoards(in games: some GameLookup, at now: Date) -> Set<String> {
        labProtectedBoards.union(familyHolds(at: now).union(schedule.keys).compactMap { $0.practiceKey(in: games) })
    }

    public func dueLabReviews(in games: some GameLookup, at now: Date = .now) -> [LabExercise] {
        // A separate decision card may stay in the schedule indefinitely.
        // Only a current board or a temporary family hold should defer a Lab review.
        let reserved = labProtectedBoards.union(familyHolds(at: now).compactMap { $0.practiceKey(in: games) })
        return lab.due(at: now).filter { !reserved.contains($0.line.board.practiceKey) }
    }

    public func todayReferenceReviews(in games: some GameLookup, linked: Set<String>,
                                      store: ReferencePuzzleStore, at now: Date = .now) async throws -> [ReferencePuzzle] {
        let reserved = reservedReviewBoards(in: games, at: now)
        let protected = labProtectedBoards
        return try await store.dueReviews(linked: linked, now: now).filter {
            !reserved.contains($0.board.practiceKey) && !$0.exposes(protected)
        }
    }

    /// Return independent review cards, regardless of the time budget for the next set.
    /// Endgame Lab and opening recall have their own review queues.
    public func dueReviews(games: [LibraryGame], analyses: [String: GameAnalysis], linked: Set<String>,
                           store: ReferencePuzzleStore = .shared, now: Date = .now, includeStudies: Bool = false) async -> DueReviews {
        guard !Task.isCancelled else { return DueReviews() }
        var reviews = DueReviews()
        reviews.decisions = todayDecisions(in: games, analyses: analyses, now: now)
        guard !Task.isCancelled else { return DueReviews() }
        if includeStudies {
            for prompt in availableStudyPrompts(games: games.indexed, at: now) {
                switch prompt.group {
                case .due: reviews.studies.append(prompt)
                case .new: reviews.newStudies.append(prompt)
                }
            }
        }
        if !linked.isEmpty, !Task.isCancelled {
            reviews.puzzles = (try? await todayReferenceReviews(in: games.indexed, linked: linked, store: store, at: now)) ?? []
        }
        return Task.isCancelled ? DueReviews() : reviews
    }

    /// On a quiet day, show only a scheduled return with an answer we can
    /// still use. An ungraded study card is a new prompt, not a review.
    package func nextTodayReview(games: [String: LibraryGame], analyses: [String: GameAnalysis],
                                 linked: Set<String>, store: ReferencePuzzleStore, includeStudies: Bool,
                                 now: Date = .now) async -> Date? {
        var next: Date?
        let schedule = self.schedule
        if !schedule.isEmpty {
            let prior = StudyAttempts(attempts)
            for exercise in scheduledReviews(in: games, analyses: analyses, now: now, dueOnly: false) {
                guard !Task.isCancelled else { return nil }
                guard let date = schedule[exercise]?.due, date > now,
                      !droppedGameReview(exercise, in: games, analyses: analyses, prior: prior),
                      exercise.eligibleForStudy(in: games, analyses: analyses, prior: prior[exercise]),
                      hasDecisionAnswer(exercise, in: games, analyses: analyses) else { continue }
                next = date
                break
            }
        }
        if includeStudies, let cards = studyCards, cards.contains(where: { $0.group == .due && $0.due > now }),
           let first = availableStudyPrompts(games: games, at: next ?? .distantFuture, group: .due)
            .first(where: { $0.due > now }) {
            next = first.due
        }
        if !linked.isEmpty, !Task.isCancelled {
            guard let puzzles = try? await todayReferenceReviews(in: games, linked: linked, store: store,
                                                                 at: next ?? .distantFuture) else { return nil }
            if let date = puzzles.compactMap(\.due).first(where: { $0 > now }) { next = date }
        }
        return Task.isCancelled ? nil : next
    }

    /// Recheck reminders at launch. Keep sets small enough for a single save,
    /// even if the player has no time limit and a long backlog.
    @discardableResult
    public mutating func startDueReviews(minutes: Int, games: [LibraryGame], analyses: [String: GameAnalysis],
                                         now: Date = .now) -> Bool {
        guard !hasSavedSession, (0...180).contains(minutes) else { return false }
        let due = todayDecisions(in: games, analyses: analyses, now: now)
        let limit = min(DueReviews.decisionLimit, minutes == 0 ? due.count : capacity(minutes: minutes, personal: true))
        let index = games.indexed
        var boards = Set<String>()
        var items = [Exercise]()
        for exercise in due {
            if items.count >= limit { break }
            if let sibling = exercise.sibling, items.contains(sibling) { continue }
            guard let key = exercise.practiceKey(in: index) ?? Decision(exercise, library: index)?.position.practiceKey,
                  boards.insert(key).inserted else { continue }
            items.append(exercise)
        }
        start(items: items, minutes: minutes, games: games, analyses: analyses, now: now)
        active?.dueOnly = true
        return active != nil
    }

    public func longerInterval(for answer: Attempt) -> Int? {
        guard let previous = attempts.last(where: { $0.id != answer.id && $0.exercise == answer.exercise }),
              previous.revisit else { return nil }
        let previousDays = previous.intervalDays ?? 1
        return [3, 7, 14, 30].first { $0 > previousDays } ?? 30
    }
}
