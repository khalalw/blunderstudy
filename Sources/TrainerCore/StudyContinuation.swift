import Foundation

/// Only store the selected move order and the number of earlier decisions.
/// The study owns the moves, comments and board history. Each grade stays
/// with its original daily turn.
struct StudyContinuation: Codable, Equatable, Sendable {
    static let limit = 5
    let path: [String]
    let count: Int
}

public struct StudyRecallStep: Sendable {
    let move: Move
    public let san: String
    public let replySAN: String
    public let note: String
}

public extension Study {
    func recallNote(at path: [String], answer: Move?) -> String {
        if let answer, let node = nodes.first(where: { $0.id == path + [answer.uci] }), !node.note.isEmpty {
            return node.note
        }
        return nodes.first { $0.id == path }?.note ?? ""
    }
}

extension StudyPrompt {
    func slot(use: DailyUse, turn: StudyReturn) -> DailySlot {
        let reason = group == .due ? "A saved study position was due for recall." : "First attempt at a saved study position."
        return DailySlot(kind: .study, due: group == .due, reason: reason, use: use, study: turn)
    }

    mutating func restore(_ line: StudyContinuation, in study: Study, item: LibraryGame?) -> Bool {
        guard (1..<StudyContinuation.limit).contains(line.count), path.count >= line.count * 2 else { return false }
        let start = path.count - line.count * 2
        guard var board = study.position(in: item, at: Array(path.prefix(start))) else { return false }
        for i in stride(from: start, to: path.count, by: 2) {
            guard let move = board.parse(path[i]) else { return false }
            let after = board.playing(move)
            guard let reply = after.parse(path[i + 1]) else { return false }
            let note = study.recallNote(at: Array(path.prefix(i)), answer: move)
            history.append(StudyRecallStep(move: move, san: board.san(move), replySAN: after.san(reply), note: note))
            previous = after
            lastMove = reply
            board = after.playing(reply)
        }
        return board == position
    }

    func use(in games: [String: LibraryGame]) -> DailyUse {
        var use = DailyUse(game: gameID, relatedGames: relatedGames, board: position.practiceKey,
                           family: position.needsTables ? position.labFamily : nil)
        use.sources = Set(use.allGames.compactMap { games[$0].flatMap(ReferenceExposure.gameKey) })
        return use
    }
}

extension Practice {
    mutating func installStudy(_ prompt: StudyPrompt, in session: DailySession,
                               games: [String: LibraryGame], now: Date) -> Bool {
        guard let source = studies.first(where: { $0.id == prompt.studyID }) else { return false }
        var turn = StudyReturn(cardID: prompt.id)
        if !prompt.history.isEmpty {
            turn.continuation = StudyContinuation(path: prompt.path, count: prompt.history.count)
        }
        let responses = prompt.answers.map(\.uci)
        if !prompt.linkedIDs.isEmpty || responses != studyCards?.first(where: { $0.id == prompt.id })?.decision.answers {
            turn.linkedIDs = prompt.linkedIDs
            turn.responses = responses
        }
        var current = session
        var use = prompt.use(in: games)
        use.selectedAt = now
        current.slot = prompt.slot(use: use, turn: turn)
        current.current = .study(prompt.id)
        daily = current
        exposeStudy(source, board: prompt.position, ply: prompt.path.count, at: now)
        return true
    }

    /// The first answer may select a different enrolled chapter. Thereafter
    /// follow the exact prefix, never splicing lines at a transposition.
    func nextStudy(after prompt: StudyPrompt, move: Move, games: [String: LibraryGame], now: Date) -> StudyPrompt? {
        let count = prompt.history.count + 1
        guard let daily, count < StudyContinuation.limit, daily.remaining >= dailyPace(.study) / 2,
              let cards = studyCards, !Task.isCancelled else { return nil }
        let links = Set([prompt.id] + prompt.linkedIDs)
        var prefixes = [UUID: Set<[String]>]()
        for card in cards where links.contains(card.id) {
            for path in card.decision.paths where path.last == move.uci {
                if count > 1 && (card.id != prompt.id || path.dropLast() != prompt.path[...]) { continue }
                prefixes[card.studyID, default: []].insert(path)
            }
        }
        guard !prefixes.isEmpty else { return nil }
        var branches = [UUID: StudyContinuation]()
        for card in cards where card.due <= now && card.decision.key != prompt.position.practiceKey {
            guard let starts = prefixes[card.studyID] else { continue }
            for path in card.decision.paths where path.count >= 3 && starts.contains(Array(path.dropLast(2))) {
                branches[card.id] = StudyContinuation(path: Array(path.dropLast()), count: count)
                break
            }
        }
        guard !branches.isEmpty else { return nil }

        // Never revive a skipped board or another source already used in a
        // mixed session. Within this line the same source is expected.
        let earlier = daily.used.dropLast(prompt.history.count)
        // Return to the planner before introducing new material after a review.
        let group = daily.isScheduledReview ? .due : daily.studyGroup
        let prompts = availableStudyPrompts(games: games, at: now, group: group, following: branches)
        let choices = prompts.filter { candidate in
            let use = candidate.use(in: games)
            let since = candidate.reviewDate ?? .distantPast
            guard !daily.used.contains(where: { prior in
                (prior.selectedAt ?? .distantPast) >= since &&
                (prior.board == use.board || prior.sibling == use.board || prior.family == candidate.position.labFamily)
            }) else { return false }
            return daily.focusedStudy || !earlier.contains { prior in
                (prior.selectedAt ?? .distantPast) >= since &&
                (!use.allGames.isDisjoint(with: prior.allGames) ||
                 !(use.sources ?? []).isDisjoint(with: prior.sources ?? []))
            }
        }
        // Prefer due branches, then misses and less-practiced replies.
        // Break ties with the session seed so a resume won't reroll the reply.
        var random = DailyRandom(state: daily.seed &+ UInt64(daily.results.count))
        let candidates = cards.filter { branches[$0.id] != nil }
        func rank(_ value: StudyPrompt) -> (Int, Int, Int) {
            let card = candidates.first { $0.id == value.id }
            return (value.group == .due ? 0 : 1, card?.lastMiss == true ? 0 : 1, card?.card?.reps ?? 0)
        }
        return choices.shuffled(using: &random).min { rank($0) < rank($1) }
    }
}
