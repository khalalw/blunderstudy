import Foundation

public enum LabMode: String, Codable, CaseIterable, Sendable { case play = "Play", coach = "Coach" }
public enum LabDifficulty: String, Codable, CaseIterable, Sendable {
    case practice = "Practice", challenging = "Challenging", maximum = "Maximum"
}

public struct LabSettings: Codable, Sendable, Equatable {
    public let mode: LabMode
    public let difficulty: LabDifficulty
    public let skill: Int
    public init(mode: LabMode = .play, difficulty: LabDifficulty = .challenging, skill: Int = 6) {
        self.mode = mode
        self.difficulty = difficulty
        self.skill = max(0, min(19, skill))
    }
}

public struct LabHint: Codable, Sendable, Equatable {
    public let ply: Int
    public let at: Date
    public let square: Int
}

public enum CoachStop: String, Codable, Sendable { case slip, checkpoint }

extension LabRun {
    public var stoppedOnMiss: Bool { endedOnMiss == true }
    public var reviewPly: Int {
        if let miss = firstMiss { return miss.ply + 1 }
        return retryPly ?? ply
    }
    public var finishTitle: String {
        if stoppedOnMiss { return seed.goal == .win ? "Win slipped away" : "Draw lost" }
        return result?.rawValue ?? (lessonCompleted ? "Lesson complete" : "Incomplete")
    }
    public var incomplete: Bool { finished != nil && result == nil && !lessonCompleted && !stoppedOnMiss }
    public var reachedGoal: Bool { result?.preserves(seed.goal) == true }
    public var recovered: Bool { reachedGoal && firstMiss != nil }
    public var uncertain: Bool { decisions.contains { $0.before == nil || $0.after == nil } }
    public var countedResult: Bool {
        (result != nil || stoppedOnMiss) && !assisted && !uncertain && selection != .retry
    }

    public var preferences: LabSettings { settings ?? LabSettings() }
    public var assisted: Bool { hints?.isEmpty == false }
    public var hintSquare: Int? { hints?.last.flatMap { $0.ply == ply ? $0.square : nil } }
    public var retryPly: Int? {
        [firstMiss?.ply, hints?.first?.ply].compactMap { $0 }.min()
    }
    public var showCorrection: Bool { stop == .slip || (finished != nil && firstMiss != nil) }
    public var lessonCompleted: Bool { lessonAt != nil }

    mutating func finishDecision(_ verdict: LabDecision, now: Date) {
        // Never truncate a saved line if an older queued check arrives several moves later.
        guard finished == nil, ply == verdict.ply + 1, let kept = verdict.kept(seed.goal) else { return }
        if !kept {
            endedOnMiss = true
            finished = now
            return
        }
        guard preferences.mode == .coach else { return }
        stop = .checkpoint
    }

    // Discuss each checked move, but reserve early completion for an exact transition.
    public var canFinishLesson: Bool {
        guard stop == .checkpoint, let last = decisions.last, last.ply == ply - 1, last.exact,
              last.kept(seed.goal) == true else { return false }
        let before = line.boards[last.ply]
        let simplified = before.pieces.filter { $0 != " " }.count > line.board.pieces.filter { $0 != " " }.count
        return line.moves[last.ply].promotion != nil || (simplified && line.board.smallEnding)
    }

    public func consequence(_ decision: LabDecision) -> String {
        let at = decision.ply
        let board = line.boards[at + 1]
        if board.legalMoves.isEmpty { return board.inCheck ? "That move delivers checkmate." : "No legal move remains. Stalemate draws the game." }
        if board.deadMaterial { return "Neither side can deliver mate after the exchange." }
        if let text = decision.reply, let reply = board.parse(text) {
            let response = board.san(reply)
            if decision.after == .loss { return "\(response) gives your opponent a winning continuation." }
            return "Your opponent can hold with \(response)."
        }
        return decision.after == .loss ? "Your opponent can now win." : "The defense now holds."
    }
}

extension EndgameTables {
    public func hint(_ run: LabRun) throws -> Move {
        let options = try choices(run.line)
        guard run.canMove, let before = options.before, before.preserves(run.seed.goal),
              let best = options.best, options.results[best]?.preserves(run.seed.goal) == true else {
            throw LabError.unavailable
        }
        return best
    }
}

public extension Library {
    @discardableResult
    func revealLabHint(_ move: Move, token: UUID, now: Date = .now, context: TrainingContext? = nil) -> Bool {
        mutateLab(token, context: context) { book, run in
            guard practice.labConfidencePrompt == nil, run.canMove, run.waiting == nil, run.hintSquare == nil, run.line.board.legalMoves.contains(move),
                  validForLab(run.seed) else { return false }
            if run.selection != .retry, run.retryPly == nil {
                book.schedule(run.exercise(at: run.ply), success: false, at: now, in: run)
            }
            run.hints = (run.hints ?? []) + [LabHint(ply: run.ply, at: now, square: move.from)]
            return true
        }
    }

    func continueLab(_ token: UUID, finishLesson: Bool = false, now: Date = .now) {
        mutateLab(token) { _, run in
            guard let stop = run.stop else { return false }
            if finishLesson {
                guard stop == .checkpoint, run.canFinishLesson else { return false }
                run.lessonAt = now
                run.finished = now
            }
            run.stop = nil
            return true
        }
    }
}
