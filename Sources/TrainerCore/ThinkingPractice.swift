import Foundation

public enum ThinkingMode: String, CaseIterable, Codable, Sendable {
    case recognition = "Recognition", calculation = "Calculation"
}

public enum ThinkingClock: String, CaseIterable, Codable, Sendable {
    case untimed = "Untimed", shared = "2 min per set", original = "Game clock"
}

public enum TimeCall: String, CaseIterable, Codable, Sendable {
    case play = "Play now", think = "Take time"
}

public enum ThinkingDisplay: String, CaseIterable, Codable, Sendable {
    case board = "Board", visualize = "Visualize", blind = "Blindfold"
}

public struct ThinkingDraft: Codable, Sendable, Equatable {
    public private(set) var call: TimeCall?
    public private(set) var callSeconds: Double?
    public private(set) var line = [String]()
    public private(set) var candidates = [String]()
    public var display: ThinkingDisplay {
        didSet {
            guard display != oldValue else { return }
            if studying == true {
                studying = false
                return
            }
            guard peeked != true else { return }
            if oldValue == .blind { peek = .blind }
            if oldValue == .visualize && display == .board { peek = .visualize }
        }
    }
    public var note = ""
    public var confidence: Int?
    public var seconds: Double = 0

    // Missing in schema 23. An unobserved peek is distinct from a known clean
    // attempt, even when an old draft is resumed and submitted in this build.
    private enum Peek: String, Codable, Sendable { case none, visualize, blind }
    private var peek: Peek?
    private var requestedPlies: Int?
    public private(set) var studying: Bool?

    public var peeked: Bool? { peek.map { $0 != .none } }
    public var recordedDisplay: ThinkingDisplay {
        switch peek {
        case .blind: .blind
        case .visualize: .visualize
        default: display
        }
    }

    func context(mode: ThinkingMode, clock: ThinkingClock) -> String {
        let setting = [mode.rawValue, clock.rawValue, recordedDisplay.rawValue].joined(separator: " · ")
        return peeked == true ? setting + " · Peeked" : setting
    }

    public var lineLimit: Int {
        get { requestedPlies ?? 3 }
        set { requestedPlies = newValue }
    }

    public init(display: ThinkingDisplay = .board, lineLimit: Int = 3) {
        self.display = display
        requestedPlies = lineLimit
        peek = Peek.none
        studying = display == .blind
    }

    /// A fresh hidden-board position is shown once for memorization. Switching
    /// back to hidden during an attempt must never reveal the position again.
    public mutating func hideAfterStudy() {
        if studying == true { studying = false }
    }

    public mutating func decide(_ value: TimeCall) {
        guard call == nil, line.isEmpty else { return }
        call = value
        callSeconds = seconds
    }

    public mutating func undo() { _ = line.popLast() }

    public mutating func keepCandidate() {
        guard let first = line.first, candidates.count < 3, !candidates.contains(first) else { return }
        candidates.append(first)
        line.removeAll()
    }

    public mutating func removeCandidate(_ token: String) { candidates.removeAll { $0 == token } }

    public func canEnter(for decision: Decision, mode: ThinkingMode) -> Bool {
        inputPath(in: decision, mode: mode, adding: 1) != nil
    }

    private func inputPath(in decision: Decision, mode: ThinkingMode, adding count: Int) -> LabLine? {
        guard studying != true, mode == .calculation || call != nil, count > 0,
              line.count + count <= (mode == .calculation ? lineLimit : 1),
              let path = path(in: decision), path.ended == nil else { return nil }
        return path
    }

    // Validate the entire paste atomically, including moves past mate or an automatic draw.
    public mutating func enter(_ text: String, for decision: Decision, mode: ThinkingMode) -> Bool {
        guard text.utf8.count <= 256 else { return false }
        let tokens = text.split(whereSeparator: \.isWhitespace)
        guard var path = inputPath(in: decision, mode: mode, adding: tokens.count) else { return false }
        var moves = [String]()
        for token in tokens {
            guard path.ended == nil, let move = path.board.parse(String(token)) else { return false }
            path.append(move)
            moves.append(move.uci)
        }
        line += moves
        return true
    }

    private func path(in decision: Decision) -> LabLine? {
        guard var path = try? decision.replayLine() else { return nil }
        for token in line {
            guard path.ended == nil, let move = path.board.parse(token), move.uci == token else { return nil }
            path.append(move)
        }
        return path
    }

    public func ready(for decision: Decision, mode: ThinkingMode) -> Bool {
        valid(decision, mode: mode, complete: true)
    }

    fileprivate func valid(_ decision: Decision, mode: ThinkingMode, complete: Bool) -> Bool {
        guard studying != true || (!complete && display == .blind && line.isEmpty && candidates.isEmpty),
              [3, 5].contains(lineLimit), line.count <= lineLimit,
              confidence.map({ [50, 75, 90].contains($0) }) ?? true,
              seconds.isFinite, seconds >= 0,
              candidates.count <= 3, Set(candidates).count == candidates.count,
              candidates.allSatisfy({ decision.position.parse($0)?.uci == $0 }),
              let path = path(in: decision) else { return false }
        switch mode {
        case .recognition:
            guard display == .board, candidates.isEmpty, line.count <= 1, (call == nil) == (callSeconds == nil),
                  (0...seconds).contains(callSeconds ?? 0), call != nil || line.isEmpty else { return false }
            return !complete || !line.isEmpty
        case .calculation:
            guard call == nil, callSeconds == nil else { return false }
            return !complete || line.count >= 2 || (!line.isEmpty && path.ended != nil)
        }
    }
}

public struct ThinkingSet: Codable, Sendable, Equatable {
    public private(set) var id = UUID()
    public let mode: ThinkingMode
    public let clock: ThinkingClock
    public internal(set) var used: Double = 0
    public internal(set) var draft = ThinkingDraft()
    public internal(set) var answer: UUID?

    public func budget(before: Int?) -> Double? {
        switch clock {
        case .untimed: nil
        case .shared: 120 - used
        case .original: before.map { Double($0) / 100 }
        }
    }
}

public struct ThinkingAttempt: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let set: UUID
    public let mode: ThinkingMode
    public let clock: ThinkingClock
    public let budget: Double?
    public let exercise: Exercise
    public let submitted: Date
    public let draft: ThinkingDraft
    public fileprivate(set) var checks = [Int: Assessment]()

    public var overBudget: Bool { budget.map { draft.seconds > $0 } ?? false }

    fileprivate func accepts(_ result: Assessment, at index: Int, decision: Decision) -> Bool {
        guard draft.line.indices.contains(index), let path = decision.position.replay(draft.line),
              result.grade == nil || result.stable else { return false }
        let board = index == 0 ? decision.position : path[index - 1].position
        return Decision.validate(result, on: board, for: path[index].move)
    }
}

/// Group by the chosen limit even if a line ends early. Only verified verdicts
/// contribute to a move's counts. Missing and unstable checks stay ungraded.
public struct ThinkingGroup: Identifiable, Sendable {
    public struct ID: Hashable, Sendable {
        let mode: ThinkingMode
        let display: ThinkingDisplay
        let lineLimit: Int
        let peeked: Bool?
    }
    public let id: ID
    public let answers: [ThinkingAttempt]
    public var mode: ThinkingMode { id.mode }
    public var display: ThinkingDisplay { id.display }
    public var lineLimit: Int { id.lineLimit }
    public var peeked: Bool? { id.peeked }

    public static func groups(_ answers: [ThinkingAttempt]) -> [Self] {
        var keys = [ID]()
        var groups = [ID: [ThinkingAttempt]]()
        for answer in answers {
            let draft = answer.draft
            let key = ID(mode: answer.mode, display: draft.recordedDisplay,
                         lineLimit: answer.mode == .recognition ? 1 : draft.lineLimit, peeked: draft.peeked)
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(answer)
        }
        return keys.map { Self(id: $0, answers: groups[$0] ?? []) }
    }

    public func grades(at index: Int) -> (sound: Int, graded: Int) {
        let grades = answers.compactMap { $0.checks[index]?.grade }
        return (grades.filter { $0 == .sound }.count, grades.count)
    }
}

public extension Practice {
    var thoughts: [ThinkingAttempt] { thinkingHistory ?? [] }

    // Draw from the prefix alone. Keep a mixture of routine turns, changes of
    // structure and immediate threats without announcing which kind is next.
    mutating func startThinking(mode: ThinkingMode, clock: ThinkingClock, games: [LibraryGame],
                                analyses: [String: GameAnalysis], now: Date = .now,
                                display: ThinkingDisplay = .board, lineLimit: Int = 3) {
        guard active?.current == nil, [3, 5].contains(lineLimit) else { return }
        let index = Dictionary(uniqueKeysWithValues: games.map { ($0.id, $0) })
        func key(_ exercise: Exercise) -> String? { exercise.practiceKey(in: index) }
        let held = Set(reviewList).union(familyHolds(at: now))
        let blocked = Set(held.compactMap(key))
        let seen = Set(attempts.compactMap { key($0.exercise) } + (mixedViews ?? []).compactMap { key($0.exercise) })
        var buckets = [[Exercise]](repeating: [], count: 8)
        for item in games where item.automaticPractice {
            let job = analyses[item.id]
            let boards = item.game.positions
            for row in TimeUse(item).discretionary where row.id >= 2 && (clock != .original || row.before != nil) {
                let ply = row.id
                let board = boards[ply]
                let exercise = Exercise.game(item.id, ply)
                guard !board.needsTables, job?.disputed(ply) != true, !mixedDisputed(exercise),
                      exercise.eligibleForStudy(in: index, analyses: analyses),
                      !blocked.contains(board.practiceKey) else { continue }
                let type: Int
                if job?.moment(at: ply)?.finding == .narrow { type = 0 }
                else if CenterChoice(board) != nil { type = 1 }
                else if board.inCheck || board.newlyAttacked(after: boards[ply - 1]) { type = 2 }
                else { type = 3 }
                buckets[type + (seen.contains(board.practiceKey) ? 4 : 0)].append(exercise)
            }
        }
        var picked = [Exercise](), keys = Set<String>(), sources = Set<String>()
        for i in buckets.indices { buckets[i].shuffle() }
        // One per game. Prefer unexposed positions even if a category is scarce.
        for start in [0, 4] {
            for _ in 0..<3 {
                for bucket in (start..<(start + 4)).shuffled() where picked.count < 3 {
                    while let exercise = buckets[bucket].popLast() {
                        guard let id = exercise.gameID, !sources.contains(id), let k = key(exercise),
                              !keys.contains(k), let game = index[id],
                              let decision = Decision(exercise, library: [game]),
                              (try? decision.replayLine().supportsEstimate) == true else { continue }
                        picked.append(exercise)
                        keys.insert(k)
                        sources.insert(id)
                        break
                    }
                }
            }
        }
        guard !picked.isEmpty else { return }
        let draft = mode == .calculation ? ThinkingDraft(display: display, lineLimit: lineLimit) : ThinkingDraft()
        active = PracticeSet(items: picked.shuffled(), minutes: 0,
                             thinking: ThinkingSet(mode: mode, clock: clock, draft: draft))
    }

    mutating func saveThinking(_ draft: ThinkingDraft, for exercise: Exercise, set id: UUID,
                               games: some GameLookup, commit: Bool, now: Date = .now) {
        guard confidencePrompt == nil, let set = active?.thinking, set.id == id, set.answer == nil, active?.current == exercise,
              let decision = Decision(exercise, library: games), draft.valid(decision, mode: set.mode, complete: commit),
              set.draft.peeked == draft.peeked || (set.draft.peeked != true && draft.peeked == true),
              set.draft.call == nil || (draft.call == set.draft.call && draft.callSeconds == set.draft.callSeconds),
              draft.seconds >= set.draft.seconds else { return }
        active?.thinking?.draft = draft
        guard commit, case let .game(game, ply) = exercise, let item = games.game(withID: game) else { return }
        if let move = draft.line.first, invite(currentObservation, move: move, action: .thinking,
            seconds: draft.seconds, due: nil, now: now) { return }
        let before = TimeUse(item).readings.first { $0.id == ply }?.before
        let answer = ThinkingAttempt(id: UUID(), set: id, mode: set.mode, clock: set.clock,
                                     budget: set.budget(before: before), exercise: exercise, submitted: now, draft: draft)
        sawDecision(exercise, session: id, now: now)
        if thinkingHistory == nil { thinkingHistory = [] }
        thinkingHistory?.append(answer)
        active?.thinking?.answer = answer.id
    }

    mutating func recordThinking(_ result: Assessment, at index: Int, id: UUID, games: some GameLookup) {
        guard let i = thinkingHistory?.lastIndex(where: { $0.id == id }), let attempt = thinkingHistory?[i],
              attempt.checks[index] == nil, let decision = Decision(attempt.exercise, library: games),
              attempt.accepts(result, at: index, decision: decision) else { return }
        thinkingHistory?[i].checks[index] = result
        if index == 0 { attachSoundness(result, answer: id, board: decision.position) }
    }

    internal func validThinking(in games: some GameLookup) -> Bool {
        guard Set(thoughts.map(\.id)).count == thoughts.count else { return false }
        return thoughts.allSatisfy { Self.validThought($0, in: games) } && validThinkingSession(in: games)
    }

    static func validThought(_ answer: ThinkingAttempt, in games: some GameLookup) -> Bool {
        guard case .game = answer.exercise, let decision = Decision(answer.exercise, library: games),
              answer.draft.ready(for: decision, mode: answer.mode) else { return false }
        return answer.checks.allSatisfy { answer.accepts($0.value, at: $0.key, decision: decision) }
    }

    func validThinkingSession(in games: some GameLookup) -> Bool {
        guard let session = active, let set = session.thinking else { return true }
        guard session.mixed == nil, session.puzzleSet == nil, session.pairs == nil, session.submitted == nil,
              session.run == nil, session.retry == nil, (0...session.items.count).contains(session.cursor),
              set.used >= 0, session.items.allSatisfy({
                  if case .game = $0 { return Decision($0, library: games) != nil }
                  return false
              }) else { return false }
        guard let exercise = session.current else { return set.answer == nil }
        guard let decision = Decision(exercise, library: games),
              set.draft.valid(decision, mode: set.mode, complete: set.answer != nil) else { return false }
        guard let id = set.answer else { return true }
        return thoughts.contains { $0.id == id && $0.set == set.id && $0.exercise == exercise &&
            $0.draft == set.draft && $0.mode == set.mode && $0.clock == set.clock }
    }
}

public extension Library {
    /// Only committed work can launch a check. Each ply gets a fresh root and
    /// the side making that move gets credit for any verified sound alternative.
    func checkThinking(_ id: UUID, using engine: LocalEngine) async throws {
        guard let answer = practice.thoughts.last(where: { $0.id == id }),
              case let .game(game, ply) = answer.exercise, let decision = Decision(answer.exercise, library: gamesByID),
              let token = answer.draft.line.first, let move = decision.position.parse(token) else { throw LabError.invalid }
        func current() throws {
            try Task.checkCancellation()
            guard !isDisputed(answer.exercise), !practice.mixedDisputed(answer.exercise),
                  practice.thoughts.contains(where: { $0.id == id }) else { throw CancellationError() }
        }
        func record(_ result: Assessment, _ index: Int) throws {
            try current()
            let items = gamesByID
            guard edit({ $0.recordThinking(result, at: index, id: id, games: items) }) else { throw SyncFailure.storage }
            guard practice.thoughts.last(where: { $0.id == id })?.checks[index] != nil else { throw LabError.invalid }
        }

        try current()
        let saved = decision.savedReview(in: analyses)
        let prior = analyses[game]?.moment(at: ply)
        if answer.checks[0] == nil, let match = decision.originalAnswer(move, in: analyses)
            ?? prior?.trainingMatch(move) ?? saved?.matchingSolution(move) {
            try record(match, 0)
        }
        let study = try await checkMoment(answer.exercise, using: engine)
        try current()
        if practice.thoughts.last(where: { $0.id == id })?.checks[0] == nil {
            if let match = study.trainingMatch(move) {
                try record(match, 0)
            } else {
                let checked = try await engine.checkReview(saved, decision: decision, move: move)
                try record(checked, 0)
            }
        }
        for index in answer.draft.line.indices.dropFirst() where answer.checks[index] == nil {
            try current()
            let result = try await engine.checkPrediction(decision, line: answer.draft.line, at: index)
            try record(result, index)
        }
    }
}
