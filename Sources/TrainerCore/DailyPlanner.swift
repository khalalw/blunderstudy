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
    let range: ClosedRange<Int>
    let store: ReferencePuzzleStore
    var includeStudies = false
    var firstOnly = false
    var emphasis = DailyEmphasis.balanced
}

struct DailyChoice: Sendable {
    var slot: DailySlot
    let due: Date?
    let seconds: Double
    var exercise: Exercise?
    // Fresh reference choices stand for a skill until a real draw reserves the board.
    var available = 1
    var targeted = false
    // Planning only. Never put the game's verdict or theme on the presented slot.
    var original: Assessment.Grade?
    var weakness = Int.max
    var weaknessReason: String?
    var practicalChoice = false
    var mistakePriority = 1 // Unscored decisions stay with ranks 4–8.
    var threat: MaterialReview.Outcome?
    var murphyPick: MurphyPick?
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
    let peers: [Exercise: [Exercise]]
    let focus: [Exercise: DecisionContext]
    let endings: Set<Exercise>
    let random: DailyRandom
    var history: ReferenceExposure?

    init(practice: Practice, games: [LibraryGame], analyses: [String: GameAnalysis],
         session: DailySession, now: Date, prior: StudyAttempts?, due: [Exercise],
         endings: Set<Exercise>, reports: DailyReports?, includePeers: Bool) {
        let seed = session.seed &+ UInt64(session.results.count)
        var random = DailyRandom(state: seed)
        let minutes = session.unlimited ? 45 : max(10, session.minutes)
        var focus = [Exercise: DecisionContext]()
        self.endings = endings
        weaknesses = ExampleFocus(games: games, analyses: analyses, practice: practice)
        let index = games.indexed
        let reviews = due.filter { $0.gameID != nil && practice.hasDecisionAnswer($0, in: index, analyses: analyses) }
        var peers = [Exercise: [Exercise]]()
        let collect: ((Exercise, [Exercise]) -> Void)? = includePeers ? { peers[$0] = $1 } : nil
        let queued = practice.queue(personal: true, library: games, minutes: minutes, now: now, analyses: analyses,
                                    confirmedEndings: endings, prior: prior, dueReviews: reviews, reports: reports,
                                    onPeers: collect, using: &random) { patterns in
            for pattern in patterns where pattern.eligibleForFocus {
                for row in pattern.examples where !row.disputed && row.grade == .miss && focus[row.id] == nil {
                    focus[row.id] = pattern.id
                }
            }
        }
        // Today can use confirmed reviews beyond the fixed set's cap.
        let selected = Set(queued)
        decisions = queued + reviews.filter { !selected.contains($0) }
        self.focus = focus
        self.peers = peers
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
    var murphy: [Exercise: MurphyForecast] = [:]
    var reports: DailyReports?
    var prepared: DailyDecks?

    /// Estimate a mix without drawing an invitation or claiming a card.
    /// Only the next turn is committed. At each boundary, rebuild from live
    /// eligibility, actual elapsed time, and what the player has already seen.
    func choices() async -> [DailyChoice] {
        var links: ReferenceLinks?
        return await preview(starterLinks: &links).choices
    }

    func preview(starterLinks: inout ReferenceLinks?) async -> (choices: [DailyChoice], personal: Bool) {
        var examples: ExampleCandidates?
        return await draw(starterLinks: &starterLinks, examples: &examples)
    }

    func choices(starterLinks: inout ReferenceLinks?, examples: inout ExampleCandidates?) async -> [DailyChoice] {
        await draw(starterLinks: &starterLinks, examples: &examples).choices
    }

    private func draw(starterLinks: inout ReferenceLinks?, examples: inout ExampleCandidates?) async
        -> (choices: [DailyChoice], personal: Bool) {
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
        func linkedGame(_ id: String?) -> String? {
            id.flatMap { index[$0] }.flatMap(ReferenceExposure.gameKey)
        }
        // A scheduled return starts a new review even in a session that spans days.
        // Fresh draws still respect every earlier use, including undated older saves.
        func lastUses(_ keys: (DailyUse) -> [String]) -> [String: Date] {
            var dates = [String: Date]()
            for use in session.used {
                let date = use.selectedAt ?? .distantPast
                for key in keys(use) { dates[key] = max(dates[key] ?? .distantPast, date) }
            }
            return dates
        }
        let boards = lastUses { [$0.board, $0.sibling].compactMap { $0 } }
        let families = lastUses { [$0.family].compactMap { $0 } }
        let usedGames = lastUses { Array($0.allGames) }
        let sources = lastUses { Array($0.sources ?? []) + $0.allGames.compactMap { linkedGame($0) } }
        let protected = practice.labProtectedBoards
        func blocks(_ lastUse: Date?, due: Date?) -> Bool {
            guard let lastUse else { return false }
            return lastUse >= (due ?? .distantPast)
        }
        func available(_ board: Position, due: Date?) -> Bool {
            !protected.contains(board.practiceKey) && !blocks(boards[board.practiceKey], due: due) &&
                !blocks(families[board.labFamily], due: due)
        }
        let reserved = practice.reservedReviewBoards(in: index, at: now)
        let due = session.samples ? practice.due(at: now).filter { $0.gameID == nil }
            : practice.studyReviews(in: games, analyses: analyses, now: now, prior: assessed)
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
            for card in practice.availableStudyPrompts(games: index, at: now, group: session.studyGroup) {
                let board = card.position
                guard available(board, due: card.reviewDate) else { continue }
                let use = card.use(in: index)
                let origins = use.sources ?? []
                if session.studiesOnly != true,
                   use.allGames.contains(where: { blocks(usedGames[$0], due: card.reviewDate) }) ||
                   origins.contains(where: { blocks(sources[$0], due: card.reviewDate) }) {
                    continue
                }
                let slot = card.slot(use: use, turn: card.startingTurn)
                candidates.append(DailyChoice(slot: slot, due: card.reviewDate, seconds: pace(.study)))
            }
        }
        if session.studiesOnly == true { return (select(candidates, using: &random), false) }

        var decks: DailyDecks?
        if !session.samples {
            let exact = await EndgameTables.shared.confirmedChoices(items: games.filter(\.automaticPractice), analyses: analyses)
            guard !Task.isCancelled else { return ([], false) }
            if let prepared, prepared.endings == exact {
                decks = prepared
            } else {
                decks = DailyDecks(practice: practice, games: games, analyses: analyses, session: session, now: now,
                                   prior: assessed, due: due, endings: exact, reports: reports, includePeers: !murphy.isEmpty)
            }
        }
        let weaknesses = decks?.weaknesses ?? ExampleFocus(games: [], analyses: analyses, practice: practice)
        guard !Task.isCancelled else { return ([], false) }

        var alternatives = [Exercise: [DailyChoice]]()
        func add(_ item: Exercise, kind: DailyKind, alternativeTo original: Exercise? = nil) {
            let due = schedule[item]?.due
            guard let board = Decision(item, library: index)?.position, available(board, due: due) else { return }
            let alias = linkedGame(item.gameID)
            if !session.unlimited, let id = item.gameID,
               blocks(usedGames[id], due: due) || blocks(alias.flatMap { sources[$0] }, due: due) {
                return
            }
            if due != nil {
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
                if ply >= 2 { choice.slot.use.precedingBoard = game.game.positions[ply - 2].practiceKey }
                if !item.isPunishment, let result = analyses[id]?.results[ply]?.assessment,
                   let best = board.parse(result.best), choice.original != nil {
                    choice.practicalChoice = board.inCheck || result.material?.resolved == true ||
                        (!board.captures(best) && best.promotion == nil && !board.playing(best).inCheck)
                }
                if choice.original == nil, analyses[id]?.results[ply]?.assessment.hasTrainingScores == true { return }
                if choice.original == .sound, murphy[item] != nil {
                    // Match the attacked-piece groups in PracticeSelection, including
                    // the fallback for a move without a material review.
                    if let material = analyses[id]?.results[ply]?.assessment.material {
                        if material.resolved { choice.threat = material.outcome }
                    } else if ply > 0, board.newlyAttacked(after: game.game.positions[ply - 1]) {
                        choice.threat = .uncertain
                    }
                }
                if choice.original == .miss, let score = maia[item],
                   analyses[id]?.results[ply]?.assessment.best == score.best {
                    // A plausible alternative makes a better challenge than
                    // a rank-one answer when the player asks for more variety.
                    choice.mistakePriority = score.priority
                    if session.emphasis == .variety, let rank = score.rank {
                        if (2...5).contains(rank) { choice.mistakePriority = 0 }
                        if rank == 1 { choice.mistakePriority = 1 }
                    }
                }
                if choice.original == .miss, !weaknesses.ranked.isEmpty {
                    let missed = ExampleFocus.opportunities(at: moment, analyses: analyses, practice: practice)
                    if let rank = weaknesses.ranked.firstIndex(where: { missed[$0] == true }) {
                        choice.weakness = rank
                        if !item.isPunishment { choice.weaknessReason = weaknesses.reason(for: weaknesses.ranked[rank]) }
                    }
                }
            }
            if let original { alternatives[original, default: []].append(choice) }
            else { candidates.append(choice) }
        }

        if let decks {
            random = decks.random
            focus = decks.focus
            let pool = decks.decisions
            guard !Task.isCancelled else { return ([], false) }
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
                if murphy[item] != nil {
                    for peer in decks.peers[item] ?? [] where murphy[peer] != nil && !offered.contains(peer) {
                        add(peer, kind: .decision, alternativeTo: item)
                    }
                }
            }
            guard !Task.isCancelled else { return ([], false) }
            if await !resources.store.hasExamples {
                starterLinks = ReferenceLinks()
            } else if !session.referencesUnavailable, let history = try? await referenceHistory(sources: Set(sources.keys)),
                      let refs = try? await resources.store.dailyChoices(excluding: history, range: resources.range,
                                                                        linked: resources.linked, now: now) {
                starterLinks = refs.starterLinks
                examples = refs.prepared
                let cost = pace(.reference)
                for puzzle in refs.due {
                    guard let date = puzzle.due, available(puzzle.board, due: date) else { continue }
                    let origins = refs.sources[puzzle.id] ?? puzzle.gameKeys
                    guard !origins.contains(where: { blocks(sources[$0], due: date) }),
                          !reserved.contains(puzzle.board.practiceKey) else { continue }
                    let use = DailyUse(sources: origins, board: puzzle.board.practiceKey,
                                       family: puzzle.board.needsTables ? puzzle.board.labFamily : nil)
                    let slot = DailySlot(kind: .reference, due: true, reason: "A scheduled puzzle review was due.",
                                         use: use, referenceKey: puzzle.id)
                    candidates.append(DailyChoice(slot: slot, due: date, seconds: cost))
                }
                if !refs.ready.isEmpty {
                    candidates += self.examples(refs.ready, focus: weaknesses, seconds: cost)
                }
            }
        }

        func more(_ pool: ReviewPool) async {
            guard session.unlimited, candidates.isEmpty,
                  let review = await practice.reviewBatch(pool, games: games, analyses: analyses, now: now,
                                                          dealtBoards: protected.union(boards.keys), prior: assessed) else { return }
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
        guard !Task.isCancelled else { return ([], false) }
        // Availability belongs to the whole verified pool, independent of the
        // first draw. A study can link to a game without being a game decision.
        let personal = practice.daily == nil && candidates.contains { choice in
            guard case .game(let id, _) = choice.exercise, let game = index[id],
                  game.automaticPractice, !game.isSparring, !choice.slot.replay else { return false }
            return choice.slot.due || choice.original != nil
        }
        return (select(candidates, using: &random, alternatives: alternatives), personal)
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

    func select(_ choices: [DailyChoice], using rng: inout DailyRandom,
                alternatives: [Exercise: [DailyChoice]] = [:]) -> [DailyChoice] {
        lazy var shown = practice.previouslyShown(in: games.indexed)
        lazy var occupied = Set(choices.flatMap { [$0.slot.use.board, $0.slot.use.sibling].compactMap { $0 } })
        let emphasis = session.emphasis ?? .balanced
        let catchingUp = emphasis == .catchUp
        var pool = (catchingUp ? choices.filter(\.slot.due) : choices).shuffled(using: &rng)
        var previousBoards = Set(session.used.compactMap(\.board))
        var previousStarts = Set(session.used.compactMap(\.precedingBoard))
        lazy var starts = NewStudyStarts(practice, turns: choices.compactMap { $0.slot.due ? nil : $0.slot.study })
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
            if index > 0 { pool.removeAll { $0.seconds / 2 > remaining } }
            if catchingUp && index >= 3 { break }
            let drawIndex = draw(fresh, block: 10, seed: session.seed)
            // Shuffle within pairs for Variety. A short session can see
            // both sources without always advertising which one comes first.
            let ticket: Int
            switch emphasis {
            case .games: ticket = drawIndex == 0 ? 0 : 3
            case .variety:
                let personal = draw(fresh, block: 2, seed: session.seed) == 1
                ticket = personal ? 3 : ((fresh / 2).isMultiple(of: 2) ? 0 : 2)
            default: ticket = drawIndex
            }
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
            // Compare originals only within game decisions.
            lazy var wanted: Assessment.Grade = draw(own, block: 5, seed: ~session.seed) == 0 ? .sound : .miss
            func gameRank(_ i: Int) -> (Int, Int, Int, Int, Int) {
                let choice = pool[i]
                // Defer a sibling continuation or the very next decision
                // from another game. Keep it available in a small library.
                let related = choice.slot.use.precedingBoard.map { previousBoards.contains($0) || previousStarts.contains($0) } == true
                let grade = choice.original.map { $0 == wanted ? 0 : 1 } ?? 2
                return (related ? 1 : 0, grade, choice.mistakePriority, choice.weakness, choice.practicalChoice ? 0 : 1)
            }
            func freshChoice() -> Int? {
                let game = pool.indices.filter { personal(pool[$0].slot.kind) }.min {
                    let a = gameRank($0), b = gameRank($1)
                    return a == b ? rank($0) < rank($1) : a < b
                }
                // A player's first session should get to their own game
                // quickly. Never advertise the source or verdict on the turn.
                if index == 0, game != nil, !games.isEmpty,
                   !practice.attempts.reversed().contains(where: { $0.exercise.gameID != nil }) {
                    let imported = Set(games.lazy.filter { $0.automaticPractice && !$0.isSparring }.map(\.id))
                    let ready = pool.indices.filter { i in
                        guard personal(pool[i].slot.kind), let id = pool[i].exercise?.gameID else { return false }
                        return imported.contains(id) && pool[i].original != nil
                    }
                    if let first = ready.min(by: { a, b in
                        if pool[a].original != pool[b].original { return pool[a].original == .miss }
                        return gameRank(a) < gameRank(b)
                    }) { return first }
                }
                // Choose from the remaining positions, including after a skip.
                // The entire repertoire still gets one entry against the best game.
                let studyIDs = Set(pool.compactMap { $0.slot.study?.cardID })
                let start = starts.pick(among: studyIDs, using: &rng)
                let study = pool.firstIndex { $0.slot.kind == .study && $0.slot.study?.cardID == start }
                let local = [game, study].compactMap { $0 }.shuffled(using: &rng).min { rank($0) < rank($1) }
                return pool.indices.filter {
                    let kind = pool[$0].slot.kind
                    return $0 == local || (!personal(kind) && kind != .study)
                }.min { rank($0) < rank($1) }
            }
            guard let i = review ?? freshChoice() else { break }
            let draw = pool[i]
            if draw.original == .sound, !draw.slot.due, !draw.slot.replay,
               let item = draw.exercise, murphy[item] != nil {
                // One ticket per game. Compare same-game alternatives only
                // after the normal draw has decided which kind of turn to give.
                let count = pool.count
                for peer in alternatives[item] ?? [] {
                    guard let key = peer.slot.use.board, !occupied.contains(key), !previousBoards.contains(key) else { continue }
                    pool.append(peer)
                }
                let pick = MurphyPick.choose(i, among: pool.indices, seed: session.seed &+ UInt64(own)) { j in
                    let peer = pool[j]
                    guard peer.original == .sound, !peer.slot.due, !peer.slot.replay,
                          peer.slot.kind == draw.slot.kind, peer.threat == draw.threat,
                          case let .game(id, ply) = peer.exercise, analyses[id]?.episode(at: ply) == nil,
                          peer.slot.use.board.map(shown.contains) != true,
                          gameRank(j) == gameRank(i), rank(j) == rank(i) else { return nil }
                    return murphy[.game(id, ply)]
                }
                if let (winner, pick) = pick {
                    // Keep the displaced choice in its peer's place in the preview.
                    pool.swapAt(i, winner)
                    pool[i].murphyPick = pick
                }
                pool.removeSubrange(count...)
            }
            // Unlimited shows no total. Next draws again from live eligibility.
            if practice.daily != nil || resources.firstOnly { return [pool[i]] }
            let choice = pool.remove(at: i)
            selected.append(choice)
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
            if let key = use.board { previousBoards.insert(key) }
            if let key = choice.slot.use.precedingBoard { previousStarts.insert(key) }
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
