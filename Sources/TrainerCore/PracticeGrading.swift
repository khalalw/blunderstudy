import Foundation

extension Decision {
    /// An original game move keeps its own comparison, even when a later
    /// mixed proof would have chosen it as the solution.
    func instantAssessment(_ move: Move, mixed: MixedAttempt?, set: PracticeSet?,
                           library: some GameLookup, analyses: [String: GameAnalysis]) -> Assessment? {
        if let original = originalAnswer(move, in: analyses) { return original }
        if let proof = mixed?.proof {
            if let saved = proof.trainingMatch(move) { return saved }
            guard let best = position.parse(proof.best) else { return nil }
            return try? replayLine().mateAssessment(move: move, solution: best, verified: proof.uniqueness != nil)
        }
        guard set?.puzzleSet != nil else { return savedReview(in: analyses)?.matchingSolution(move) }
        guard let solution = PersonalPuzzles.solution(for: exercise, games: library, analyses: analyses, issuedIn: set)
        else { return nil }
        if let saved = solution.matchingSolution(move) { return saved }
        guard let best = position.parse(solution.best) else { return nil }
        return try? replayLine().mateAssessment(move: move, solution: best, verified: true)
    }

    func instantPuzzleCheck(_ move: Move, run: PuzzleRun, pair: PairAssignment?,
                            analyses: [String: GameAnalysis]) -> Assessment? {
        guard run.pending != nil else { return nil }
        let line = pair?.line(for: exercise)
        if run.ply == 0, let saved = originalAnswer(move, in: analyses) ?? line?.alternatives?.trainingMatch(move),
           saved.best == run.line.first { return saved }
        let verified = line?.proof.accepted ?? verifiedPuzzle(run, in: analyses)
        return mateAssessment(move, run: run, verified: verified)
    }
}

extension Attempt {
    /// Immediate and deferred checks must both belong to the original, still ungraded move.
    @discardableResult
    mutating func accept(_ check: Assessment, library: some GameLookup) -> Position? {
        guard assessment == nil, let decision = Decision(exercise, library: library),
              let uci, let move = decision.position.parse(uci),
              decision.validate(check, for: move) else { return nil }
        assessment = check
        return decision.position
    }

    /// The recorded result, its scheduling effect and the current feedback board
    /// can differ. A delayed grade must never take over a newer turn.
    func grading(in practice: Practice, root: Position, disputed: Bool)
        -> (review: Assessment.Grade?, retry: ImmediateRetry?) {
        guard !disputed, pair?.guided != true, pair == nil || !practice.pairDisputed(exercise),
              let assessment, assessment.stable, let result = assessment.grade else { return (nil, nil) }
        let schedules = puzzle?.retry != true && (mixed == nil || !practice.mixedDisputed(exercise))
        let retry = result == .miss && practice.answer?.id == id
            ? ImmediateRetry.holdingMiss(self, root: root) : nil
        return (schedules ? result : nil, retry)
    }

    var retiresPuzzleOnAlternative: Bool {
        (puzzle != nil || mixed?.proof.uniqueness != nil) && pair?.line(for: exercise).alternatives == nil
    }
}
