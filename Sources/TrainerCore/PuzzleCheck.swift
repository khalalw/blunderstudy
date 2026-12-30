import Foundation

/// A game miss supplies a candidate line, never evidence of a unique answer.
/// Keep this separate from the historical game evaluation and its move badge.
enum PuzzleCheck: Codable, Sendable, Equatable {
    enum Step: Codable, Sendable, Equatable {
        case forced
        case table(String)
        case engine(gap: Int, runner: [String])

        func valid(at board: Position, solution: String) -> Bool {
            switch self {
            case .forced:
                return board.legalMoves.count == 1
            case .table(let catalog):
                return board.needsTables && catalog == EndgameTables.catalog
            case let .engine(gap, runner):
                guard !board.needsTables, (201...2000).contains(gap), let other = runner.first,
                      other != solution else { return false }
                return board.replay(runner) != nil
            }
        }
    }
    case withheld
    case unique([Step])

    var accepted: Bool {
        if case .unique = self { return true }
        return false
    }

    func valid(at root: Position, solution: Assessment) -> Bool {
        guard let plan = PuzzlePlan(root: root, solution: solution) else { return false }
        return valid(at: root, plan: plan)
    }

    func valid(at root: Position, plan: PuzzlePlan) -> Bool {
        guard let frames = root.replay(plan.line) else { return false }
        guard case let .unique(steps) = self else { return true }
        guard steps.count == (plan.line.count + 1) / 2 else { return false }
        for (i, proof) in steps.enumerated() {
            let board = i == 0 ? root : frames[2 * i - 1].position
            guard proof.valid(at: board, solution: plan.line[i * 2]) else { return false }
        }
        return true
    }

    static func verify(_ prefix: LabLine, plan: PuzzlePlan, executable: URL,
                       worker: EngineWorker, allowFirstTurnOnly: Bool = false) async throws -> Self {
        guard let frames = prefix.board.replay(plan.line) else { throw LabError.invalid }
        var line = prefix
        var steps = [Step]()
        // Paired training can stop at an independently proven first choice.
        // A personal puzzle must still prove every player turn in the plan.
        func ambiguousTurn() -> Self {
            guard allowFirstTurnOnly, let first = steps.first else { return .withheld }
            return .unique([first])
        }
        for (ply, frame) in frames.enumerated() {
            try Task.checkCancellation()
            guard line.ended == nil, !line.claimable, line.clock <= line.moves.count else { return .withheld }
            if ply.isMultiple(of: 2) {
                guard let proof = try await verifyTurn(line, move: frame.move, executable: executable, worker: worker)
                else { return ambiguousTurn() }
                steps.append(proof)
            }
            line.append(frame.move)
        }
        return .unique(steps)
    }

    private static func verifyTurn(_ line: LabLine, move: Move, executable: URL,
                                   worker: EngineWorker) async throws -> Step? {
        if line.board.legalMoves.count == 1 { return .forced }
        if line.board.needsTables {
            let choices = try await EndgameTables.shared.choices(line)
            return unique(choices, at: line.board, move: move) ? .table(EndgameTables.catalog) : nil
        }
        guard line.supportsEstimate else { return nil }
        return try await compare(executable, line: line, move: move, worker: worker)
    }

    // Only extend an already proven puzzle. Stop at the first ambiguous turn,
    // even if a later move in the engine line looks like a tactic.
    static func followUps(_ prefix: LabLine, base: PuzzlePlan, solution: Assessment,
                          executable: URL, worker: EngineWorker) async throws -> [Step] {
        var line = prefix
        var steps = [Step]()
        let agreed = PuzzlePlan.agreedLine(solution.bestLine, solution.witness?.best ?? [])
        guard agreed.starts(with: base.line), let frames = prefix.board.replay(agreed) else { throw LabError.invalid }
        for (ply, frame) in frames.enumerated() {
            try Task.checkCancellation()
            guard line.ended == nil, !line.claimable, line.clock <= line.moves.count else { break }
            if ply >= base.line.count && ply.isMultiple(of: 2) {
                guard let proof = try await verifyTurn(line, move: frame.move, executable: executable, worker: worker)
                else { break }
                steps.append(proof)
            }
            line.append(frame.move)
        }
        return steps
    }

    static func unique(_ choices: LabChoices, at board: Position, move: Move) -> Bool {
        guard let goal = choices.before, goal != .loss, choices.results[move] == goal,
              Set(choices.results.keys) == Set(board.legalMoves) else { return false }
        return choices.results.allSatisfy { $0.key == move || !$0.value.preserves(goal) }
    }

    static func compare(_ executable: URL, line: LabLine, move: Move,
                        worker: EngineWorker, searched: MixedTrial? = nil) async throws -> Step? {
        let board = line.board
        let key = try EngineAnalysis.request(executable, line.boards[0].fen, line.moves.map(\.uci), move.uci)
        return try await worker.run(key, timeout: .seconds(60), profile: .init(.standard)) { session in
            let budgets = MixedSearch.budgets
            let early, late: SearchLine
            if let searched {
                guard searched.move == move else { return nil }
                (early, late) = (searched.early, searched.late)
            } else {
                early = try await session.search(key.position, nodes: budgets[0], only: move.uci).checked(in: board)
                late = try await session.search(key.position, nodes: budgets[1], only: move.uci).checked(in: board)
            }
            // Search *all* other legal roots twice. If the best challenger
            // changes, compare both independently against the saved solution.
            guard early.agrees(with: late),
                  let contrast = try await EngineAnalysis.compareNext(
                      ReviewSearch(session: session, position: key.position, board: board, profile: .init(.standard), cache: nil),
                      board: board, played: [early, late], budgets: budgets, puzzle: true),
                  contrast.gap > 200 else { return nil }
            // An exact alternative preserving the outcome vetoes the puzzle,
            // even when it never appeared in the engine's top lines.
            if board.pieces.lazy.filter({ $0 != " " }).prefix(7).count == 6 {
                for capture in board.legalMoves where board.captures(capture) {
                    guard let goal = LabEstimate.consensus([early, late]), goal != .loss else { return nil }
                    var child = line
                    child.append(capture)
                    let result: LabOutcome?
                    if let end = child.ended { result = end.opposite }
                    else { result = try await EndgameTables.shared.choices(child).before?.opposite }
                    guard let result, capture == move ? result == goal : !result.preserves(goal) else { return nil }
                }
            }
            return .engine(gap: contrast.gap, runner: contrast.otherLine)
        }
    }
}
