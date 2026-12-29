import Foundation

/// Seeded only for stable practice ordering across checkpoints.
struct DailyRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

struct DailyResources: Sendable {
    let linked: Set<String>
    let engineAvailable: Bool
    let range: ClosedRange<Int>
    let settings: LabSettings
    let store: ReferencePuzzleStore
    var includeEndgames = false
    var includeStudies = false
}

struct DailyChoice: Sendable {
    var slot: DailySlot
    let due: Date?
    let seconds: Double
    var exercise: Exercise?
    var lab: LabSuggestion?
    // Fresh reference choices stand for a skill until a real draw reserves the board.
    var available = 1
    var targeted = false
    // Planning only. Never put the game's verdict or theme on the presented slot.
    var original: Assessment.Grade?
    var weakness = Int.max
    var weaknessReason: String?
    var mistakePriority = 1 // Unscored decisions stay with ranks 4–8.
}

struct DailyPreview: Sendable {
    let resources: DailyResources
    let seed: UInt64
    let first: DailyChoice
}

/// Expensive library scans are independent of time spent on feedback.
/// Keep their seeded order, then rank against the live clock and other pools.
struct DailyDecks: Sendable {
    let weaknesses: ExampleFocus
    let puzzles: PersonalPuzzles
    let practical: MixedDeck
    let decisions: [Exercise]
    let focus: [Exercise: DecisionContext]
    let endings: Set<Exercise>
    let random: DailyRandom
    var history: ReferenceExposure?

    init(practice: Practice, games: [LibraryGame], analyses: [String: GameAnalysis],
         session: DailySession, now: Date, prior: StudyAttempts?, due: [Exercise],
         endings: Set<Exercise>, reports: DailyReports?) {
        let seed = session.seed &+ UInt64(session.results.count)
        var random = DailyRandom(state: seed)
        let minutes = session.unlimited ? 45 : max(10, session.minutes)
        var focus = [Exercise: DecisionContext]()
        self.endings = endings
        weaknesses = ExampleFocus(games: games, analyses: analyses, practice: practice)
        decisions = practice.queue(personal: true, library: games, minutes: minutes, now: now, analyses: analyses,
                                   confirmedEndings: endings, prior: prior, dueReviews: due, reports: reports,
                                   using: &random) { patterns in
            for pattern in patterns where pattern.eligibleForFocus {
                for row in pattern.examples where !row.disputed && row.grade == .miss && focus[row.id] == nil {
                    focus[row.id] = pattern.id
                }
            }
        }
        self.focus = focus
        self.random = random
        puzzles = PersonalPuzzles(games: games, analyses: analyses, practice: practice, now: now, seed: seed)
        practical = MixedDeck(games: games, analyses: analyses, practice: practice, now: now, seed: seed)
    }
}

struct DailyPlanner: Sendable {
    let practice: Practice
    let games: [LibraryGame]
    let analyses: [String: GameAnalysis]
    let resources: DailyResources
    let now: Date
    let session: DailySession
    var maia: [Exercise: MaiaScore] = [:]
    var reports: DailyReports?
    var prepared: DailyDecks?

    /// Estimate a mix without drawing an invitation or claiming a card.
    /// Only the next turn is committed. At each boundary, rebuild from live
    /// eligibility, actual elapsed time, and what the player has already seen.
    func choices() async -> [DailyChoice] {
        var links: ReferenceLinks?
        return await choices(starterLinks: &links)
    }

    func choices(starterLinks: inout ReferenceLinks?) async -> [DailyChoice] {
        var examples: ExampleCandidates?
        return await choices(starterLinks: &starterLinks, examples: &examples)
    }

    func choices(starterLinks: inout ReferenceLinks?, examples: inout ExampleCandidates?) async -> [DailyChoice] {
        starterLinks = nil
        examples = nil
        let seed = session.seed &+ UInt64(session.results.count)
        var random = DailyRandom(state: seed)
        let index = games.indexed
        let schedule = practice.schedule
        let assessed = session.samples ? nil : StudyAttempts(practice.attempts)
        let attempted = session.unlimited ? Set(practice.attempts.compactMap { row in
            row.exercise.gameID == nil ? Decision(row.exercise, library: index)?.position.practiceKey
                : row.exercise.practiceKey(in: index)
        }) : []
        let used = Set(session.used.flatMap { [$0.board, $0.sibling].compactMap { $0 } })
        let usedGames = Set(session.used.flatMap(\.allGames))
        func linkedGame(_ id: String?) -> String? {
            id.flatMap { index[$0] }.flatMap(ReferenceExposure.gameKey)
        }
        // Recover the public game alias from pre-migration personal turns too.
        let sources = Set(session.used.flatMap { $0.sources ?? [] }).union(usedGames.compactMap { linkedGame($0) })
        let families = Set(session.used.compactMap(\.family))
        let reserved = practice.reservedReviewBoards(in: index, at: now)
        let due = session.samples ? practice.due(at: now).filter { $0.gameID == nil }
            : practice.todayDecisions(in: games, analyses: analyses, now: now, prior: assessed)
        let eligibleReviews = Set(due)
        var focus = [Exercise: DecisionContext]()
        var candidates = [DailyChoice]()

        // Estimating pace can scan the entire attempt history. All candidates
        // in this pass see the same practice snapshot, even across awaits.
        var paces = [DailyKind: Double]()
        func pace(_ kind: DailyKind) -> Double {
            if let seconds = paces[kind] { return seconds }
            let seconds = practice.dailyPace(kind)
            paces[kind] = seconds
            return seconds
        }

        if !session.samples && (resources.includeStudies || session.studiesOnly == true) {
            for card in practice.studyDue(games: index, at: now) {
                let board = card.position
                guard !used.contains(board.practiceKey), !families.contains(board.labFamily) else { continue }
                var use = DailyUse(game: card.gameID, relatedGames: card.relatedGames, board: board.practiceKey,
                                   family: board.needsTables ? board.labFamily : nil)
                let origins = Set(use.allGames.compactMap { linkedGame($0) })
                if session.studiesOnly != true, !use.allGames.isDisjoint(with: usedGames) || !origins.isDisjoint(with: sources) {
                    continue
                }
                use.sources = origins
                let slot = DailySlot(kind: .study, due: true, reason: "A saved study line was due for recall.",
                                     use: use, study: StudyReturn(cardID: card.id))
                candidates.append(DailyChoice(slot: slot, due: card.due, seconds: pace(.study)))
            }
        }
        if session.studiesOnly == true { return select(candidates, using: &random) }

        var decks: DailyDecks?
        if !session.samples {
            let exact = await EndgameTables.shared.confirmedChoices(items: games.filter(\.automaticPractice), analyses: analyses)
            guard !Task.isCancelled else { return [] }
            if let prepared, prepared.endings == exact {
                decks = prepared
            } else {
                decks = DailyDecks(practice: practice, games: games, analyses: analyses, session: session, now: now,
                                   prior: assessed, due: due, endings: exact, reports: reports)
            }
        }
        let weaknesses = decks?.weaknesses ?? ExampleFocus(games: [], analyses: analyses, practice: practice)
        guard !Task.isCancelled else { return [] }

        func add(_ item: Exercise, kind: DailyKind) {
            guard let board = Decision(item, library: index)?.position, !used.contains(board.practiceKey),
                  !families.contains(board.labFamily) else { return }
            let alias = linkedGame(item.gameID)
            if !session.unlimited, let id = item.gameID, usedGames.contains(id) || alias.map(sources.contains) == true { return }
            let due = schedule[item]?.due
            if due != nil {
                // An ungraded submission from a previous session leaves the card due.
                // The used-board check above still prevents another grade in this one.
                guard eligibleReviews.contains(item) else { return }
            } else {
                guard !reserved.contains(board.practiceKey), !attempted.contains(board.practiceKey),
                      item.eligibleForStudy(in: index, analyses: analyses, prior: kind == .decision ? assessed?[item] : nil)
                else { return }
            }
            let emphasis = focus[item]
            let reason: String
            if due != nil { reason = "A scheduled review was due." }
            else if let emphasis { reason = "Repeated misses in one group of games, including recent games. \(emphasis.title)." }
            else if kind == .puzzle { reason = "A verified puzzle from a previous game." }
            else if kind == .practical { reason = "Practice choosing between plausible moves." }
            else if kind == .sample { reason = "A built-in practice position." }
            else { reason = "" } // The recap looks up the original move only after an answer.
            let use = DailyUse(game: item.gameID, sources: alias.map { [$0] },
                               board: board.practiceKey, sibling: item.sibling?.practiceKey(in: index),
                               family: board.needsTables ? board.labFamily : nil, focus: emphasis)
            let slot = DailySlot(kind: kind, due: due != nil, reason: reason, use: use)
            var choice = DailyChoice(slot: slot, due: due, seconds: pace(kind), exercise: item)
            if due == nil, let id = item.gameID, let game = index[id], let ply = item.sourcePly {
                let moment = GameMoment(item: game, ply: ply)
                choice.original = moment.grade(in: analyses)
                if choice.original == nil, analyses[id]?.results[ply]?.assessment.hasTrainingScores == true { return }
                if choice.original == .miss, let score = maia[item],
                   analyses[id]?.results[ply]?.assessment.best == score.best {
                    choice.mistakePriority = score.priority
                }
                if choice.original == .miss, !weaknesses.ranked.isEmpty {
                    let missed = ExampleFocus.opportunities(at: moment, analyses: analyses, practice: practice)
                    if let rank = weaknesses.ranked.firstIndex(where: { missed[$0] == true }) {
                        choice.weakness = rank
                        if !item.isPunishment { choice.weaknessReason = weaknesses.reason(for: weaknesses.ranked[rank]) }
                    }
                }
            }
            candidates.append(choice)
        }

        if let decks {
            random = decks.random
            focus = decks.focus
            var pool = decks.decisions
            // The fixed-set selector caps reviews before Today can exclude
            // already-seen boards. Consider the remaining cards here too.
            guard !Task.isCancelled else { return [] }
            let queued = Set(pool)
            pool += due.filter { $0.gameID != nil && !queued.contains($0) }
            let puzzles = decks.puzzles, practical = decks.practical
            // A daily prevention or punishment keeps its paired proof even
            // when its root also qualified as a standalone puzzle.
            var offered = Set<Exercise>()
            for item in pool {
                guard practice.eligiblePair(item, fromDaily: true, games: index, analyses: analyses) != nil else { continue }
                offered.insert(item)
                add(item, kind: .decision)
            }
            let paired = Set(candidates.compactMap { $0.slot.use.game })
            // A due card outside a fixed deck's cap still needs its original grading path.
            for (kind, deck) in [(DailyKind.puzzle, puzzles.items + puzzles.dueItems),
                                 (.practical, practical.items + practical.dueItems)] {
                for item in deck where offered.insert(item).inserted {
                    if let id = item.gameID, paired.contains(id), schedule[item] == nil { continue }
                    add(item, kind: kind)
                }
            }
            // Keep other graded decisions from that game in the draw, including sound ones.
            // Only the chosen position consumes that game for the session.
            let specialized = Set(candidates.compactMap { $0.slot.use.game })
            for item in pool where offered.insert(item).inserted {
                if let id = item.gameID, specialized.contains(id), schedule[item] == nil, focus[item] == nil,
                   let game = index[id], let ply = item.sourcePly,
                   GameMoment(item: game, ply: ply).grade(in: analyses) == nil { continue }
                add(item, kind: .decision)
            }
            guard !Task.isCancelled else { return [] }
            if await !resources.store.hasExamples {
                starterLinks = ReferenceLinks()
            } else if !session.referencesUnavailable, let history = try? await referenceHistory(sources: sources),
                      let refs = try? await resources.store.dailyChoices(excluding: history, range: resources.range,
                                                                        linked: resources.linked, now: now) {
                starterLinks = refs.starterLinks
                examples = refs.prepared
                let cost = pace(.reference)
                for puzzle in refs.due where !used.contains(puzzle.board.practiceKey) && !families.contains(puzzle.board.labFamily) {
                    let origins = refs.sources[puzzle.id] ?? puzzle.gameKeys
                    guard origins.isDisjoint(with: sources), !reserved.contains(puzzle.board.practiceKey) else { continue }
                    let use = DailyUse(sources: origins, board: puzzle.board.practiceKey,
                                       family: puzzle.board.needsTables ? puzzle.board.labFamily : nil)
                    let slot = DailySlot(kind: .reference, due: true, reason: "A scheduled puzzle review was due.",
                                         use: use, referenceKey: puzzle.id)
                    candidates.append(DailyChoice(slot: slot, due: puzzle.due, seconds: cost))
                }
                if !refs.ready.isEmpty {
                    candidates += self.examples(refs.ready, focus: weaknesses, seconds: cost)
                }
            }

            let endingCost = pace(.ending)
            // This preference applies only to full Lab runs. Endgame positions
            // in ordinary decisions and puzzles keep their own eligibility.
            if resources.includeEndgames, session.remaining >= endingCost {
                let book = practice.lab
                let scheduled = Set(book.cards.values.map { $0.exercise.line.key })
                var endings = book.due(at: now).map { LabSuggestion(exercise: $0, selection: .due, relatedTo: nil) }
                for (key, card) in book.cards.sorted(by: { $0.key < $1.key }) {
                    guard let path = card.path, path.available <= now, path.stage == .defense,
                          card.card.due > now else { continue }
                    endings.append(LabSuggestion(exercise: card.exercise, selection: .defense, relatedTo: key))
                }
                for group in book.positions(linked: resources.linked) where !scheduled.contains(group.id) {
                    for seed in group.choices {
                        endings.append(LabSuggestion(exercise: seed, selection: seed.savedByPlayer == true ? .chosen : .fresh, relatedTo: nil))
                    }
                }
                let seen = book.seenPositions
                for offer in endings {
                    guard !Task.isCancelled else { return [] }
                    let seed = offer.exercise
                    let board = seed.line.board
                    var origins = seed.referenceGameKeys
                    if let alias = linkedGame(seed.source.gameID) { origins.insert(alias) }
                    guard seed.valid, seed.source.collection.map(resources.linked.contains) ?? true,
                          origins.isDisjoint(with: sources),
                          seed.line.board.smallEnding || resources.engineAvailable,
                          !used.contains(board.practiceKey), !reserved.contains(board.practiceKey),
                          !families.contains(board.labFamily), !(seed.source.gameID.map(usedGames.contains) ?? false),
                          offer.selection == .due || offer.relatedTo != nil || !seen.contains(seed.line.key),
                          seed.eligible(in: games, practice: practice, analyses: analyses) else { continue }
                    do { try await seed.checkTables() } catch { continue }
                    let due = offer.selection == .due ? book.cards[seed.key]?.card.due : nil
                    let reason = due != nil ? "A scheduled endgame review was due." :
                        offer.relatedTo != nil ? "Try a different defense in a related ending." : "Time for an endgame from your library."
                    let use = DailyUse(game: seed.source.gameID, sources: origins, board: board.practiceKey, family: board.labFamily)
                    let slot = DailySlot(kind: .ending, due: due != nil, reason: reason, use: use)
                    candidates.append(DailyChoice(slot: slot, due: due, seconds: endingCost, lab: offer))
                    break
                }
            }
        }

        func more(_ pool: ReviewPool) async {
            guard session.unlimited, candidates.isEmpty,
                  let review = await practice.reviewBatch(pool, games: games, analyses: analyses,
                                                           now: now, dealtBoards: used, prior: assessed) else { return }
            let kind: DailyKind = pool == .samples ? .sample : .decision
            if !review.unscored {
                for item in review.items { add(item, kind: kind) }
                return
            }
            // Repeats keep the native unscored path. Choose the least
            // recently offered board, including after relaunch.
            let byLastUse = Dictionary(session.used.enumerated().compactMap { i, use in use.board.map { ($0, i) } },
                                       uniquingKeysWith: max)
            func rank(_ item: Exercise) -> Int {
                byLastUse[Decision(item, library: index)?.position.practiceKey ?? ""] ?? -1
            }
            guard let item = review.items.min(by: { rank($0) < rank($1) }),
                  let board = Decision(item, library: index)?.position else { return }
            let use = DailyUse(game: item.gameID, board: board.practiceKey)
            let slot = DailySlot(kind: kind, due: false, reason: DailyResult.replayReason, use: use, replay: true)
            candidates.append(DailyChoice(slot: slot, due: nil, seconds: pace(kind), exercise: item))
        }
        if !session.samples { await more(.personal) }
        if session.samples || (candidates.isEmpty && session.results.allSatisfy { $0.kind == .sample }) {
            for item in practice.queue(personal: false, library: games, minutes: 180, now: now, analyses: analyses, using: &random) {
                add(item, kind: .sample)
            }
            await more(.samples)
        } else {
            // The badge includes scheduled samples. Only unscheduled samples are fallback work.
            for item in due where item.gameID == nil { add(item, kind: .sample) }
        }
        guard !Task.isCancelled else { return [] }
        return select(candidates, using: &random)
    }

    private func referenceHistory(sources: Set<String>) async throws -> ReferenceExposure {
        var history = try prepared?.history ?? ReferenceExposure(games: games, practice: practice)
        history.linkedGames.formUnion(sources)
        return history
    }
}

extension DailyPlanner {
    func examples(_ ready: [ExampleSkill: Int], focus: ExampleFocus, seconds: Double? = nil) -> [DailyChoice] {
        let top = focus.targets
        let cost = seconds ?? practice.dailyPace(.reference)
        return ExampleSkill.allCases.compactMap { skill in
            guard let count = ready[skill], count > 0 else { return nil }
            let targeted = top.contains(skill)
            let reason = targeted ? focus.reason(for: skill) : nil
            let slot = DailySlot(kind: .reference, due: false, reason: reason ?? ExampleFocus.generalReason,
                                 use: DailyUse(skill: skill), skill: skill)
            return DailyChoice(slot: slot, due: nil, seconds: cost,
                               available: count, targeted: targeted)
        }
    }

    /// A shuffled block survives a pause or a new due card without saving a second queue.
    /// Per ten new positions, draw seven personal, two targeted and one other.
    /// Independently shuffle four mistakes and one sound decision per five personal draws.
    private func draw(_ offset: Int, block: Int, seed: UInt64) -> Int {
        var random = DailyRandom(state: seed &+ UInt64(offset / block))
        return (0..<block).shuffled(using: &random)[offset % block]
    }

    func select(_ choices: [DailyChoice], using rng: inout DailyRandom) -> [DailyChoice] {
        var pool = choices.shuffled(using: &rng)
        var remaining = session.remaining
        var selected = [DailyChoice]()
        var counts = Dictionary(grouping: session.results, by: \.kind).mapValues(\.count)
        var focus = session.used.compactMap(\.focus)
        var last = session.results.last?.kind
        var previousSkill = session.used.last(where: { $0.skill != nil })?.skill
        var fresh = session.results.lazy.filter { !$0.due }.count
        func personal(_ kind: DailyKind) -> Bool { kind == .decision || kind == .practical || kind == .puzzle }
        var own = session.results.lazy.filter { !$0.due && personal($0.kind) }.count
        // One example can carry several labels. Keep the conservative preview bound.
        var references = min(24, pool.filter { $0.slot.skill != nil }.map(\.available).max() ?? 0)
        while !pool.isEmpty, !Task.isCancelled {
            let index = session.results.count + selected.count
            pool.removeAll { choice in
                if choice.slot.kind == .ending { return choice.seconds > remaining }
                return index > 0 && choice.seconds / 2 > remaining
            }
            let ticket = draw(fresh, block: 10, seed: session.seed)
            let wanted: Assessment.Grade = draw(own, block: 5, seed: ~session.seed) == 0 ? .sound : .miss
            func rank(_ i: Int) -> (Int, Int, Int, Int) {
                let choice = pool[i]
                let slot = choice.slot
                if let skill = slot.skill {
                    // Draw each skill once regardless of how many examples it has.
                    // Only the variety draw prefers other themes. Fill missing personal draws with weaknesses.
                    let group = choice.targeted == (ticket != 2) ? 0 : 1
                    return (group, previousSkill == skill ? 1 : 0, 0, 0)
                }
                let target = slot.use.focus
                let emphasize = target != nil && focus.count * 2 <= index && (focus.last != target || last != slot.kind)
                return (ticket >= 3 ? -1 : 2, last == slot.kind ? 1 : 0, counts[slot.kind, default: 0],
                        emphasize ? 0 : target != nil ? 2 : 1)
            }
            let review = pool.indices.filter { pool[$0].slot.due }.min {
                let a = pool[$0].due ?? .distantFuture, b = pool[$1].due ?? .distantFuture
                return a == b ? rank($0) < rank($1) : a < b
            }
            // Compare originals only within game decisions. Opted-in Lab work
            // still competes on variety and never takes a personal grade draw.
            let available = pool.indices.filter { !pool[$0].slot.due }
            func gameRank(_ i: Int) -> (Int, Int, Int) {
                guard let grade = pool[i].original else { return (2, 0, 0) }
                return (grade == wanted ? 0 : 1, pool[i].mistakePriority, pool[i].weakness)
            }
            let game = available.filter { personal(pool[$0].slot.kind) }.min {
                let a = gameRank($0), b = gameRank($1)
                return a == b ? rank($0) < rank($1) : a < b
            }
            let next = available.filter { $0 == game || !personal(pool[$0].slot.kind) }.min { rank($0) < rank($1) }
            guard var i = review ?? next else { break }
            // Preserve the oldest-first backlog until one more review would crowd
            // out the new third. Unlimited has no deadline, so use rolling thirds.
            if index > 0, let review, let next {
                let due = index - fresh
                let needed = (due + 2) / 2 - fresh
                // A cheap personal turn can be followed by a slower combination.
                let longest = pool.lazy.filter { !$0.slot.due }.max { $0.seconds < $1.seconds } ?? pool[next]
                let cost = longest.seconds
                let allowance = longest.slot.kind == .ending ? 0 : cost / 2
                let enoughTime = remaining - pool[review].seconds + allowance >= Double(needed) * cost
                if session.unlimited ? due >= 2 * (fresh + 1) : needed > 0 && !enoughTime { i = next }
            }
            let choice = pool.remove(at: i)
            selected.append(choice)
            if practice.daily != nil { break }
            if !choice.slot.due {
                fresh += 1
                if personal(choice.slot.kind) { own += 1 }
            }
            if let skill = choice.slot.skill {
                previousSkill = skill
                references -= 1
                if choice.available > 1 && references > 0 {
                    var more = choice
                    more.available -= 1
                    pool.append(more)
                }
            }
            remaining -= choice.seconds
            let use = choice.slot.use
            if let cue = use.focus { focus.append(cue) }
            last = choice.slot.kind
            counts[choice.slot.kind, default: 0] += 1
            pool.removeAll { other in
                if references == 0 && other.slot.skill != nil { return true }
                let next = other.slot.use
                return !use.allGames.isDisjoint(with: next.allGames) ||
                    !(use.sources ?? []).isDisjoint(with: next.sources ?? []) ||
                    (use.board != nil && (use.board == next.board || use.board == next.sibling)) ||
                    (use.sibling != nil && use.sibling == next.board) ||
                    (use.family != nil && use.family == next.family)
            }
        }
        return selected
    }
}
