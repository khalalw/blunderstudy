import Foundation

public enum PairMode: String, CaseIterable, Sendable, Codable {
    case mixed = "Separate days"
    case punish = "Find the punishment"
    case prevent = "Prevent the mistake"
    case attackFirst = "Punish, then prevent"
    case defendFirst = "Prevent, then punish"
    case later = "Choose a delay"

    public var together: Bool { self == .attackFirst || self == .defendFirst }
    var requiresBoth: Bool { together || self == .later }
}

public struct PairAssignment: Codable, Sendable, Equatable {
    public let episode: MistakeEpisode
    public let mode: PairMode
    // The same spacing mode is available from a named drill and the daily queue.
    // Older attempts have no origin, so they cannot establish a blind first try.
    public let fromDaily: Bool?
    public let guided: Bool
    public let priorView: Bool
    public let related: Bool
    public let selected: Date
    public let delay: Int?
    var shown: Date?
    public internal(set) var feedback: Date?
    var retried: Date?

    public var blindFirst: Bool {
        fromDaily == true && mode == .mixed && !guided && !priorView && !related
    }

    func line(for exercise: Exercise) -> EpisodeLine {
        exercise.isPunishment ? episode.punishment : episode.prevention
    }

    func valid(_ exercise: Exercise, in games: some GameLookup) -> Bool {
        guard let item = games.game(withID: episode.gameID),
              exercise == episode.punish || exercise == episode.prevent, episode.valid(in: item),
              line(for: exercise).trainable, !guided || mode.together else { return false }
        return delay.map { (1...30).contains($0) } ?? true
    }
}

struct EpisodeView: Codable, Sendable, Equatable {
    let source: Exercise
    let episodeID: UUID
    let date: Date
}

public struct PairDeck {
    public let items: [Exercise]
    public let mode: PairMode
    public let checked: Int
    public let verified: Int
    public let due: Int

    public init(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                mode: PairMode = .mixed, now: Date = .now) {
        self.mode = mode
        let schedule = practice.schedule
        let paused = practice.familyHolds(at: now)
        let index = Dictionary(uniqueKeysWithValues: games.map { ($0.id, $0) })
        func key(_ exercise: Exercise) -> String? { exercise.practiceKey(in: index) }
        var blocked = practice.labProtectedBoards.union(practice.ambiguousPuzzles.union(paused).compactMap(key))
        for (exercise, reminder) in schedule where reminder.due > now {
            if let position = key(exercise) { blocked.insert(position) }
        }
        lazy var last = Dictionary(practice.attempts.lazy.map { ($0.exercise, $0.submitted) }, uniquingKeysWith: max)
        let seen = Set((practice.mixedViews ?? []).compactMap { key($0.exercise) })
        var checked = 0, verified = 0
        var choices = [(Exercise, Date, Date, String, String)]()
        for item in games {
            guard let job = analyses[item.id], let records = job.episodes else { continue }
            for (ply, record) in records where record.current && !job.disputed(ply) {
                let source = Exercise.game(item.id, ply)
                guard !practice.pairDisputed(source),
                      item.automaticPractice || schedule[source]?.manual == true else { continue }
                checked += 1
                guard let pair = record.episode, let before = key(pair.prevent), let after = key(pair.punish) else { continue }
                verified += 1
                if paused.contains(pair.prevent) || paused.contains(pair.punish) { continue }
                let attack = pair.punishment.trainable && !blocked.contains(after) &&
                    pair.punish.eligibleForStudy(in: index, analyses: analyses)
                let defense = pair.prevention.trainable && !blocked.contains(before) &&
                    pair.prevent.eligibleForStudy(in: index, analyses: analyses)
                if mode.requiresBoth && !(attack && defense) { continue }
                for exercise in [pair.punish, pair.prevent] {
                    if exercise.isPunishment {
                        guard attack, mode != .prevent, mode != .defendFirst else { continue }
                    } else {
                        guard defense, mode != .punish, mode != .attackFirst, mode != .later else { continue }
                    }
                    let date = min(schedule[exercise]?.due ?? .distantFuture,
                                   practice.reservations?[exercise] ?? .distantFuture)
                    let exposure = last[exercise] ?? (seen.contains(exercise.isPunishment ? after : before)
                        ? Date.distantPast.addingTimeInterval(1) : .distantPast)
                    choices.append((exercise, date, exposure, before, after))
                }
            }
        }
        // Keep the original punish-first order within one episode. Equal
        // dates across episodes must not depend on dictionary iteration.
        choices.sort {
            if $0.1 != $1.1 { return $0.1 < $1.1 }
            if $0.2 != $1.2 { return $0.2 < $1.2 }
            return ($0.0.gameID ?? "", $0.0.sourcePly ?? 0) < ($1.0.gameID ?? "", $1.0.sourcePly ?? 0)
        }
        var used = Set<String>(), boards = Set<String>()
        let selected = choices.filter { row in
            guard let id = row.0.gameID, !used.contains(id),
                  !boards.contains(row.3), !boards.contains(row.4) else { return false }
            used.insert(id)
            boards.formUnion([row.3, row.4])
            return true
        }
        items = selected.map(\.0)
        due = selected.filter { $0.1 <= now }.count
        self.checked = checked
        self.verified = verified
    }
}

public extension Practice {
    func pairDisputed(_ exercise: Exercise) -> Bool {
        guard let id = exercise.gameID, let ply = exercise.sourcePly else { return false }
        return pairDisputes?[.game(id, ply)] != nil
    }

    mutating func togglePairDispute(_ episode: MistakeEpisode, now: Date = .now) {
        if pairDisputes == nil { pairDisputes = [:] }
        let restore = pairDisputed(episode.prevent)
        pairDisputes?[episode.prevent] = restore ? nil : now
    }

    mutating func sawComparison(_ episode: MistakeEpisode, now: Date = .now) {
        if comparisons == nil { comparisons = [] }
        comparisons?.append(EpisodeView(source: episode.prevent, episodeID: episode.id, date: now))
        sawDecision(episode.prevent, session: nil, now: now)
        sawDecision(episode.punish, session: nil, now: now)
    }

    internal func familyHolds(at now: Date) -> Set<Exercise> {
        var held = Set((reservations ?? [:]).filter { $0.value > now }.keys)
        for answer in attempts where answer.submitted.addingTimeInterval(86400) > now {
            if let other = answer.exercise.sibling { held.insert(other) }
        }
        return held
    }

    // Planning only needs eligibility. Exposure affects the assignment's
    // history labels, never whether a pair enters the draw.
    internal func eligiblePair(_ exercise: Exercise, fromDaily: Bool, games: [String: LibraryGame],
                               analyses: [String: GameAnalysis]) -> MistakeEpisode? {
        guard let id = exercise.gameID, let ply = exercise.sourcePly, let item = games[id],
              let episode = analyses[id]?.episode(at: ply), !pairDisputed(exercise),
              item.automaticPractice || schedule[episode.prevent]?.manual == true || schedule[exercise]?.manual == true,
              !ambiguousPuzzles.contains(exercise),
              (exercise.isPunishment ? episode.punishment : episode.prevention).trainable else { return nil }
        if fromDaily, schedule[exercise] == nil, analyses[id]?.results[ply]?.assessment.hasTrainingScores == true,
           GameMoment(item: item, ply: ply).grade(in: analyses) != .miss { return nil }
        return episode
    }

    internal func assignment(_ exercise: Exercise, mode: PairMode, fromDaily: Bool = false, guided: Bool, delay: Int?,
                             games: [String: LibraryGame], analyses: [String: GameAnalysis],
                             exposure: inout Set<String>?, now: Date) -> PairAssignment? {
        guard let other = exercise.sibling,
              let episode = eligiblePair(exercise, fromDaily: fromDaily, games: games, analyses: analyses) else { return nil }
        func key(_ exercise: Exercise) -> String? { exercise.practiceKey(in: games) }
        if exposure == nil {
            exposure = Set(attempts.compactMap { key($0.exercise) } + (mixedViews ?? []).compactMap { key($0.exercise) })
        }
        let exposed = exposure ?? []
        let prior = schedule[exercise] != nil || key(exercise).map(exposed.contains) == true
        let related = guided || key(other).map(exposed.contains) == true
        return PairAssignment(episode: episode, mode: mode, fromDaily: fromDaily, guided: guided,
                              priorView: prior, related: related, selected: now, delay: delay)
    }

    mutating func startPairs(_ mode: PairMode, count: Int, delay: Int = 2, games: [LibraryGame],
                             analyses: [String: GameAnalysis], now: Date = .now) {
        guard active == nil, (1...10).contains(count), (1...30).contains(delay) else { return }
        let deck = PairDeck(games: games, analyses: analyses, practice: self, mode: mode, now: now)
        var prompts = [Exercise: PairAssignment](), items = [Exercise]()
        let index = games.indexed
        var exposure: Set<String>?
        for first in deck.items.prefix(count) {
            guard let task = assignment(first, mode: mode, guided: false, delay: mode == .later ? delay : nil,
                                        games: index, analyses: analyses, exposure: &exposure, now: now) else { continue }
            prompts[first] = task
            items.append(first)
            if mode.together, let second = first.sibling,
               let follow = assignment(second, mode: mode, guided: true, delay: nil,
                                       games: index, analyses: analyses, exposure: &exposure, now: now) {
                prompts[second] = follow
                items.append(second)
            }
        }
        if !items.isEmpty { active = PracticeSet(items: items, minutes: 0, pairs: prompts) }
    }

    internal mutating func completedPair(_ exercise: Exercise, now: Date) {
        reservations?[exercise] = nil
        guard let prompt = active?.pair, let days = prompt.delay, let other = exercise.sibling else { return }
        if reservations == nil { reservations = [:] }
        reservations?[other] = now.addingTimeInterval(Double(days) * 86400)
    }
}

public struct EpisodeReport: Sendable {
    public let episodes: [MistakeEpisode]
    public let screened: Int
    public let total: Int
    public let withheld: Int
    public let disputed: Int
    public var classified: Int { episodes.filter { $0.effect.classified }.count }
    public let screenedIDs: Set<String>
    public var unpunished: Int { episodes.filter { screenedIDs.contains($0.gameID) && $0.effect == .missed }.count }

    public init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice) {
        total = items.count
        var complete = Set<String>(), episodes = [MistakeEpisode]()
        var withheld = 0, disputed = 0
        for item in items {
            guard let job = analyses[item.id], !item.playerPlies.isEmpty else { continue }
            var screened = true, keys = Set<String>()
            for ply in item.playerPlies {
                guard let source = job.results[ply], !job.disputed(ply),
                      !practice.pairDisputed(.game(item.id, ply)) else {
                    if job.disputed(ply) || practice.pairDisputed(.game(item.id, ply)) { disputed += 1 }
                    screened = false
                    continue
                }
                guard source.assessment.stable, let grade = source.assessment.grade else { screened = false; continue }
                guard grade == .miss else { continue }
                guard job.episodes?[ply]?.current == true else { screened = false; continue }
                guard let episode = job.episode(at: ply) else { withheld += 1; continue }
                guard keys.insert(item.game.positions[ply].practiceKey).inserted else { continue }
                episodes.append(episode)
            }
            if screened { complete.insert(item.id) }
        }
        screenedIDs = complete
        screened = complete.count
        self.episodes = episodes
        self.withheld = withheld
        self.disputed = disputed
    }
}
