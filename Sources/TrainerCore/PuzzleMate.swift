extension Position {
    fileprivate func shortMate(only move: Move?) -> [String]? {
        if let move {
            if native.playing(move)?.notation.hasSuffix("#") == true { return [move.uci] }
        } else if let mate = native.firstMate {
            return [Move(mate.move).uci]
        }
        return native.mateInTwo(only: move)?.map(\.uci)
    }
}

extension LabLine {
    // From a complete, repetition-free reversible history a third occurrence
    // cannot arise within four plies. Stay clear of possible fifty-move claims.
    private var canProveShortMate: Bool { !Task.isCancelled && clock <= 95 && supportsEstimate }

    package func matingReply() -> PracticeReplyEvidence? {
        guard !Task.isCancelled, ended == nil else { return nil }
        if let mate = board.native.firstMate { return .checkmate(Move(mate.move)) }
        guard canProveShortMate, let reply = board.native.mateInTwo()?.first else { return nil }
        return .consequence(reply, .allowsMate)
    }

    func mateAssessment(move: Move, solution: Move, verified: Bool) -> Assessment? {
        guard move != solution, !board.needsTables, canProveShortMate else { return nil }
        let legal = board.legalMoves
        guard legal.contains(move), legal.contains(solution) else { return nil }
        if let win = board.shortMate(only: move) {
            return Assessment(best: move.uci, bestLine: win, playedLine: win, verdict: "Forced mate",
                              detail: "Your move forces checkmate.", stable: true, grade: .sound)
        }
        let after = board.playing(move)
        guard let mate = after.shortMate(only: nil), !Task.isCancelled else { return nil }
        // A mating reply proves a loss, but not that the player could avoid it.
        let win = board.shortMate(only: solution)
        guard win != nil || (verified && board.playing(solution).shortMate(only: nil) == nil),
              !Task.isCancelled else { return nil }
        return Assessment(best: solution.uci, bestLine: win ?? [solution.uci], playedLine: [move.uci] + mate,
                          verdict: "Mate threat", detail: "Your opponent can force checkmate.",
                          stable: true, grade: .miss, puzzleFeedback: .allowsMate)
    }
}

extension Decision {
    /// Use only the proof for this exact sequence of solver turns.
    func mateAssessment(_ move: Move, run: PuzzleRun, verified: Bool) -> Assessment? {
        guard run.pending == move.uci, run.line.indices.contains(run.ply),
              let turn = try? LabLine(initialFEN: initialFEN, prefix: prefix + run.prefix),
              let expected = turn.board.parse(run.line[run.ply]) else { return nil }
        return turn.mateAssessment(move: move, solution: expected, verified: verified)
    }

    func verifiedPuzzle(_ run: PuzzleRun, in analyses: [String: GameAnalysis]) -> Bool {
        guard case let .game(id, ply) = exercise, let job = analyses[id], job.gameID == id,
              !job.disputed(ply), job.puzzleChecks?[ply]?.accepted == true else { return false }
        return job.puzzlePlan(at: ply, root: position)?.line == run.line
    }
}
