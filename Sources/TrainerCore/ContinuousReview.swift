import Foundation

public enum ReviewPool: String, Codable, Sendable {
    case personal, samples, saved
}

/// The current page is an ordinary practice set. Observation IDs let us skip
/// boards already dealt without copying an ever-growing list into each save.
struct ContinuousReview: Codable, Sendable, Equatable {
    let pool: ReviewPool
    var firstPass = UUID()
    var previous = 0
    var repeating = false
    var answer: Attempt?
    var finished = false
}

extension Practice {
    nonisolated func reviewBatch(_ pool: ReviewPool, games: [LibraryGame],
                                  analyses: [String: GameAnalysis], now: Date = .now,
                                  dealtBoards: Set<String> = [], prior: StudyAttempts? = nil,
                                  onPeers: ((Exercise, [Exercise]) -> Void)? = nil) async -> PracticeSet? {
        guard !Task.isCancelled, active == nil || active?.needsMore == true else { return nil }
        var review = active?.continuous ?? ContinuousReview(pool: pool)
        guard review.pool == pool else { return nil }
        review.previous = active?.reviewed ?? 0
        var pass = active?.observationID ?? review.firstPass
        let byID = games.indexed
        let assessed = pool == .personal ? (prior ?? StudyAttempts(attempts)) : nil
        let scheduled = schedule
        let saved = availableReviews(in: games, analyses: analyses, now: now)
        let samples = Sample.all.map { Exercise.sample($0.id) }
        let sampleKeys = Dictionary(uniqueKeysWithValues: samples.compactMap { exercise in
            Decision(exercise, library: byID).map { (exercise, $0.position.practiceKey) }
        })
        func key(_ exercise: Exercise) -> String? {
            sampleKeys[exercise] ?? exercise.practiceKey(in: byID)
        }
        let held = labProtectedBoards.union(familyHolds(at: now).compactMap(key))
        let reserved = Set(scheduled.keys.compactMap(key))
        var attempted = [String: Date]()
        var indexed = Set<Exercise>()
        for attempt in attempts.reversed() where indexed.insert(attempt.exercise).inserted {
            if Task.isCancelled { return nil }
            if let board = key(attempt.exercise), attempted[board] == nil {
                attempted[board] = attempt.submitted
            }
        }
        var dealt = Set<String>(), shown = Set<Exercise>()
        for row in measurements?.records ?? [] {
            if row.session == pass { dealt.insert(row.board) }
            if row.session == review.firstPass, row.has(.displayed), case let .exercise(item) = row.origin {
                shown.insert(item)
            }
        }

        // Page size bounds selection, observation writes and resume validation.
        // It never limits the number of decisions the player can work through.
        let limit = 24
        func select() -> [Exercise] {
            var items = [Exercise]()
            var blocked = dealt.union(held)
            if !review.repeating { blocked.formUnion(dealtBoards) }
            var gamesUsed = Set<String>()
            for exercise in saved {
                guard !Task.isCancelled else { return [] }
                guard pool == .saved || (pool == .samples) == (exercise.gameID == nil),
                      pool != .personal || !droppedGameReview(exercise, in: byID, analyses: analyses, prior: assessed),
                      pool == .saved || exercise.eligibleForStudy(in: byID, analyses: analyses, prior: assessed?[exercise]),
                      let due = scheduled[exercise]?.due, let board = key(exercise) else { continue }
                if !review.repeating {
                    // An unresolved return may still be due. Never score it twice.
                    guard due <= now, attempted[board].map({ $0 < due }) ?? true else { continue }
                } else if pool != .saved && due > now && !shown.contains(exercise) {
                    // Only Saved reviews can deliberately open a future card early.
                    continue
                }
                guard blocked.insert(board).inserted else { continue }
                if let sibling = exercise.sibling, let related = key(sibling) { blocked.insert(related) }
                if let id = exercise.gameID { gamesUsed.insert(id) }
                items.append(exercise)
                if items.count == limit { return items.shuffled() }
            }
            guard pool != .saved else { return items.shuffled() }
            blocked.formUnion(reserved)
            func available(_ exercise: Exercise) -> Bool {
                guard let board = key(exercise), !blocked.contains(board) else { return false }
                if review.repeating { return attempted[board] != nil || shown.contains(exercise) || dealtBoards.contains(board) }
                return attempted[board] == nil
            }
            if pool == .samples {
                items += samples.filter(available)
            } else {
                // Spread a page across games. The next page can draw a different
                // decision from the same game, even in a one-game library.
                for item in games.shuffled() where item.automaticPractice && !gamesUsed.contains(item.id) {
                    if Task.isCancelled { return [] }
                    guard let analysis = analyses[item.id] else { continue }
                    let plies = item.playerPlies.shuffled()
                    func eligible(_ ply: Int) -> Bool {
                        let exercise = Exercise.game(item.id, ply)
                        guard ply >= 2, let result = analysis.results[ply]?.assessment, result.trainingGrade != nil,
                              !analysis.disputed(ply) else { return false }
                        return exercise.eligibleForStudy(in: byID, analyses: analyses, prior: assessed?[exercise]) &&
                            result.material?.current != false && result.material?.outcome != .uncertain && available(exercise) &&
                            item.game.positions[ply].legalMoves.count > 1 &&
                            hasDecisionAnswer(exercise, in: byID, analyses: analyses)
                    }
                    if let ply = plies.first(where: eligible) {
                        let exercise = Exercise.game(item.id, ply)
                        if let onPeers, !review.repeating {
                            let peers = analysis.soundPeers(in: item, at: ply, from: plies, available: eligible)
                            if !peers.isEmpty { onPeers(exercise, peers) }
                        }
                        blocked.insert(item.game.positions[ply].practiceKey)
                        items.append(exercise)
                    }
                    if items.count == limit { break }
                }
            }
            return items.shuffled()
        }

        var items = select()
        if items.isEmpty && !review.repeating {
            review.repeating = true
            items = select()
        }
        if items.isEmpty && !dealt.isEmpty {
            pass = UUID()
            dealt.removeAll()
            items = select()
            if let last = active?.items.last.flatMap(key), let first = items.first, key(first) == last {
                if items.count > 1 {
                    items.swapAt(0, 1)
                } else {
                    // One game can have several decisions but supply just one per page.
                    dealt.insert(last)
                    let other = select()
                    if !other.isEmpty { items = other }
                }
            }
        }
        guard !Task.isCancelled, !items.isEmpty else { return nil }
        var draft = self
        draft.finish()
        draft.start(items: items, minutes: 0, games: games, analyses: analyses, now: now)
        draft.active?.continuous = review
        draft.active?.observationID = pass
        return draft.active
    }
}
