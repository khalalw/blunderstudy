import Foundation

/// A practice board attached to an already committed miss. Even a perfect
/// continuation can only change this board, never the original result.
public struct ImmediateRetry: Codable, Sendable, Equatable {
    public enum Outcome: String, Codable, Sendable { case matched, alternative, missed, unclear }
    public private(set) var run: PuzzleRun
    public private(set) var showingHint: Bool
    public private(set) var outcome: Outcome?
    public private(set) var puzzleFeedback: PuzzleFeedback?
    /// Keep the latest branch across pause and resume, separate from the scored attempt.
    public private(set) var missedMove: String?
    public private(set) var turnCheck: Assessment?
    private(set) var awaitingRetryInput: Bool?

    public func hintSquare(from root: Position) -> Int? {
        guard showingHint, outcome == nil, run.pending == nil,
              let board = run.position(from: root) else { return nil }
        return board.parse(run.line[run.ply])?.from
    }
}

extension Attempt {
    var retryStart: PuzzleRun? {
        guard score == .miss || (pair?.guided == true && hint != nil) else { return nil }
        if let run = puzzle?.run { return PuzzleRun(line: run.line, ply: run.ply) }
        // A later mixed proof may have chosen the very move the saved game searches refute.
        let prepared = mixed?.proof.best
        guard let move = hint ?? (prepared == uci ? nil : prepared) ?? assessment?.best else { return nil }
        return PuzzleRun(line: [move])
    }

    fileprivate func savedRetry(_ move: Move, run: PuzzleRun, decision: Decision) -> Assessment? {
        guard run.pending == move.uci else { return nil }
        // The original check is stored from the puzzle root. Only reuse its
        // feedback for the exact deviation, including every preceding reply.
        guard hint == nil, let assessment, assessment.stable, assessment.grade == .miss,
              let start = retryStart, start.line == run.line, start.ply == run.ply,
              puzzle == nil || assessment.bestLine == run.line,
              moves == run.prefix + [move.uci], assessment.playedLine.starts(with: moves),
              let uci, let first = decision.position.parse(uci), decision.validate(assessment, for: first)
        else {
            return savedAlternative(move, at: run.ply)
        }
        return assessment
    }

    fileprivate func savedAlternative(_ move: Move, at ply: Int) -> Assessment? {
        guard ply == 0 else { return nil }
        return mixed?.proof.trainingMatch(move) ?? pair?.line(for: exercise).alternatives?.trainingMatch(move)
    }
}

extension ImmediateRetry {
    /// Keep the played position visible until takeback. A terminal outcome
    /// prevents a resumed session from issuing another check.
    static func holdingMiss(_ answer: Attempt, root: Position) -> Self? {
        guard answer.puzzle != nil || answer.mixed != nil, var run = answer.retryStart,
              let played = answer.moves.last, let board = run.position(from: root),
              let missed = board.parse(played), missed.uci != run.line[run.ply] else { return nil }
        _ = run.accept(missed)
        return Self(run: run, showingHint: false, outcome: .missed, puzzleFeedback: answer.assessment?.puzzleFeedback)
    }

    static func takeback(for answer: Attempt, from previous: Self?, root: Position, automatic: Bool) -> Self? {
        guard var run = answer.retryStart else { return nil }
        var missed = answer.hint == nil ? answer.moves.last : nil
        var turnCheck: Assessment?
        if let previous, previous.outcome == .missed {
            run = PuzzleRun(line: run.line, ply: previous.run.ply)
            missed = previous.run.pending
            turnCheck = previous.turnCheck
        }
        guard run.position(from: root) != nil else { return nil }
        return Self(run: run, showingHint: false, missedMove: missed, turnCheck: turnCheck,
                    awaitingRetryInput: automatic ? true : nil)
    }

    mutating func showHint() {
        guard run.pending == nil, outcome == nil else { return }
        showingHint = true
    }

    /// An instant retry grade never passes through the engine callback. Look up
    /// the actual retry move again after takeback, even on a resumed board.
    func savedAnalysis(for answer: Attempt, decision: Decision, analyses: [String: GameAnalysis]) -> Assessment? {
        guard answer.exercise == decision.exercise, run.ply == 0, let missedMove,
              let move = decision.position.parse(missedMove) else { return nil }
        if let saved = answer.savedAlternative(move, at: run.ply) { return saved }
        // The practice grade for the game move can omit the original search lines.
        guard move == decision.example, let saved = decision.savedReview(in: analyses),
              saved.best == run.line.first, saved.grade == .miss, saved.trainingGrade == .miss else { return nil }
        return saved
    }

    mutating func play(_ move: Move, expectedPly: Int, answer: Attempt, decision: Decision) -> Bool {
        guard outcome == nil, run.pending == nil, run.ply == expectedPly,
              let board = run.position(from: decision.position), board.legalMoves.contains(move) else { return false }
        awaitingRetryInput = nil
        missedMove = nil
        turnCheck = nil
        showingHint = false
        if run.accept(move) {
            outcome = .matched
        } else if let result = answer.savedRetry(move, run: run, decision: decision) {
            outcome = result.grade == .sound ? .alternative : .missed
            puzzleFeedback = result.puzzleFeedback
        }
        return true
    }

    func mateCheck(_ move: Move, answer: Attempt, decision: Decision, analyses: [String: GameAnalysis]) -> Assessment? {
        guard outcome == nil else { return nil }
        let verified = answer.pair?.line(for: answer.exercise).proof.accepted
            ?? answer.mixed.map { $0.proof.uniqueness != nil && $0.proof.best == run.line.first }
            ?? decision.verifiedPuzzle(run, in: analyses)
        return decision.mateAssessment(move, run: run, verified: verified)
    }

    mutating func resolve(_ id: UUID, check: Assessment, root: Position, mixed: Bool) -> Bool {
        guard outcome == nil, run.requestID == id, let board = run.position(from: root),
              run.validates(check, on: board, mixed: mixed) else { return false }
        switch check.grade {
        case .sound: outcome = .alternative
        case .miss:
            outcome = .missed
            turnCheck = check
        case nil: outcome = .unclear
        }
        puzzleFeedback = check.puzzleFeedback
        return true
    }
}
