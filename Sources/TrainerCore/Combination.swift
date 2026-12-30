import Foundation

/// A legal prefix supported by both saved searches. Do not quiz the player on
/// arbitrary positional moves at the tail of a principal variation.
public struct PuzzlePlan: Sendable {
    public let line: [String]
    public let difficulty: String
    public let explanation: String

    static func agreedLine(_ best: [String], _ earlier: [String]) -> [String] {
        zip(best, earlier).prefix(11).prefix { $0 == $1 }.map(\.0)
    }

    public init?(root: Position, solution: Assessment) {
        self.init(root: root, solution: solution, extraTurns: 0)
    }

    init?(root: Position, solution: Assessment, extraTurns: Int) {
        guard let witness = solution.standalonePuzzleWitness,
              solution.best == witness.discovery, solution.bestLine.first == solution.best else { return nil }
        self.init(root: root, best: solution.bestLine, earlier: witness.best, original: solution.playedLine, extraTurns: extraTurns)
    }

    init?(root: Position, best: [String], earlier: [String], original: [String] = [], extraTurns: Int = 0) {
        let agreed = Self.agreedLine(best, earlier)
        guard let steps = root.replay(agreed), !steps.isEmpty else { return nil }
        let base = root.balance(for: root.turn)
        var last = 0
        // Checkmate is conclusive. Otherwise stop on a tactical action, before
        // quiet maneuvering. Don't stop halfway through a forced recapture.
        let mate = steps.last?.san.hasSuffix("#") == true && steps.count % 2 == 1
        for i in stride(from: 0, to: steps.count, by: 2) {
            let step = steps[i]
            if step.san.hasSuffix("#") { last = i; break }
            if i > 0 {
                let prior = steps[i - 1]
                let forcing = prior.position.inCheck || prior.san.contains("x") ||
                    step.san.contains("x") || step.move.promotion != nil || step.position.inCheck
                if !forcing && !mate { break }
                let recaptured = [best, earlier].contains { moves in
                    guard moves.indices.contains(i + 1), let reply = step.position.parse(moves[i + 1]) else {
                        return step.position.legalMoves.contains { $0.to == step.move.to }
                    }
                    return step.position.san(reply).contains("x")
                }
                if !recaptured && !step.position.inCheck &&
                    (step.san.contains("x") || step.move.promotion != nil || prior.position.inCheck) {
                    last = i
                }
            }
        }
        // Quiet follow-ups require independent evidence beyond the original tactical cutoff.
        guard (0...5).contains(extraTurns), last + extraTurns * 2 < steps.count else { return nil }
        last += extraTurns * 2
        line = Array(agreed.prefix(last + 1))
        var complexity = last / 2
        var facts = [String]()
        for i in stride(from: 0, through: last, by: 2) {
            let before = i == 0 ? root : steps[i - 1].position
            let step = steps[i]
            let choices = before.legalMoves
            if choices.count > 25 { complexity += 1 }
            if choices.count == 1 { complexity -= 1 }
            if step.san.hasSuffix("#") {
                facts.append("\(step.san) ends the line in checkmate.")
            } else if step.position.inCheck {
                if step.position.legalMoves.count == 1, i + 1 <= last {
                    facts.append("\(step.san) leaves only \(steps[i + 1].san).")
                } else {
                    facts.append("\(step.san) gives check, forcing a response.")
                }
                complexity += 1
            } else if before.inCheck {
                facts.append("\(step.san) gets out of check.")
            } else if step.san.contains("x") {
                facts.append("\(step.san) takes \(Self.target(before, step.move)) on \(squareName(step.move.to)).")
            } else if step.move.promotion != nil {
                facts.append("\(step.san) promotes the pawn.")
            }
        }
        difficulty = complexity < 2 ? "Short" : (complexity < 5 ? "Intermediate" : "Challenging")
        let gain = steps[last].position.balance(for: root.turn) - base
        if gain > 0 && !steps[last].san.hasSuffix("#") {
            facts.append("At this point your material balance is up \(gain) \(gain == 1 ? "point" : "points").")
        }
        if let played = root.replay(Array(original.prefix(2))), played.count == 2 {
            let reply = played[1]
            let effect = reply.san.hasSuffix("#") ? " delivers mate" : reply.position.inCheck ? " gives check" :
                reply.san.contains("x") ? " takes your \(Self.target(played[0].position, reply.move, article: false))" : " is Stockfish’s reply"
            facts.append("After the original \(played[0].san), \(reply.san)\(effect).")
        }
        explanation = facts.isEmpty ? "Both searches preferred \(steps[0].san). Compare the replies in the two saved lines." : facts.joined(separator: " ")
    }

    private static func target(_ position: Position, _ move: Move, article: Bool = true) -> String {
        let names = ["q": "queen", "r": "rook", "b": "bishop", "n": "knight"]
        return (article ? "the " : "") + (names[position.pieces[move.to].lowercased()] ?? "pawn")
    }
}

/// A completed pair of moves is checkpointed together. An alternative stays
/// pending until the exact engine request finishes or the player defers it.
public struct PuzzleRun: Codable, Equatable, Sendable {
    public let line: [String]
    public internal(set) var ply = 0
    public internal(set) var seconds = 0.0
    public internal(set) var pending: String?
    public internal(set) var requestID: UUID?
    public var prefix: [String] { Array(line.prefix(max(0, ply))) }

    public init(plan: PuzzlePlan) { line = plan.line }

    init(line: [String], ply: Int = 0) {
        self.line = line
        self.ply = ply
    }

    /// Call only on a legal move from this run's board. Returns true on the last matching move.
    mutating func accept(_ move: Move) -> Bool {
        if move.uci != line[ply] {
            pending = move.uci
            requestID = UUID()
        } else if ply + 1 < line.count {
            ply += 2
        } else {
            return true
        }
        return false
    }

    /// Validate the check at this turn before prefixing earlier moves. Only
    /// mixed practice allows a new comparison to prefer a third move.
    func validates(_ check: Assessment, on board: Position, mixed: Bool = false) -> Bool {
        guard let pending, line.indices.contains(ply), check.playedLine.first == pending, check.bestLine.first == check.best,
              check.stable == (check.grade != nil), mixed || check.best == pending || check.best == line[ply],
              let move = board.parse(pending) else { return false }
        return Decision.validate(check, on: board, for: move)
    }

    public func position(from root: Position) -> Position? {
        guard ply >= 0, ply.isMultiple(of: 2), line.indices.contains(ply),
              line.count <= 11, !line.count.isMultiple(of: 2), (0...518400).contains(seconds),
              (pending == nil) == (requestID == nil), let frames = root.replay(line) else { return nil }
        let position = ply == 0 ? root : frames[ply - 1].position
        if let pending, pending == line[ply] || !position.legalMoves.contains(where: { $0.uci == pending }) { return nil }
        return position
    }
}

public struct PuzzleResult: Sendable, Codable, Equatable {
    public let run: PuzzleRun
    public let difficulty: String
    public let explanation: String
    public let theme: String
    public let retry: Bool
    public var moves: [String] { run.prefix + [run.pending ?? run.line[run.ply]] }

    init(run: PuzzleRun, plan: PuzzlePlan, root: Position, retry: Bool) {
        self.run = run
        self.retry = retry
        difficulty = plan.difficulty
        explanation = plan.explanation
        let board = run.position(from: root) ?? root
        let expected = board.parse(run.line[run.ply])
        let san = expected.map(board.san) ?? ""
        if san.hasSuffix("#") { theme = "Checkmates" }
        else if board.inCheck { theme = "Check evasions" }
        else if san.contains("x") { theme = "Captures" }
        else if san.hasSuffix("+") { theme = "Checks" }
        else { theme = "Quiet moves" }
    }

    /// Translate an engine check at a later decision back to a legal line
    /// from the original board, keeping the grade for the whole puzzle.
    func assessment(_ check: Assessment?, root: Position) -> Assessment? {
        guard let position = run.position(from: root), let first = run.line.first else { return nil }
        if run.pending != nil {
            guard let check, run.validates(check, on: position) else { return nil }
            let verdict = check.grade == .sound ? "Good alternative" :
                check.grade == .miss ? "Missed on move \(run.ply / 2 + 1)" : "Ungraded"
            // The checker can prefer the submitted move. It grades that answer
            // without replacing the solution established when the puzzle was made.
            return Assessment(best: first, bestLine: run.line, playedLine: run.prefix + check.playedLine,
                              verdict: verdict, detail: check.detail, stable: check.stable, grade: check.grade,
                              replyLine: check.replyLine.map { run.prefix + $0 },
                              exactReview: check.exactReview, firstMove: run.ply == 0 ? check.firstMove : nil,
                              puzzleFeedback: check.puzzleFeedback, puzzleEngine: check.puzzleEngine)
        }
        guard run.ply + 1 == run.line.count, check == nil else { return nil }
        return Assessment(best: first, bestLine: run.line, playedLine: run.line,
                          verdict: run.ply == 0 ? "Best move" : "Combination solved",
                          detail: "You found the saved Stockfish solution.", stable: true, grade: .sound)
    }
}

public struct PuzzleStats {
    public let solved: Int
    public let missed: Int
    public let ungraded: Int
    public let averageSeconds: Int?
    public let recurring: [String]
    public var accuracy: Int? {
        solved + missed > 0 ? Int((100 * Double(solved) / Double(solved + missed)).rounded()) : nil
    }

    public init(_ attempts: [Attempt], set: UUID? = nil) {
        let rows = attempts.filter {
            if let set { return $0.puzzleSet == set }
            return $0.puzzleSet != nil && $0.puzzle?.retry != true
        }
        solved = rows.filter { $0.score == .sound }.count
        let misses = rows.filter { $0.score == .miss }
        missed = misses.count
        ungraded = rows.count - solved - missed
        let times = rows.compactMap { $0.puzzle?.run.seconds }
        averageSeconds = times.isEmpty ? nil : Int(min(86400, times.reduce(0,+) / Double(times.count)).rounded())
        recurring = Dictionary(grouping: misses.compactMap { $0.puzzle?.theme }, by: { $0 })
            .filter { $0.value.count >= 2 }
            .map { "\($0.key) · \($0.value.count)" }.sorted()
    }
}
