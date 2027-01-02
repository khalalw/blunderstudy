import Foundation

/// Read-only projection of a closed turn. Grades, legal history and the next
/// review date come from their original owner. A missing link is never inferred
/// from the nearest timestamp, the last move in a retry or a matching FEN.
public struct DailyHighlight: Identifiable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case miss, hint, sound, ungraded
        case recalled, different, revealed
        case ending, lostGoal(exact: Bool)

        var revisit: Bool {
            switch self {
            case .miss, .hint, .different, .revealed, .lostGoal: true
            default: false
            }
        }

        static func choice(_ grade: Assessment.Grade?, hint: Bool) -> Self {
            if hint { return .hint }
            switch grade {
            case .miss: return .miss
            case .sound: return .sound
            case nil: return .ungraded
            }
        }
    }

    public let id: Int
    public let outcome: Outcome
    public let root: LabLine
    public let played: [String]
    public let due: Date?
    public internal(set) var comparison = [String]()
    /// Only a puzzle solution has further decisions for the player. A search line is illustrative.
    public internal(set) var puzzleLine = false
    public internal(set) var savedReplies = [Move]()
    public internal(set) var gameID: String?
    public internal(set) var reference = false
    public internal(set) var answerID: UUID?
    public internal(set) var idea: String?
    public internal(set) var focus: DecisionContext?
    fileprivate var allowsCheck = false
    fileprivate var sawSolution = false
    fileprivate var retired = false

    /// The full review can reveal the idea under Compare, but a summary
    /// card must not be the first place a missed solution appears.
    public var cardIdea: String? {
        outcome == .sound || (outcome == .miss && sawSolution) ? idea : nil
    }

    /// Only ask about a decision whose lesson the player has seen. In
    /// particular, a published-line mismatch does not prove a losing move.
    public var nextGameQuestion: String? {
        guard let cardIdea, !cardIdea.isEmpty else { return nil }
        if allowsCheck, let move = played.first.flatMap(root.board.parse) {
            let board = root.board
            if board.pieces[move.from].lowercased() == "p",
               let king = board.pieces.firstIndex(of: board.turn == .white ? "K" : "k"),
               abs(king % 8 - move.from % 8) <= 2, abs(king / 8 - move.from / 8) <= 1 {
                return "Before pushing a pawn near your king, what check would it allow?"
            }
            return "After your move, what checks would your opponent have?"
        }
        switch focus {
        case .skill(.check): return "Can you take the checking piece or block the check before moving your king?"
        case .skill(.opening): return "Before developing, what does your opponent’s last move threaten?"
        case .skill(.middle): return "What’s the most forcing reply to your plan?"
        case .skill(.end): return "If you trade, which king arrives first?"
        case .conversion: return "If you simplify, can you still win the ending?"
        case .holding: return "Before trading, how could you hold the ending?"
        default: break
        }
        let line = outcome == .sound ? played : comparison
        let ply = max(0, played.count - 1)
        guard let frames = root.board.replay(line), frames.indices.contains(ply) else { return nil }
        let board = ply == 0 ? root.board : frames[ply - 1].position
        if board.inCheck { return "Can you capture, block or move out of check?" }
        if frames[ply].position.inCheck { return "Which of your checks gives your opponent the fewest replies?" }
        if frames[ply].san.contains("x") { return "If you capture, what can your opponent take back?" }
        return "After your candidate move, what is your opponent’s strongest reply?"
    }
}

/// Count all resolved first results, independently of the two replay cards.
/// Study recall and Lab have different objectives from move soundness.
public struct DailySummary: Sendable {
    /// A hint is recorded separately here even though scheduling treats it
    /// as a miss. Never combine line recall and puzzle solves with move grades.
    public struct Tally: Sendable {
        public fileprivate(set) var successes = 0, attempts = 0, assisted = 0

        fileprivate mutating func add(_ outcome: DailyHighlight.Outcome) {
            switch outcome {
            case .hint, .revealed: assisted += 1
            case .sound, .recalled: successes += 1; attempts += 1
            case .miss, .different: attempts += 1
            case .ungraded, .ending, .lostGoal: break
            }
        }
    }

    public private(set) var personal = Tally(), reviews = Tally(), unfamiliar = Tally()
    public private(set) var puzzleReviews = Tally(), samples = Tally(), recall = Tally()
    public fileprivate(set) var highlights = [DailyHighlight]()
    /// Use the reason frozen at selection, even if more games have since been analyzed.
    public fileprivate(set) var picks = [Int: String]()
    /// Details for completed turns, derived only when opening the recap.
    public fileprivate(set) var reasons = [(number: Int, text: String)]()
    public private(set) var sound = 0, graded = 0
    public private(set) var ungraded = [Int]()
    public private(set) var studies = 0, endings = 0
    public private(set) var nextReview: Date?

    public var explanations: [String] {
        var seen = Set<String>()
        return picks.keys.sorted().compactMap { picks[$0] }.filter {
            $0 != ExampleFocus.generalReason && seen.insert($0).inserted
        }
    }

    fileprivate mutating func include(_ item: DailyHighlight, result: DailyResult) {
        switch result.kind {
        case .study: recall.add(item.outcome)
        case .sample: samples.add(item.outcome)
        case .reference:
            if result.due { puzzleReviews.add(item.outcome) }
            else { unfamiliar.add(item.outcome) }
        case .decision, .puzzle, .practical:
            if result.due { reviews.add(item.outcome) }
            else { personal.add(item.outcome) }
        case .ending: break
        }
        switch item.outcome {
        case .miss, .hint: graded += 1
        case .sound: sound += 1; graded += 1
        case .ungraded: ungraded.append(item.id)
        case .recalled, .different, .revealed: studies += 1
        case .ending, .lostGoal: endings += 1
        }
        // A second verified answer retires the line, never the first grade.
        guard !item.retired else { return }
        switch item.outcome {
        case .ending, .lostGoal: break // Scheduled in Endgame Lab.
        default:
            if let date = item.due {
                nextReview = min(nextReview ?? date, date)
            }
        }
        if highlights.count < 2 {
            highlights.append(item)
        } else if item.outcome.revisit, let i = highlights.lastIndex(where: { !$0.outcome.revisit }) {
            highlights.remove(at: i)
            highlights.append(item)
        }
    }
}

extension Practice {
    public func dailyHighlights(games: [String: LibraryGame], analyses: [String: GameAnalysis],
                                store: ReferencePuzzleStore = .shared) async -> [DailyHighlight] {
        await dailySummary(games: games, analyses: analyses, store: store).highlights
    }

    public func dailySummary(games: [String: LibraryGame], analyses: [String: GameAnalysis],
                             shownReferences: Set<UUID> = [], store: ReferencePuzzleStore = .shared) async -> DailySummary {
        guard let daily, daily.finished else { return DailySummary() }
        let ids = Set(daily.results.compactMap { row -> UUID? in
            if case .attempt(let id, _) = row.review { return id }
            return nil
        })
        var answers = [UUID: Attempt]()
        if !ids.isEmpty {
            for attempt in attempts.reversed() where ids.contains(attempt.id) {
                answers[attempt.id] = attempt
                if answers.count == ids.count { break }
            }
        }

        var summary = DailySummary()
        for (index, result) in daily.results.enumerated() where result.completed {
            if Task.isCancelled { return DailySummary() }
            let number = index + 1
            var reason: String? = result.reason
            var item: DailyHighlight?
            switch result.review {
            case .attempt(let id, let focus):
                guard let attempt = answers[id] else { continue }
                item = highlight(attempt, number: number, focus: focus, games: games, analyses: analyses)
                if result.kind == .decision, !result.due, focus == nil {
                    reason = originalMoveReason(attempt, games: games, analyses: analyses)
                }
            case .study(let turn):
                item = highlight(turn, number: number, games: games)
            case .ending(let id):
                item = lab.highlight(id, number: number)
            case .reference(let id):
                item = try? await store.highlight(id, number: number)
                item?.sawSolution = shownReferences.contains(id)
                // A completed first move permits the selection rationale. The lesson
                // itself still needs evidence that the solution was shown.
                if !result.due, let item, !item.retired, !item.played.isEmpty,
                   item.outcome == .sound || item.outcome == .miss {
                    summary.picks[number] = result.reason
                }
            case nil:
                // Older decisions can have a placeholder but no link to an answer.
                if result.kind == .decision, !result.due, result.reason != DailyResult.replayReason { continue }
            }
            if result.kind == .reference, !result.due { reason = summary.picks[number] }
            if let reason, !reason.isEmpty { summary.reasons.append((number, reason)) }
            if let item { summary.include(item, result: result) }
        }
        for index in summary.highlights.indices {
            guard let id = summary.highlights[index].answerID, let attempt = answers[id],
                  let record = measurements?.records.last(where: { $0.answer == id && $0.origin == .exercise(attempt.exercise) }),
                  let commit = record.events.first(where: { $0.kind == .committed }) else { continue }
            summary.highlights[index].sawSolution = record.events.contains { $0.kind == .solution && $0.order > commit.order }
        }
        return summary
    }

    private func originalMoveReason(_ attempt: Attempt, games: [String: LibraryGame],
                                    analyses: [String: GameAnalysis]) -> String? {
        guard attempt.hint == nil, !attempt.moves.isEmpty else { return nil }
        let neutral = "A position from your game."
        guard !mixedDisputed(attempt.exercise), !pairDisputed(attempt.exercise),
              let id = attempt.exercise.gameID, let ply = attempt.exercise.sourcePly,
              let source = games[id], source.id == id, analyses[id]?.gameID == id,
              source.game.moves.indices.contains(ply), source.game.positions[ply].turn == source.side else { return neutral }
        switch GameMoment(item: source, ply: ply).grade(in: analyses) {
        case .miss: return "A mistake from your game"
        case .sound: return "A move you played well"
        case nil: return neutral
        }
    }

    private func highlight(_ attempt: Attempt, number: Int, focus: DecisionContext?,
                           games: [String: LibraryGame], analyses: [String: GameAnalysis]) -> DailyHighlight? {
        let exercise = attempt.exercise
        guard !mixedDisputed(exercise), !pairDisputed(exercise),
              let decision = Decision(exercise, library: games), let root = try? decision.replayLine()
        else { return nil }
        if let id = exercise.gameID, let ply = exercise.sourcePly, analyses[id]?.disputed(ply) == true { return nil }
        let checked = attempt.assessment.flatMap { $0.stable ? $0 : nil }
        let outcome: DailyHighlight.Outcome = attempt.pair?.guided == true
            ? .ungraded : .choice(checked?.grade, hint: attempt.hint != nil)
        var item = DailyHighlight(id: number, outcome: outcome, root: root, played: attempt.moves,
                                  due: dueDate(exercise))
        item.answerID = attempt.id
        item.gameID = exercise.gameID
        item.comparison = attempt.puzzle?.run.line ?? checked?.bestLine ?? [attempt.hint].compactMap { $0 }
        item.puzzleLine = attempt.puzzle != nil
        if case .sample = exercise, checked == nil, attempt.hint == nil {
            item.idea = decision.note
            item.comparison = [decision.example.uci]
        } else if outcome == .sound || outcome == .miss {
            item.idea = PracticeLesson.idea(for: attempt, decision: decision, analyses: analyses)
            if outcome == .miss, attempt.moves.count == 1, let line = checked?.playedLine,
               line.first == attempt.moves.first, line.count >= 2,
               checked?.witness?.played.starts(with: line.prefix(2)) != false,
               let frames = root.board.replay(Array(line.prefix(2))) {
                item.allowsCheck = frames[1].position.inCheck
            }
        }
        // Only the daily planner's already-qualified, recurring focus can
        // supply a habit. Never infer one from the player's practice grade.
        if let focus, !focus.provisional, !contested(focus, at: exercise) { item.focus = focus }
        return item
    }

    private func highlight(_ turn: StudyReturn, number: Int, games: [String: LibraryGame]) -> DailyHighlight? {
        guard turn.finished, let card = studyCards?.first(where: { $0.id == turn.cardID }),
              let source = studies.first(where: { $0.id == card.studyID }),
              let line = try? source.legalLine(in: source.gameID.flatMap { games[$0] },
                                              at: turn.continuation?.path ?? card.decision.prefix),
              line.board.practiceKey == card.decision.key else { return nil }
        let saved = turn.responses ?? card.decision.answers
        let replies = saved.compactMap { line.board.parse($0) }
        guard !replies.isEmpty, replies.count == saved.count,
              turn.answer.map({ line.board.parse($0)?.uci == $0 }) ?? true else { return nil }
        let matched = turn.answer.map(saved.contains) == true
        var item = DailyHighlight(id: number, outcome: turn.revealed ? .revealed : matched ? .recalled : .different,
                                  root: line, played: [turn.answer].compactMap { $0 }, due: card.due)
        item.savedReplies = replies
        item.gameID = source.gameID
        return item
    }
}

extension LabBook {
    fileprivate func highlight(_ id: UUID, number: Int) -> DailyHighlight? {
        guard let run = history.last(where: { $0.id == id }), run.finished != nil,
              run.waiting == nil, run.pending == nil else { return nil }
        let miss = run.firstMiss
        let start = miss?.ply ?? run.start
        guard run.line.moves.indices.contains(start), run.line.boards[start].turn == run.side else { return nil }
        let seed = run.exercise(at: start)
        let outcome: DailyHighlight.Outcome = miss.map { .lostGoal(exact: $0.exact) } ?? .ending
        var item = DailyHighlight(id: number, outcome: outcome, root: seed.line,
                                  played: run.line.moves.dropFirst(start).map(\.uci), due: cards[seed.key]?.card.due)
        item.gameID = seed.source.gameID
        item.reference = seed.source.pool == "reference"
        if let best = miss?.best, seed.line.board.parse(best)?.uci == best { item.comparison = [best] }
        return item
    }
}

extension ReferencePuzzleStore {
    fileprivate func highlight(_ id: UUID, number: Int) throws -> DailyHighlight? {
        guard hasStorage else { return nil }
        return try access { db -> DailyHighlight? in
            guard let turn = try restoreTurn(id, in: db), turn.cursor.hasFirstAnswer, turn.cursor.pending == nil else { return nil }
            let original: ReferenceAttempt
            let ply: Int
            let retired: Bool
            if let invitation = turn.invitation {
                guard let first = try firstAnswer(invitation, in: db) else { return nil }
                (original, ply, retired) = first
            } else {
                // restoreTurn verified that the puzzle still has this turn's revision.
                guard let first = turn.puzzle.latest else { return nil }
                original = first
                ply = 0
                retired = turn.puzzle.retired
            }
            let puzzle = turn.puzzle
            guard let solution = turn.invitation?.example.solution ?? puzzle.proof?.choices.first?.bestLine,
                  solution.indices.contains(ply), ply.isMultiple(of: 2) else { return nil }
            let played = Array(solution.prefix(ply)) + [original.move].compactMap { $0 }
            guard played.isEmpty || puzzle.board.replay(played) != nil else { return nil }
            var item = DailyHighlight(id: number, outcome: .choice(original.grade, hint: original.hint),
                                      root: puzzle.line, played: played, due: puzzle.due)
            item.reference = true
            if retired {
                item.retired = true
                return item
            }
            item.comparison = solution
            item.puzzleLine = turn.invitation?.example.solution != nil
            if original.grade != nil && !original.hint {
                let example = original.grade == .sound && played.last != solution[ply] ? played : solution
                item.idea = PracticeLesson.line(from: puzzle.board, moves: example, at: ply)
            }
            return item
        }
    }
}
