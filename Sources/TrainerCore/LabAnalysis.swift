import Foundation

// The goal of a play-out is different from winning a move-quality comparison.
// Preserve the distributions: an equal expected score need not imply a likely draw.
extension SearchLine {
    var estimate: LabOutcome? {
        if let mate { return mate > 0 ? .win : .loss }
        guard let cp = centipawns else { return nil }
        if wins >= 950 && cp >= 200 { return .win }
        if losses >= 950 && cp <= -200 { return .loss }
        if draws >= 970 && abs(cp) <= 30 { return .draw }
        return nil
    }

    func checked(in board: Position) throws -> Self {
        guard moves.count <= 256, board.replay(moves) != nil else { throw EngineProbe.Failure.invalidResponse }
        return self
    }
}

struct LabEstimate: Codable, Sendable, Equatable {
    let budgets: [Int]
    let best: [SearchLine]
    let played: [SearchLine]
    let identity: String

    static func consensus(_ lines: [SearchLine]) -> LabOutcome? {
        guard lines.count == 2, let first = lines.first, let last = lines.last,
              let goal = first.estimate, last.estimate == goal,
              abs(first.wins - last.wins) <= 50, abs(first.losses - last.losses) <= 50 else { return nil }
        return goal
    }

    var before: LabOutcome? {
        guard best.first?.root == best.last?.root else { return nil }
        return Self.consensus(best)
    }
    var after: LabOutcome? { Self.consensus(played) }
}

extension EngineAnalysis {
    static func forecast(_ executable: URL, line: LabLine, actual: Move?,
                         worker: EngineWorker, reuse: LabEstimate? = nil) async throws -> LabEstimate {
        guard let first = line.board.legalMoves.first, actual.map(line.board.legalMoves.contains) ?? true else {
            throw EngineProbe.Failure.invalidRequest
        }
        let key = try request(executable, line.boards[0].fen, line.moves.map(\.uci), actual?.uci ?? first.uci)
        let identity = "Lab1/\(key.size ?? 0)/\(key.inode ?? 0)/\(key.modified?.timeIntervalSince1970 ?? 0)/1/16"
        // Reuse only from this attempt's identical prefix with the same grader.
        if let reuse, reuse.identity == identity, reuse.best.allSatisfy({ !$0.moves.isEmpty }),
           reuse.before != nil, let leader = reuse.best.last, actual == nil || actual?.uci == leader.root {
            for candidate in reuse.best { _ = try candidate.checked(in: line.board) }
            return LabEstimate(budgets: reuse.budgets, best: reuse.best,
                               played: actual == nil ? [] : reuse.best, identity: identity)
        }
        return try await worker.run(key, timeout: .seconds(60), profile: .init(.standard)) { session in
            var estimate: LabEstimate?
            for budgets in [[200_000,600_000], [600_000,1_200_000]] {
                try Task.checkCancellation()
                var best = [SearchLine](), played = [SearchLine]()
                // Freeze the candidate set before comparing the submitted move. Both
                // candidates then get matching restricted searches at both budgets.
                var roots = [String]()
                for budget in [budgets[0] / 4, budgets[0]] {
                    let candidate = try await session.search(key.position, nodes: budget).checked(in: line.board)
                    if !roots.contains(candidate.root) { roots.append(candidate.root) }
                }
                let candidates = Set(roots)
                if let actual, !roots.contains(actual.uci) { roots.append(actual.uci) }
                for budget in budgets {
                    var top: SearchLine?
                    for root in roots {
                        let result = try await session.search(key.position, nodes: budget, only: root).checked(in: line.board)
                        if result.root == actual?.uci { played.append(result) }
                        if candidates.contains(root), top.map({ result.preferred(to: $0) }) ?? true { top = result }
                    }
                    guard let top else { throw EngineProbe.Failure.invalidResponse }
                    best.append(top)
                }
                let trial = LabEstimate(budgets: budgets, best: best, played: played, identity: identity)
                if trial.before != nil && (actual == nil || trial.after != nil) { return trial }
                estimate = trial
            }
            guard let estimate else { throw EngineProbe.Failure.invalidResponse }
            return estimate
        }
    }

    static func strongReply(_ executable: URL, line: LabLine, maximum: Bool, avoiding: Set<String>, worker: EngineWorker) async throws -> Move {
        guard let first = line.board.legalMoves.first else { throw EngineProbe.Failure.invalidRequest }
        let key = try request(executable, line.boards[0].fen, line.moves.map(\.uci), first.uci)
        return try await worker.run(key, timeout: .seconds(30), profile: .init(.standard)) { session in
            if session.options.contains("Skill Level") { try await session.send("setoption name Skill Level value 20") }
            let budget = maximum ? 800_000 : 140_000
            let leader = try await session.search(key.position, nodes: budget).checked(in: line.board)
            guard let best = line.board.parse(leader.root) else { throw EngineProbe.Failure.invalidResponse }
            let others = line.board.legalMoves.filter { $0 != best }.map(\.uci)
            guard !maximum, !others.isEmpty, leader.mate == nil, let cp = leader.centipawns else { return best }
            let runner = try await session.search(key.position, nodes: budget, among: others).checked(in: line.board)
            guard others.contains(runner.root), let alternative = line.board.parse(runner.root) else {
                throw EngineProbe.Failure.invalidResponse
            }
            if let otherCP = runner.centipawns, abs(cp - otherCP) <= 22,
               leader.estimate != nil, leader.estimate == runner.estimate, abs(leader.expected - runner.expected) <= 50 {
                if avoiding.contains(best.uci) != avoiding.contains(alternative.uci) {
                    return avoiding.contains(best.uci) ? alternative : best
                }
                return Bool.random() ? alternative : best
            }
            return best
        }
    }
}

extension LabLine {
    // Repetition and imminent claims make an engine-only comparison unsafe.
    var supportsEstimate: Bool {
        guard ended == nil, clock < 99, clock <= moves.count else { return false }
        let recent = boards.suffix(clock + 1)
        return Set(recent.map(\.referenceKey)).count == recent.count
    }
}

public struct LabCheck: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    let ply: Int
    let submitted: Date
}

extension LabRun {
    public var waiting: LabCheck? { checks?.first }
    public var estimated: Bool {
        seed.evidence != EndgameTables.catalog || decisions.contains { $0.estimate != nil }
    }
}

extension LabBook {
    mutating func record(_ verdict: LabDecision, in run: inout LabRun) {
        let assisted = run.hints?.contains { $0.ply <= verdict.ply } == true
        if run.selection != .retry, !assisted, let kept = verdict.kept(run.seed.goal),
           (run.firstMiss == nil && !kept) || (run.selection == .due && verdict.ply == run.start) {
            var seed = run.exercise(at: verdict.ply)
            seed.estimate = verdict.estimate
            schedule(seed, success: kept, at: verdict.submitted, in: run)
        }
        run.decisions.append(verdict)
    }
}

public extension Library {
    // Save the grade before releasing the opponent. Old libraries may have several queued checks.
    @discardableResult
    func finishLabCheck(_ verdict: LabDecision, id: UUID) -> Bool {
        var book = lab
        guard !Task.isCancelled, var run = book.current, let waiting = run.waiting, waiting.id == id,
              waiting.ply == verdict.ply, waiting.submitted == verdict.submitted, validForLab(run.seed) else { return false }
        book.record(verdict, in: &run)
        run.checks?.removeFirst()
        run.finishDecision(verdict, now: .now)
        run.token = UUID()
        book.current = run
        return edit { $0.labRecord = book }
    }
}

extension LocalEngine {
    public func labSeed(_ line: LabLine, source: LabSource) async throws -> LabExercise {
        if line.board.needsTables {
            guard line.board.smallEnding else { throw LabError.unavailable }
            do { return try await EndgameTables.shared.exercise(line, source: source) }
            catch EndgameTables.Failure.unavailable { throw LabError.unavailable }
        }
        guard line.supportsEstimate else { throw LabError.noGoal }
        let estimate = try await estimateLab(line, actual: nil)
        guard let goal = estimate.before, goal != .loss else { throw LabError.noGoal }
        return LabExercise(source: source, line: line, goal: goal, evidence: estimate.identity, estimate: estimate)
    }

    public func labHint(_ run: LabRun) async throws -> Move {
        if run.line.board.needsTables { return try await EndgameTables.shared.hint(run) }
        guard run.line.supportsEstimate else { throw LabError.unavailable }
        let estimate = try await estimateLab(run.line, actual: nil, reuse: run.ply == run.start ? run.seed.estimate : nil)
        guard let before = estimate.before, before.preserves(run.seed.goal), let best = estimate.best.last,
              let move = run.line.board.parse(best.root) else { throw LabError.unavailable }
        return move
    }

    public func checkLab(_ run: LabRun) async throws -> LabDecision {
        let index = run.waiting?.ply ?? run.ply
        guard let date = run.waiting?.submitted ?? run.submitted else { throw LabError.invalid }
        let line = run.line.prefix(index)
        let move: Move
        if run.line.moves.indices.contains(index) { move = run.line.moves[index] }
        else if let pending = run.pending, let legal = line.board.parse(pending) { move = legal }
        else { throw LabError.invalid }
        return try await assessLabMove(line, move: move, date: date, reuse: index == run.start ? run.seed.estimate : nil,
                                       coach: run.preferences.mode == .coach)
    }

    public func customEndgameDecision(in played: LabLine, mode: LabMode) async throws -> LabDecision? {
        guard let move = played.moves.last, played.boards[played.moves.count - 1].labEnding,
              played.ended == nil || mode == .coach else { return nil }
        let line = played.prefix(played.moves.count - 1)
        guard line.clock <= line.moves.count else { return nil }
        do {
            return try await assessLabMove(line, move: move, date: .now, reuse: nil, coach: mode == .coach)
        } catch LabError.unavailable {
            // Free play remains available without installed tables or with unsupported rights.
            return nil
        }
    }

    private func assessLabMove(_ line: LabLine, move: Move, date: Date, reuse: LabEstimate?,
                               coach: Bool) async throws -> LabDecision {
        let index = line.moves.count
        if line.board.needsTables {
            return try await EndgameTables.shared.decision(in: line, move: move, submitted: date, coach: coach)
        }
        var child = line
        child.append(move)
        guard line.supportsEstimate else {
            return LabDecision(ply: index, submitted: date, before: nil, after: nil, best: nil,
                               reply: nil, evidence: "History unresolved")
        }
        let result = try await estimateLab(line, actual: move, reuse: reuse)
        var before = result.before
        var after = child.supportsEstimate ? result.after : nil
        var reply = result.played.last?.moves.dropFirst().first
        if let terminal = child.ended { after = terminal.opposite; reply = nil }
        else if child.board.needsTables {
            let exact = try await EndgameTables.shared.choices(child)
            after = exact.before?.opposite
            if result.after != after { before = nil }
            reply = exact.best?.uci
        }
        if let old = before, let new = after, new.rank > old.rank { before = nil }
        let best = result.best.last?.root
        if best == move.uci && before != after { before = nil }
        return LabDecision(ply: index, submitted: date, before: before, after: after,
                           best: best, reply: reply, evidence: result.identity, estimate: result)
    }
}
