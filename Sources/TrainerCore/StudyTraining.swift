import Foundation
import FSRS

/// A line is identified by its source and exact move order. Only the decision
/// to remember a response can be shared by two equivalent positions.
public struct StudyDrill: Sendable, Identifiable {
    public let id = UUID()
    public let studyID: UUID
    public let side: BoardPerspective
    public let start: [String]
    public let lines: [[String]]
    public let decisions: [StudyDecision]

    public init(study: Study, item: LibraryGame?, side: BoardPerspective, start: [String],
                lines: [[String]]) throws {
        let paths = Set(study.nodes.map(\.id))
        guard paths.contains(start), !lines.isEmpty, lines.count <= paths.count,
              Set(lines).count == lines.count else { throw LabError.invalid }
        studyID = study.id
        self.side = side
        self.start = start
        self.lines = lines
        var positions = [String: Int]()
        var found = [StudyDecision]()
        var visited = Set<[String]>()
        for path in lines {
            try Task.checkCancellation()
            guard paths.contains(path), path.starts(with: start), path.count > start.count else { throw LabError.invalid }
            let full = try study.legalLine(in: item, at: path)
            let offset = full.moves.count - path.count
            for i in start.count..<path.count {
                let board = full.boards[offset + i]
                guard board.turn == side, visited.insert(Array(path.prefix(i + 1))).inserted else { continue }
                let key = board.practiceKey, prefix = Array(path.prefix(i))
                if let j = positions[key] {
                    if !found[j].answers.contains(path[i]) { found[j].answers.append(path[i]) }
                    found[j].paths.append(Array(path.prefix(i + 1)))
                } else {
                    positions[key] = found.count
                    found.append(StudyDecision(key: key, prefix: prefix, answers: [path[i]],
                                               paths: [Array(path.prefix(i + 1))]))
                }
            }
        }
        guard !found.isEmpty else { throw StorageError("Select a line containing a move for your side.") }
        decisions = found
    }

    public func continuations(at path: [String]) -> [String] {
        var seen = Set<String>()
        return lines.compactMap { line in
            guard line.count > path.count, line.starts(with: path),
                  seen.insert(line[path.count]).inserted else { return nil }
            return line[path.count]
        }
    }
}

public struct StudyDecision: Sendable, Codable, Equatable {
    let key: String
    public let prefix: [String]
    public internal(set) var answers: [String]
    var paths: [[String]]

    func exists(in study: Study) -> Bool {
        guard !paths.isEmpty, paths.count <= study.nodes.count, Set(answers) == Set(paths.compactMap(\.last)),
              paths.first?.dropLast() == prefix[...] else { return false }
        let available = Set(study.nodes.map(\.id))
        return paths.allSatisfy { !$0.isEmpty && available.contains($0) }
    }
}

struct StudyCard: Codable, Sendable, Equatable {
    var id = UUID()
    let studyID: UUID
    var decision: StudyDecision
    var due: Date
    var card: Card?
    var lastContext: TrainingContext?
    var lastMiss: Bool?

    var group: StudyReviewGroup { card == nil ? .new : .due }

    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.group != rhs.group { return lhs.group == .due }
        return lhs.due < rhs.due
    }
}

public enum StudyReviewGroup: String, Codable, Sendable {
    case new, due
}

public struct StudyPrompt: Sendable, Identifiable {
    public let id: UUID
    public let studyID: UUID
    public let position: Position
    public let path: [String]
    public internal(set) var answers: [Move]
    public internal(set) var previous: Position?
    public internal(set) var lastMove: Move?
    public internal(set) var history: [StudyRecallStep] = []
    var linkedIDs: [UUID] = []
    var relatedGames = Set<String>()
    var group: StudyReviewGroup
    public internal(set) var due: Date
    var reviewDate: Date? { group == .due ? due : nil }
    public let gameID: String?

    var startingTurn: StudyReturn {
        StudyReturn(cardID: id, linkedIDs: linkedIDs.isEmpty ? nil : linkedIDs)
    }
}

struct StudyReturn: Codable, Sendable, Equatable {
    let cardID: UUID
    var continuation: StudyContinuation?
    // A single chapter already owns its replies. Only persist a snapshot
    // when the prompt also draws from another chapter.
    var linkedIDs: [UUID]?
    var responses: [String]?
    var answer: String?
    var revealed = false
    var finished: Bool { answer != nil || revealed }
}

/// Group shared prompts once per preview. Selecting a chapter before
/// a branch gives small and large chapters the same chance.
struct NewStudyStarts {
    private typealias Entry = (prompt: UUID, paths: [[String]])
    private let chapters: [[Entry]]

    init(_ practice: Practice, turns: [StudyReturn]) {
        guard !turns.isEmpty else { chapters = []; return }
        var primary = [UUID: UUID]()
        for turn in turns {
            primary[turn.cardID] = turn.cardID
            for id in turn.linkedIDs ?? [] { primary[id] = turn.cardID }
        }
        var grouped = [UUID: [Entry]]()
        for card in practice.studyCards ?? [] {
            if let id = primary[card.id] {
                grouped[card.studyID, default: []].append((id, card.decision.paths))
            }
        }
        // Use saved chapter order so the same seed gives the same result.
        chapters = practice.studies.compactMap { grouped[$0.id] }
    }

    func pick(among remaining: Set<UUID>? = nil, using random: inout DailyRandom) -> UUID? {
        func available(_ entry: Entry) -> Bool { remaining?.contains(entry.prompt) ?? true }
        let eligible = chapters.filter { $0.contains(where: available) }
        guard let chapter = eligible.randomElement(using: &random) else { return nil }

        // Each path includes the answer. Only an earlier available board
        // on that move order blocks a start, never a skipped move or a sibling.
        let entries = chapter.filter(available)
        let positions = Set(entries.flatMap { $0.paths.map { $0.dropLast() } })
        let starts = entries.filter { entry in
            entry.paths.contains { path in
                let prefix = path.dropLast()
                return prefix.indices.allSatisfy { !positions.contains(prefix.prefix($0)) }
            }
        }
        return starts.randomElement(using: &random)?.prompt
    }
}

extension Practice {
    public func studyReviewCount(for id: UUID) -> Int {
        studyCards?.filter { $0.studyID == id }.count ?? 0
    }

    public func changedResponses(in drill: StudyDrill) -> Int {
        let cards = (studyCards ?? []).filter { $0.studyID == drill.studyID }
        return drill.decisions.filter { decision in
            cards.contains { $0.decision.key == decision.key && Set($0.decision.answers) != Set(decision.answers) }
        }.count
    }

    mutating func enroll(_ drill: StudyDrill, at now: Date) {
        var cards = studyCards ?? []
        for decision in drill.decisions {
            if let index = cards.firstIndex(where: { $0.studyID == drill.studyID && $0.decision.key == decision.key }) {
                if Set(cards[index].decision.answers) == Set(decision.answers) {
                    cards[index].decision = decision
                } else {
                    cards[index] = StudyCard(studyID: drill.studyID, decision: decision, due: now)
                }
            } else {
                cards.append(StudyCard(studyID: drill.studyID, decision: decision, due: now))
            }
        }
        studyCards = cards
    }

    /// Prune just the paths removed by an edit. Deleting a duplicate
    /// move order keeps the old interval, losing a reply restarts recall.
    mutating func updateStudyCards(for study: Study, previous: Study, restoring snapshot: StudyEditSnapshot?) {
        guard let cards = studyCards, !cards.isEmpty || snapshot != nil else { return }
        let paths = Set(study.nodes.map(\.id))
        var result = cards.compactMap { card -> StudyCard? in
            guard card.studyID == study.id else { return card }
            let remaining = card.decision.paths.filter { paths.contains($0) }
            guard let first = remaining.first else { return nil }
            guard remaining.count != card.decision.paths.count else { return card }
            let moves = Set(remaining.compactMap(\.last))
            let decision = StudyDecision(key: card.decision.key, prefix: Array(first.dropLast()),
                                         answers: card.decision.answers.filter(moves.contains), paths: remaining)
            if moves.count != card.decision.answers.count {
                return StudyCard(studyID: study.id, decision: decision, due: study.updated)
            }
            var same = card
            same.decision = decision
            return same
        }
        if let snapshot, snapshot.value.id == study.id {
            for link in snapshot.links where !link.decision.exists(in: previous) && link.decision.exists(in: study) {
                if let i = result.firstIndex(where: { $0.studyID == study.id && $0.decision.key == link.decision.key }) {
                    // Restore a duplicate path without overwriting later grades.
                    if result[i].id == link.id { result[i].decision = link.decision }
                    else if result[i].card == nil && result[i].due == previous.updated { result[i] = link }
                } else { result.append(link) }
            }
        }
        studyCards = result
    }

    mutating func reconcileStudyCards(checking games: [String: LibraryGame]? = nil) {
        guard let cards = studyCards, !cards.isEmpty else { return }
        let byID = Dictionary(studies.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var ids = Set<UUID>()
        studyCards = cards.filter { card in
            guard let study = byID[card.studyID], ids.insert(card.id).inserted,
                  card.due.timeIntervalSinceReferenceDate.isFinite else { return false }
            guard card.decision.exists(in: study) else { return false }
            if let games {
                let item = study.gameID.flatMap { games[$0] }
                return card.decision.paths.allSatisfy {
                    study.position(in: item, at: Array($0.dropLast()))?.practiceKey == card.decision.key
                }
            }
            return true
        }
    }

    func prompt(_ card: StudyCard, games: [String: LibraryGame], continuation: StudyContinuation? = nil) -> StudyPrompt? {
        guard let study = studies.first(where: { $0.id == card.studyID }) else { return nil }
        let item = study.gameID.flatMap { games[$0] }
        let decision = card.decision
        let path = continuation?.path ?? decision.prefix
        guard let position = study.position(in: item, at: path), position.practiceKey == decision.key,
              !decision.answers.isEmpty else { return nil }
        let moves = decision.answers.compactMap { position.parse($0) }
        guard moves.count == decision.answers.count else { return nil }
        var prompt = StudyPrompt(id: card.id, studyID: study.id, position: position, path: path,
                                 answers: moves, group: card.group,
                                 due: card.due, gameID: item?.id)
        if let continuation {
            guard decision.paths.contains(where: { $0.dropLast() == path[...] }),
                  prompt.restore(continuation, in: study, item: item) else { return nil }
        }
        return prompt
    }

    /// Identical blind prompts accept any enrolled reply in the same source
    /// pool. A position with a returning link counts once as due. Future
    /// links contribute answers only, never a grade or a review date.
    func availableStudyPrompts(games: [String: LibraryGame], at date: Date, group filter: StudyReviewGroup? = nil,
                               following branches: [UUID: StudyContinuation]? = nil) -> [StudyPrompt] {
        struct Group: Hashable {
            let board: String
            let pool: MaterialPool?
        }
        guard let cards = studyCards, !cards.isEmpty else { return [] }
        let reserved = reservedReviewBoards(in: games, at: date)
        let pending = Set(cards.lazy.filter { $0.due <= date && (branches == nil || branches?[$0.id] != nil) }
            .map { $0.decision.key })
        let sources = Dictionary(studies.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var groups = [Group: [StudyCard]]()
        for card in cards where pending.contains(card.decision.key) && !reserved.contains(card.decision.key) {
            guard !Task.isCancelled else { return [] }
            guard let study = sources[card.studyID] else { continue }
            let game = study.gameID.flatMap { games[$0] }
            guard study.gameID == nil || game != nil else { continue }
            let group = Group(board: card.decision.key, pool: game.map(MaterialPool.init))
            groups[group, default: []].append(card)
        }
        return groups.values.compactMap { group -> StudyPrompt? in
            // Keep the actual move order as the anchor, even if another
            // chapter's equivalent decision has an earlier review date.
            let ready = group.lazy.filter { $0.due <= date }
            guard !Task.isCancelled, let priority = ready.min(by: StudyCard.precedes),
                  filter == nil || priority.group == filter else { return nil }
            let first: StudyCard
            if let branches {
                guard let anchor = ready.filter({ branches[$0.id] != nil }).min(by: StudyCard.precedes) else { return nil }
                first = anchor
            } else {
                first = priority
            }
            guard var value = prompt(first, games: games, continuation: branches?[first.id]) else { return nil }
            value.group = priority.group
            value.due = priority.due
            for other in group where other.id != first.id {
                for answer in other.decision.answers {
                    if let move = value.position.parse(answer), !value.answers.contains(move) { value.answers.append(move) }
                }
                if other.due <= date {
                    value.linkedIDs.append(other.id)
                    if let id = sources[other.studyID]?.gameID { value.relatedGames.insert(id) }
                }
            }
            return value
        }.sorted { ($0.due, $0.id.uuidString) < ($1.due, $1.id.uuidString) }
    }

    func validStudyReturn(in games: [String: LibraryGame]) -> Bool {
        guard let response = daily?.slot?.study else { return true }
        let ids = Set((response.linkedIDs ?? []) + [response.cardID])
        let shared = (studyCards ?? []).filter { ids.contains($0.id) }
        let sources = Dictionary(studies.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func pool(_ card: StudyCard) -> MaterialPool? {
            sources[card.studyID]?.gameID.flatMap { games[$0] }.map(MaterialPool.init)
        }
        guard shared.count == ids.count, let primary = shared.first(where: { $0.id == response.cardID }),
              shared.allSatisfy({ $0.decision.key == primary.decision.key && pool($0) == pool(primary) }),
              daily?.slot?.use.game == sources[primary.studyID]?.gameID else { return false }
        if let continuation = response.continuation {
            guard let prompt = prompt(primary, games: games, continuation: continuation),
                  let daily, daily.results.count >= continuation.count else { return false }
            let prior = daily.results.suffix(continuation.count)
            for (i, pair) in zip(prior, prompt.history).enumerated() {
                guard case .study(let previous) = pair.0.review, previous.answer == pair.1.move.uci,
                      (previous.continuation?.count ?? 0) == i else { return false }
                if let prefix = previous.continuation?.path,
                   prefix != Array(continuation.path.dropLast((continuation.count - i) * 2)) { return false }
            }
        }
        guard let responses = response.responses else { return ids.count == 1 }
        guard Set(shared.flatMap({ $0.decision.answers })).isSubset(of: responses) else { return false }
        let compatible = (studyCards ?? []).filter { $0.decision.key == primary.decision.key && pool($0) == pool(primary) }
        return Set(responses).isSubset(of: Set(compatible.flatMap { $0.decision.answers }))
    }

    mutating func exposeStudy(_ study: Study, board: Position, ply: Int, at now: Date) {
        if measurements == nil { measurements = ObservationLog() }
        measurements?.studyView(study.gameID, board: board, at: now)
        if let document = study.document, board.labEnding,
           lab.views?.contains(where: { $0.practiceKey == board.practiceKey }) != true {
            let view = LabView(at: now, screen: .study, source: .study(document.title), run: nil,
                               ply: ply, family: board.labFamily, key: board.referenceKey.base64EncodedString(),
                               practiceKey: board.practiceKey)
            editLab { book in
                if book.views == nil { book.views = [] }
                book.views?.append(view)
            }
        }
    }
}

public extension Library {
    func enrollStudy(_ drill: StudyDrill, now: Date = .now) -> Bool {
        guard let study = practice.studies.first(where: { $0.id == drill.studyID }), canBrowse(study),
              drill.decisions.allSatisfy({ $0.exists(in: study) }) else { return false }
        return edit { $0.enroll(drill, at: now) }
    }

    func stopStudyReviews(_ id: UUID) -> Bool {
        guard let study = practice.studies.first(where: { $0.id == id }), canBrowse(study) else { return false }
        return edit { $0.studyCards?.removeAll { $0.studyID == id } }
    }

    func sawStudyPath(_ id: UUID, path: [String], moves: [Move] = [], now: Date = .now) -> Bool {
        guard let study = practice.studies.first(where: { $0.id == id }), study.nodes.contains(where: { $0.id == path }),
              let board = study.position(in: study.gameID.flatMap { gamesByID[$0] }, at: path),
              canPreviewLab(board) else { return false }
        guard moves.allSatisfy({ board.legalMoves.contains($0) && canPreviewLab(board.playing($0)) }) else { return false }
        return edit { state in
            if moves.isEmpty { state.exposeStudy(study, board: board, ply: path.count, at: now) }
            for move in moves { state.exposeStudy(study, board: board.playing(move), ply: path.count + 1, at: now) }
        }
    }

    /// Restore only missing links removed by this edit. Never overwrite
    /// a newer reviewed or explicitly replaced card.
    func checkpointStudy(_ value: Study) -> StudyEditSnapshot {
        StudyEditSnapshot(value: value, links: (practice.studyCards ?? []).filter { $0.studyID == value.id })
    }

    var studyPrompt: StudyPrompt? {
        guard let slot = practice.daily?.slot, let turn = slot.study,
              let cards = practice.studyCards, let card = cards.first(where: { $0.id == turn.cardID }),
              var prompt = practice.prompt(card, games: gamesByID, continuation: turn.continuation) else { return nil }
        prompt.group = slot.due ? .due : .new
        prompt.linkedIDs = turn.linkedIDs ?? []
        if !turn.finished, !prompt.linkedIDs.isEmpty {
            let shared = Set([card.id] + prompt.linkedIDs)
            let priority = cards.lazy.filter { shared.contains($0.id) }.min(by: StudyCard.precedes)
            prompt.due = priority?.due ?? card.due
        }
        let board = prompt.position
        if let responses = turn.responses { prompt.answers = responses.compactMap { board.parse($0) } }
        return prompt
    }

    @discardableResult
    func answerStudy(_ prompt: StudyPrompt, move: Move?, session: DailySession,
                     context: TrainingContext? = nil, seconds: Double = 0, playableSeconds: Double = 0,
                     now: Date = .now) -> Bool {
        guard !Task.isCancelled, seconds.isFinite, seconds >= 0, playableSeconds.isFinite, playableSeconds >= 0,
              session.matches(practice.daily), case .study(let id) = session.current, id == prompt.id,
              practice.daily?.slot?.study?.finished == false,
              let index = practice.studyCards?.firstIndex(where: { $0.id == id }),
              let card = practice.studyCards?[index], card.due <= now,
              let current = studyPrompt, current.answers == prompt.answers, current.position == prompt.position,
              move.map({ current.position.legalMoves.contains($0) }) ?? true else { return false }
        let recalled = move.map(current.answers.contains) ?? false
        let shared = Set(current.linkedIDs + [id])
        var updated = practice.studyCards ?? []
        var changed = 0
        for i in updated.indices where shared.contains(updated[i].id) {
            let sibling = updated[i]
            guard sibling.decision.key == card.decision.key, sibling.due <= now else { return false }
            let old = sibling.card ?? FSRSDefaults().createEmptyCard(now: now)
            guard var next = try? Practice.scheduler.next(card: old, now: now, grade: recalled ? .good : .again).card
            else { return false }
            if !recalled {
                next.due = now.addingTimeInterval(86400)
                next.scheduledDays = 1
            }
            updated[i].card = next
            updated[i].due = next.due
            updated[i].lastContext = context
            updated[i].lastMiss = !recalled
            changed += 1
        }
        guard changed == shared.count else { return false }
        var draft = practice
        draft.addDailyTime(seconds)
        draft.daily?.playableSeconds += playableSeconds
        draft.studyCards = updated
        draft.daily?.slot?.study?.answer = move?.uci
        draft.daily?.slot?.study?.revealed = move == nil
        let next = recalled ? move.flatMap { draft.nextStudy(after: current, move: $0, games: gamesByID, now: now) } : nil
        if let source = draft.studies.first(where: { $0.id == current.studyID }) {
            // The line continues blind. Only terminal feedback shows other answers.
            var shown = next == nil ? Set(current.answers) : []
            if let move { shown.insert(move) }
            for answer in shown {
                draft.exposeStudy(source, board: current.position.playing(answer), ply: current.path.count + 1, at: now)
            }
        }
        if let next, let move {
            // The recap can replay only the reply shown on this turn.
            draft.daily?.slot?.study?.responses = [move.uci]
            draft.closeDailyTurn(completed: true, finish: false, now: now)
            guard let daily = draft.daily, !daily.finished,
                  draft.installStudy(next, in: daily, games: gamesByID, now: now) else { return false }
        }
        guard !Task.isCancelled else { return false }
        return edit { $0 = draft }
    }
}

public struct StudyEditSnapshot: Sendable {
    public let value: Study
    let links: [StudyCard]
}
