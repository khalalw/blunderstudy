import Foundation

extension Practice {
    /// Paired turns carry a checked line. Other decisions must supply the
    /// same answer that Hint will read on the board.
    package func hasDecisionAnswer(_ exercise: Exercise, in games: [String: LibraryGame],
                                   analyses: [String: GameAnalysis]) -> Bool {
        if eligiblePair(exercise, fromDaily: true, games: games, analyses: analyses) != nil { return true }
        return Decision(exercise, library: games)?.practiceAnswer(in: analyses) != nil
    }

    /// The detector never sees the original answer. Selection may use frozen outcomes
    /// to balance protected and exposed pieces in completed games.
    public func queue(personal: Bool, library: [LibraryGame], minutes: Int, now: Date = .now,
                      analyses: [String: GameAnalysis] = [:], recommend: Bool = true, confirmedEndings: Set<Exercise> = []) -> [Exercise] {
        var rng = SystemRandomNumberGenerator()
        return queue(personal: personal, library: library, minutes: minutes, now: now, analyses: analyses,
                     recommend: recommend, confirmedEndings: confirmedEndings, using: &rng)
    }

    func queue<R: RandomNumberGenerator>(personal: Bool, library: [LibraryGame], minutes: Int, now: Date,
                                         analyses: [String: GameAnalysis], recommend: Bool = true,
                                         confirmedEndings: Set<Exercise> = [], prior: StudyAttempts? = nil,
                                         dueReviews: [Exercise]? = nil, reports: DailyReports? = nil,
                                         onPeers: ((Exercise, [Exercise]) -> Void)? = nil,
                                         using rng: inout R,
                                         onPatterns: ([DecisionPattern]) -> Void = { _ in }) -> [Exercise] {
        guard !Task.isCancelled else { return [] }
        let limit = capacity(minutes: minutes, personal: personal)
        let seen = Set(attempts.map(\.exercise))
        let ready = library.filter(\.automaticPractice)
        let pending = Set(schedule.keys).union(familyHolds(at: now))
        let protected = labProtectedBoards
        if !personal {
            let pool = Sample.all.map { Exercise.sample($0.id) }
                .filter { !$0.matchesAnyBoard(protected, in: library) }.shuffled(using: &rng)
            let reviews = due(at: now).filter { $0.gameID == nil && pool.contains($0) }
            let fresh = pool.filter { !seen.contains($0) && !pending.contains($0) }
            let repeats = pool.filter { seen.contains($0) && !pending.contains($0) }
            return Array((reviews + fresh + repeats).prefix(limit)).shuffled(using: &rng)
        }
        var selection = PracticeSelection(practice: self, limit: limit, byID: library.indexed,
                                          analyses: analyses, assessed: prior ?? StudyAttempts(attempts), pending: pending)
        selection.keys = protected
        selection.addDueReviews(dueReviews ?? availableReviews(in: library, analyses: analyses, now: now, dueOnly: true))
        if recommend { selection.addPair(from: library, now: now) }

        // Block transpositions of scheduled positions only after choosing the due and paired items.
        selection.excludePendingBoards()
        if selection.chosen.count == limit { return selection.chosen.shuffled(using: &rng) }

        let groups = Dictionary(grouping: ready, by: MaterialPool.init).values.sorted { $0[0].id < $1[0].id }
        let pastKeys = selection.pastBoards(seen)
        // Keep these draws in order, even when targeted positions fill the remaining slots.
        selection.addAttackedPieces(from: groups, pastKeys: pastKeys, using: &rng)
        if recommend {
            guard selection.addRecentMisses(from: groups, seen: seen, pastKeys: pastKeys,
                                            confirmedEndings: confirmedEndings, reports: reports, using: &rng,
                                            onPatterns: onPatterns) else { return [] }
        }
        selection.fill(from: ready, pastKeys: pastKeys, using: &rng, onPeers: onPeers)
        selection.trimAttacks()
        return Task.isCancelled ? [] : selection.chosen.shuffled(using: &rng)
    }
}

extension GameAnalysis {
    /// A game still gets one place in the draw. Keep alternatives for that
    /// place only when they satisfy the same checks as the shuffled choice.
    func soundPeers(in item: LibraryGame, at ply: Int, from plies: [Int], available: (Int) -> Bool) -> [Exercise] {
        guard grade(at: ply) == .sound, episode(at: ply) == nil else { return [] }
        let positions = item.game.positions
        func group(_ i: Int) -> MaterialReview.Outcome? {
            if let review = results[i]?.assessment.material {
                return review.outcome == .neutral ? .clear : review.outcome
            }
            return positions[i].newlyAttacked(after: positions[i - 1]) ? .uncertain : nil
        }
        let target = group(ply)
        var boards = Set([positions[ply].practiceKey])
        return plies.compactMap { i in
            guard i >= 2, i != ply, !Task.isCancelled, grade(at: i) == .sound, episode(at: i) == nil,
                  group(i) == target, available(i), boards.insert(positions[i].practiceKey).inserted else { return nil }
            return .game(item.id, i)
        }
    }
}

/// One draw from a snapshot. No selection state is saved on Practice.
private struct PracticeSelection {
    let practice: Practice
    let limit: Int
    let byID: [String: LibraryGame]
    let analyses: [String: GameAnalysis]
    let assessed: StudyAttempts
    let pending: Set<Exercise>

    var chosen = [Exercise]()
    var usedGames = Set<String>()
    var keys = Set<String>()
    var threats = 0
    var automaticAttacks = [Int]()

    func eligible(_ exercise: Exercise) -> Bool {
        exercise.eligibleForStudy(in: byID, analyses: analyses, prior: assessed[exercise])
    }

    // Check the candidate before it consumes a game or a slot, without
    // replaying the analysis of every move in the library.
    func hasAnswer(_ exercise: Exercise) -> Bool {
        practice.hasDecisionAnswer(exercise, in: byID, analyses: analyses)
    }

    mutating func append(_ exercise: Exercise, key: String, automaticAttack: Bool = false) {
        if let id = exercise.gameID { usedGames.insert(id) }
        keys.insert(key)
        if automaticAttack {
            automaticAttacks.append(chosen.count)
            threats += 1
        }
        chosen.append(exercise)
    }

    mutating func addDueReviews(_ reviews: [Exercise]) {
        for review in reviews {
            guard let id = review.gameID, eligible(review), !usedGames.contains(id),
                  !practice.droppedGameReview(review, in: byID, analyses: analyses, prior: assessed),
                  let decision = Decision(review, library: byID) else { continue }
            if case let .game(_, ply) = review, analyses[id]?.disputed(ply) == true { continue }
            let key = decision.position.practiceKey
            guard !keys.contains(key) else { continue }
            append(review, key: key)
            // Due threats count against the quota but are never trimmed.
            if let before = decision.previous, decision.position.newlyAttacked(after: before) { threats += 1 }
            if chosen.count == max(1, limit / 3) { break }
        }
    }

    mutating func addPair(from library: [LibraryGame], now: Date) {
        guard chosen.count < limit else { return }
        let deck = PairDeck(games: library, analyses: analyses, practice: practice, now: now)
        for entry in deck.items {
            guard let id = entry.gameID, !usedGames.contains(id),
                  !practice.droppedGameReview(entry, in: byID, analyses: analyses, prior: assessed),
                  practice.eligiblePair(entry, fromDaily: true, games: byID, analyses: analyses) != nil,
                  let position = Decision(entry, library: byID)?.position,
                  !keys.contains(position.practiceKey) else { continue }
            append(entry, key: position.practiceKey)
            if let other = entry.sibling, let related = Decision(other, library: byID) {
                keys.insert(related.position.practiceKey)
            }
            break
        }
    }

    mutating func excludePendingBoards() {
        keys.formUnion(pending.compactMap { $0.practiceKey(in: byID) })
    }

    func pastBoards(_ seen: Set<Exercise>) -> Set<String> {
        Set(seen.compactMap { exercise -> String? in
            if case .sample = exercise { return Decision(exercise, library: byID)?.position.practiceKey }
            return exercise.practiceKey(in: byID)
        })
    }

    mutating func addAttackedPieces(from groups: [[LibraryGame]], pastKeys: Set<String>,
                                    using rng: inout some RandomNumberGenerator) {
        let histories = groups.map {
            MaterialHistory(items: $0, analyses: analyses)
        }
        var preferred = Set<Exercise>()
        var targeted = [MaterialRow]()
        for history in histories {
            let examples = history.rows.filter {
                !$0.disputed && $0.review.resolved && $0.ply >= 2 && !pending.contains($0.id) &&
                    !practice.contested(.material, at: $0.id) && eligible($0.id)
            }
            targeted += examples
            if history.repeatedExposure(in: practice) {
                preferred.formUnion(examples.filter { $0.review.outcome == .exposed }.map(\.id))
            }
        }
        // Reserve space for other decisions. Alternate examples of risk and protection.
        let ranked = targeted.sorted { ($0.item.id, $0.ply) < ($1.item.id, $1.ply) }.shuffled(using: &rng).sorted {
            (!pastKeys.contains($0.key) ? 0 : 1, preferred.contains($0.id) ? 0 : 1)
                < (!pastKeys.contains($1.key) ? 0 : 1, preferred.contains($1.id) ? 0 : 1)
        }
        let emphasis = max(1, preferred.isEmpty ? limit / 3 : limit / 2)
        for i in 0..<(2 * emphasis) {
            guard threats < emphasis, chosen.count < limit else { break }
            let outcome: MaterialReview.Outcome = i.isMultiple(of: 2) ? .exposed : .protected
            guard let row = ranked.first(where: {
                $0.review.outcome == outcome && !usedGames.contains($0.item.id) && !keys.contains($0.key) && hasAnswer($0.id)
            }) else { continue }
            append(row.id, key: row.key, automaticAttack: true)
        }
    }

    /// Return false if the caller canceled while collecting patterns.
    mutating func addRecentMisses(from groups: [[LibraryGame]], seen: Set<Exercise>, pastKeys: Set<String>,
                                  confirmedEndings: Set<Exercise>, reports: DailyReports?,
                                  using rng: inout some RandomNumberGenerator,
                                  onPatterns: ([DecisionPattern]) -> Void) -> Bool {
        // Mix in untouched, graded misses. Repeated contexts can earn priority
        // within their own pool. Leave room for neutral decisions and successes.
        var recommendations = [(rank: Int, moment: GameMoment)]()
        for group in groups {
            guard !Task.isCancelled else { return false }
            let profile: SkillReport
            if let reports {
                guard let report = reports.report(items: group, confirmedEndings: confirmedEndings) else { return false }
                profile = report
            } else {
                profile = SkillReport(items: group, analyses: analyses, practice: practice, confirmedEndings: confirmedEndings)
            }
            onPatterns(profile.patterns)
            let pattern = profile.patterns.first(where: \.eligibleForFocus)
            let focus = Set(pattern?.examples.filter { !$0.disputed && $0.grade == .miss }.map(\.id) ?? [])
            for bucket in profile.groups.prefix(3) {
                for row in bucket.examples where row.grade == .miss && row.moment.ply >= 2 {
                    let item = row.moment.item
                    guard !seen.contains(row.id), !pending.contains(row.id), eligible(row.id),
                          let review = analyses[item.id]?.results[row.moment.ply]?.assessment.material,
                          review.current, review.outcome == .clear
                    else { continue }
                    recommendations.append((focus.contains(row.id) ? 0 : 1, row.moment))
                }
            }
        }
        var added = 0
        recommendations.sort { ($0.moment.item.id, $0.moment.ply) < ($1.moment.item.id, $1.moment.ply) }
        recommendations.shuffle(using: &rng)
        for (_, row) in recommendations.sorted(by: { $0.rank < $1.rank }) {
            guard added < limit / 3, chosen.count < limit - 1 else { break }
            let key = row.position.practiceKey
            guard !pastKeys.contains(key), !usedGames.contains(row.item.id), !keys.contains(key), hasAnswer(row.id) else { continue }
            append(row.id, key: key)
            added += 1
        }
        return true
    }

    mutating func fill(from ready: [LibraryGame], pastKeys: Set<String>, using rng: inout some RandomNumberGenerator,
                       onPeers: ((Exercise, [Exercise]) -> Void)?) {
        // Prefer unseen boards across the whole pool, including transpositions.
        let shuffled = ready.shuffled(using: &rng)
        for repeatPass in [false, true] {
            for item in shuffled where !usedGames.contains(item.id) {
                if Task.isCancelled || chosen.count == limit { break }
                let positions = item.game.positions
                guard let job = analyses[item.id] else { continue }
                var quiet: [Int] = [], unclassified: [Int] = [], attacks: [Int] = []
                for ply in item.playerPlies.shuffled(using: &rng) where ply >= 2 && !pending.contains(.game(item.id, ply)) {
                    guard let assessment = job.results[ply]?.assessment, assessment.trainingGrade != nil,
                          !job.disputed(ply), eligible(.game(item.id, ply)) else { continue }
                    if let review = assessment.material {
                        guard review.current else { continue }
                        if review.outcome == .clear || review.outcome == .neutral { quiet.append(ply) }
                        // Reviewed threats enter only through the targeted group.
                    } else if positions[ply].newlyAttacked(after: positions[ply - 1]) {
                        attacks.append(ply)
                    } else {
                        unclassified.append(ply)
                    }
                }
                let fallback = threats < max(1, limit / 3) ? attacks : []
                let preferAttack = threats * 3 <= chosen.count && quiet.isEmpty
                let pool = quiet + (preferAttack ? fallback + unclassified : unclassified + fallback)
                func available(_ ply: Int) -> Bool {
                    let position = positions[ply]
                    let key = position.practiceKey
                    return !keys.contains(key) && pastKeys.contains(key) == repeatPass &&
                        position.legalMoves.count > 1 && hasAnswer(.game(item.id, ply))
                }
                if let ply = pool.first(where: available) {
                    let exercise = Exercise.game(item.id, ply)
                    if let onPeers, !repeatPass {
                        let peers = job.soundPeers(in: item, at: ply, from: pool, available: available)
                        if !peers.isEmpty { onPeers(exercise, peers) }
                    }
                    append(exercise, key: positions[ply].practiceKey, automaticAttack: attacks.contains(ply))
                }
            }
        }
    }

    mutating func trimAttacks() {
        // Preserve explicitly scheduled reviews and single-game practice. Trim the
        // automatic emphasis when a small library cannot fill a mixed session.
        while threats * 2 > chosen.count && chosen.count > 1, let index = automaticAttacks.popLast() {
            chosen.remove(at: index)
            threats -= 1
        }
    }
}
