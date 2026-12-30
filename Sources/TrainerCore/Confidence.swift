import Foundation

public extension TrainingMode {
    var confidenceKey: String { "confidence.v1.\(rawValue)" }
    var defaultRate: Int { 0 }

    var confidenceRate: Int { confidenceRate(in: .standard) }

    internal func confidenceRate(in defaults: UserDefaults) -> Int {
        return defaults.object(forKey: confidenceKey) == nil ? defaultRate : defaults.integer(forKey: confidenceKey)
    }
}

public struct ConfidencePrompt: Identifiable, Sendable {
    public static let probabilities = [10, 25, 50, 75, 90]
    public let id: UUID
    public let move: String
    public let exposed: Bool

    /// Replay only what the player entered. The puzzle's saved continuation
    /// and the game record must never supply a reply here.
    public func preview(from root: Position, draft: ThinkingDraft? = nil)
        -> (position: Position, side: BoardPerspective, highlight: Move?)? {
        switch draft?.display ?? .board {
        case .blind: return nil
        case .visualize: return (root, root.turn, nil)
        case .board:
            let line = draft?.line ?? [move]
            guard line.first == move, let last = root.replay(line)?.last else { return nil }
            return (last.position, root.turn, last.move)
        }
    }
}

struct Invitation: Codable, Sendable, Equatable {
    enum State: String, Codable, Sendable {
        case ineligible, disabled, outsideSample, selected, waiting, answered, skipped, exposed, abandoned
    }
    enum Action: Codable, Sendable, Equatable {
        case decision, puzzle([String]), thinking, lab
    }

    let rate: Int
    let draw: Int
    var state: State
    var action: Action?
    var asked: Date?
    var responded: Date?
    var probability: Int?
    var displayed: Date?
    var replyProbability: Int?
    var latency: Double? {
        guard let displayed, let responded, responded >= displayed else { return nil }
        return responded.timeIntervalSince(displayed)
    }

    init(eligible: Bool, rate: Int, draw: Int) {
        self.rate = min(100, max(0, rate))
        self.draw = draw
        state = !eligible ? .ineligible : self.rate == 0 ? .disabled : draw < self.rate ? .selected : .outsideSample
    }

    var valid: Bool {
        (0...100).contains(rate) && (0..<100).contains(draw) &&
        (replyProbability.map(ConfidencePrompt.probabilities.contains) ?? true) &&
        (state == .answered) == (probability != nil) &&
        (probability.map(ConfidencePrompt.probabilities.contains) ?? true) &&
        (state == .waiting) == (action != nil) &&
        (state == .answered || state == .skipped || state == .exposed) == (responded != nil) &&
        (state == .waiting || responded != nil || state == .abandoned) == (asked != nil)
    }
}

extension TrainingObservation {
    var pending: ConfidencePrompt? {
        guard invitation?.state == .waiting, let move, !has(.closed) else { return nil }
        return ConfidencePrompt(id: id, move: move, exposed: has(.solution) || has(.feedback) || has(.hint))
    }
}

extension Practice {
    public var confidencePrompt: ConfidencePrompt? { currentObservation.flatMap { measurements?.records[$0].pending } }
    public var labConfidencePrompt: ConfidencePrompt? { labObservation.flatMap { measurements?.records[$0].pending } }

    /// Call only after validating the exact move or complete line. Nothing that
    /// could disclose a solution or affect scheduling runs until release.
    mutating func invite(_ i: Int?, move: String, action: Invitation.Action,
                         seconds: Double?, due: Date?, now: Date) -> Bool {
        guard let i, let row = measurements?.records[i], row.move == nil,
              row.invitation?.state == .selected, !row.has(.hint), !row.has(.solution),
              !row.has(.feedback), !row.has(.recognized) else { return false }
        if case .thinking = action, let set = active?.thinking {
            measurements?.records[i].context = set.draft.context(mode: set.mode, clock: set.clock)
        }
        measurements?.records[i].move = move
        measurements?.records[i].due = due
        measurements?.records[i].activeSeconds = seconds
        measurements?.records[i].invitation?.action = action
        measurements?.records[i].invitation?.asked = now
        measurements?.records[i].invitation?.state = .waiting
        measurements?.mark(i, .committed, at: now)
        return true
    }

    mutating func release(_ i: Int, probability: Int?, games: some GameLookup, analyses: [String: GameAnalysis],
                          now: Date) -> Bool {
        guard let row = measurements?.records[i], let prompt = row.pending,
              let action = row.invitation?.action, let submitted = row.invitation?.asked,
              probability.map({ !prompt.exposed && ConfidencePrompt.probabilities.contains($0) }) ?? true
        else { return false }
        measurements?.records[i].invitation?.action = nil
        measurements?.records[i].invitation?.probability = probability
        measurements?.records[i].invitation?.responded = now
        measurements?.records[i].invitation?.state = prompt.exposed ? .exposed : probability == nil ? .skipped : .answered
        switch row.origin {
        case .lab:
            guard case .lab = action, i == labObservation, var run = lab.current,
                  run.ply == run.start, run.line.board.practiceKey == row.board,
                  let move = run.line.board.parse(prompt.move), run.play(move, now: submitted) else { return false }
            run.token = UUID()
            labRecord?.current = run
            return true
        case .exercise(let item):
            guard i == currentObservation, let decision = Decision(item, library: games),
                  decision.position.practiceKey == row.board, let move = decision.position.parse(prompt.move) else { return false }
            switch action {
            case .decision: return submit(move, library: games, analyses: analyses, now: submitted)
            case .puzzle(let line):
                guard plan(for: item, library: games, analyses: analyses)?.line == line else { return false }
                return playPuzzle(move, exercise: item, expectedPly: 0, seconds: row.activeSeconds ?? 0,
                                  library: games, analyses: analyses, now: submitted)
            case .thinking:
                guard let set = active?.thinking, set.draft.line.first == prompt.move else { return false }
                saveThinking(set.draft, for: item, set: set.id, games: games, commit: true, now: submitted)
                return active?.thinking?.answer != nil
            case .lab: return false
            }
        }
    }
}

public extension Library {
    func displayedConfidence(_ id: UUID, now: Date = .now) {
        guard let i = practice.measurements?.records.lastIndex(where: { $0.pending?.id == id }),
              practice.measurements?.records[i].invitation?.displayed == nil else { return }
        edit { $0.measurements?.records[i].invitation?.displayed = now }
    }

    /// Only after a failed response and explicit confirmation. A normal end
    /// request must preserve the pending move. Closing marks its invitation
    /// abandoned through the usual observation lifecycle.
    func endFailedConfidence(_ id: UUID, now: Date = .now) -> Bool {
        let ending = practice.labConfidencePrompt?.id == id
        guard ending || practice.confidencePrompt?.id == id else { return false }
        if ending, !practice.dailyOwnsLab, let run = lab.current { return leaveLab(run.token, end: true, now: now) }
        if practice.daily != nil {
            return edit { $0.closeDailyTurn(completed: false, finish: true, now: now) }
        }
        return edit { $0.finish() }
    }

    @discardableResult
    func respondToConfidence(_ id: UUID, probability: Int?, reply: Int? = nil, now: Date = .now) -> Bool {
        let i: Int?
        if practice.labConfidencePrompt?.id == id {
            guard let run = lab.current, validForLab(run.seed) else { return false }
            i = practice.labObservation
        } else {
            guard practice.confidencePrompt?.id == id, let item = practice.active?.current,
                  !isDisputed(item), !practice.mixedDisputed(item), !practice.pairDisputed(item) else { return false }
            i = practice.currentObservation
        }
        var next = practice
        guard let i, next.release(i, probability: probability, games: gamesByID, analyses: analyses, now: now) else { return false }
        if let reply {
            guard probability != nil, ConfidencePrompt.probabilities.contains(reply),
                  practice.confidencePrompt?.id == id, let set = practice.active?.thinking,
                  set.mode == .calculation, set.draft.line.count > 1 else { return false }
            next.measurements?.records[i].invitation?.replyProbability = reply
        }
        return edit { $0 = next }
    }
}
