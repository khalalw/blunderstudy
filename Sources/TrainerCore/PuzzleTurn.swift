/// The saved move and a submitted alternative must use the same history,
/// even when the current turn is several moves into a combination.
struct PuzzleTurn {
    private let run: PuzzleRun
    private let decision: Decision
    var initialFEN: String { decision.initialFEN }
    let board: Position
    let prefix: [String]
    let solution: String

    init?(_ run: PuzzleRun, decision: Decision) {
        guard let board = run.position(from: decision.position) else { return nil }
        self.run = run
        self.decision = decision
        self.board = board
        prefix = decision.prefix + run.prefix
        solution = run.line[run.ply]
    }

    static func preparing(_ run: PuzzleRun, decision: Decision) throws -> Self? {
        guard case .game = decision.exercise, run.pending == nil,
              let turn = Self(run, decision: decision), !turn.board.smallEnding,
              turn.board.legalMoves.count > 1 else { return nil }
        let line = try LabLine(initialFEN: turn.initialFEN, prefix: turn.prefix)
        guard line.ended == nil, line.board == turn.board,
              turn.board.parse(turn.solution)?.uci == turn.solution else { return nil }
        return turn
    }

    enum Checker { case primary, smallNet }

    @MainActor
    func check(personal: Bool, primaryName: String?, hasSmallNet: Bool,
               discardSmallNet: () throws -> Void,
               compare: (Move, Checker) async throws -> Assessment) async throws -> Assessment {
        guard let pending = run.pending, let move = board.parse(pending) else {
            throw EngineProbe.Failure.invalidRequest
        }
        if board.smallEnding {
            var history = try decision.replayLine()
            for uci in run.prefix {
                guard let step = history.board.parse(uci) else { throw LabError.invalid }
                history.append(step)
            }
            let choices = try await EndgameTables.shared.choices(history)
            try Task.checkCancellation()
            return try choices.reviewAnswer(move: move, saved: solution)
        }
        guard personal, case .game = decision.exercise else {
            return try await compare(move, .primary)
        }
        if hasSmallNet {
            do {
                var check = try await compare(move, .smallNet)
                check.puzzleEngine = EngineProbe.smallNetName
                return check
            } catch is CancellationError {
                throw CancellationError()
            } catch EngineProbe.Failure.invalidRequest {
                throw EngineProbe.Failure.invalidRequest
            } catch {
                // A fallback compares both moves again with the primary engine.
                try discardSmallNet()
            }
        }
        var check = try await compare(move, .primary)
        check.puzzleEngine = primaryName
        return check
    }
}
