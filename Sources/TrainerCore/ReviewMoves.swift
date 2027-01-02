import Foundation

extension Decision {
    /// The answer for a single decision. Only samples have an authored solution.
    func practiceAnswer(in analyses: [String: GameAnalysis]) -> Move? {
        if case .sample = exercise { return example }
        guard let saved = savedReview(in: analyses) else { return nil }
        return position.parse(saved.best)
    }

    /// Review works on any undisputed player decision with saved evidence,
    /// including positions deliberately excluded from single-solution drills.
    public func savedReview(in analyses: [String: GameAnalysis]) -> Assessment? {
        guard let id = exercise.gameID, let saved = reviewLines(in: analyses[id]), acceptsReview(saved) else { return nil }
        return saved
    }

    /// A counted mistake can be replayed with agreed saved lines. Instant credit
    /// for a solution still requires the same evidence as a review in Today.
    public func reportRetry(in job: GameAnalysis?) -> Assessment? {
        guard case let .game(_, ply) = exercise, let job, let saved = reviewLines(in: job),
              position.legalMoves.count > 1 else { return nil }
        if job.grade(at: ply) == .miss {
            guard saved.witness != nil, saved.best != example.uci, validate(saved, for: example) else { return nil }
        } else {
            guard saved.scores?.usable == true, acceptsReview(saved) else { return nil }
        }
        return saved
    }

    private func reviewLines(in job: GameAnalysis?) -> Assessment? {
        guard case let .game(id, ply) = exercise, let job, job.gameID == id,
              !job.disputed(ply), let saved = job.results[ply]?.assessment else { return nil }
        // A table can contradict the historical engine leader. In that case
        // let the table provide the answer instead of granting an instant match.
        if let ending = job.ending(at: ply), let goal = ending.before?.labOutcome,
           let child = saved.best == example.uci ? ending.played : ending.best,
           goal == .loss || !child.labOutcome.opposite.preserves(goal) { return nil }
        return saved
    }

    /// Only after commitment. Reuse both searches of the game move, including
    /// decisions that had no historical verdict. Keep game-only proofs on the game.
    public func originalAnswer(_ move: Move, in analyses: [String: GameAnalysis]) -> Assessment? {
        guard case let .game(id, ply) = exercise, move == example,
              let job = analyses[id], job.gameID == id, !job.disputed(ply) else { return nil }
        if let proof = job.mixed?[ply]?.qualified, proof.exact { return proof.match(move) }
        guard !position.smallEnding, let saved = job.results[ply]?.assessment,
              saved.hasTrainingScores, validate(saved, for: move) else { return nil }
        if saved.reviewEvidence?.early.best.mate != nil || saved.reviewEvidence?.early.played.mate != nil {
            return saved
        }
        guard let grade = saved.trainingGrade else {
            return Assessment(best: saved.best, bestLine: saved.bestLine, playedLine: saved.playedLine,
                              verdict: "Inconclusive", detail: "The saved checks disagree. This move stays ungraded.",
                              stable: false)
        }
        let miss = grade == .miss
        return Assessment(best: saved.best, bestLine: saved.bestLine, playedLine: saved.playedLine,
                          verdict: miss ? "Better move available" : "Sound choice",
                          detail: miss ? "Both saved checks found a stronger move." : "Both saved checks support your move.",
                          stable: true, grade: grade, scores: saved.scores, firstMove: Soundness(.saved, grade),
                          puzzleFeedback: miss && saved.puzzleFeedback == .losingReply ? .losingReply : nil)
    }

    public func originalAnswer(for run: PuzzleRun, in analyses: [String: GameAnalysis]) -> Assessment? {
        guard run.ply == 0, run.pending == example.uci,
              let result = originalAnswer(example, in: analyses), result.best == run.line.first else { return nil }
        return result
    }

    func acceptsReview(_ saved: Assessment) -> Bool {
        saved.stable && saved.grade != nil && saved.witness != nil && validate(saved, for: example)
    }

    public func replayLine() throws -> LabLine {
        try LabLine(initialFEN: initialFEN, prefix: prefix)
    }
}

extension LabLine {
    package init(initialFEN: String, prefix: [String]) throws {
        let start = try Position(fen: initialFEN)
        guard let frames = start.replay(prefix) else { throw LabError.invalid }
        try self.init(start: start, moves: frames.map(\.move))
    }
}

extension Assessment {
    /// The historical move, grade and search witness belong to the original game.
    /// Matching the saved best move creates a fresh, independent answer.
    private var verifiedBest: Soundness? {
        guard let scores, scores.usable, min(scores.earlyBest, scores.best) >= 900 else { return nil }
        return Soundness(.saved, .sound)
    }

    public func matchingSolution(_ move: Move) -> Assessment? {
        guard stable, grade != nil, witness != nil, move.uci == best else { return nil }
        return Assessment(best: best, bestLine: bestLine, playedLine: bestLine, verdict: "Best move",
                          detail: "You found the saved Stockfish move.", stable: true, grade: .sound,
                          firstMove: verifiedBest)
    }
}

extension Comparison {
    /// A practice tolerance only. The historical game retains its original grade.
    func reviewAnswer(earlier: Self, saved: String?) -> Assessment {
        let evaluated = assessment(earlier: earlier, training: true)
        // In a practical review the best line can be mate while another move
        // still wins. Only the played line needs centipawns for the 75% test.
        let mateAlternative = (best.mate ?? 0) > 0 && best.agrees(with: earlier.best)
            && played.agrees(with: earlier.played) && outcome == .unclear && earlier.outcome == .unclear
        let winning = (evaluated.grade == .sound || mateAlternative) &&
            ReviewEvidence(early: ReviewStanding(earlier), late: ReviewStanding(self),
                           playedWasBest: false).clearlyWinning
        let losing = LabEstimate.consensus([earlier.played, played]) == .loss
        var grade = winning ? .sound : evaluated.grade
        if !winning && losing && grade == .sound { grade = nil }
        let verdict, detail: String
        switch grade {
        case .sound:
            if saved == nil && best.root == played.root && earlier.best.root == played.root {
                verdict = "Best move"
            } else {
                verdict = "Good alternative"
            }
            if winning {
                detail = "Both checks still give you a winning position."
            } else if best.root == played.root {
                detail = saved == nil ? "Both checks support your move." :
                    "Your move holds up in both checks. Stockfish now prefers it."
            } else {
                detail = "Your move holds up in both checks. Compare the replies to see the difference."
            }
        case .miss:
            verdict = evaluated.verdict
            detail = evaluated.detail
        case nil:
            verdict = "Inconclusive"
            detail = "The checks don’t establish a reliable difference. This move stays ungraded."
        }
        var answer = Assessment(best: best.root, bestLine: best.moves, playedLine: played.moves,
                                verdict: verdict, detail: detail, stable: grade != nil, grade: grade)
        answer.firstMove = evaluated.firstMove
        answer.puzzleFeedback = evaluated.puzzleFeedback
        answer.scores = MatchedScores(earlyBest: earlier.best.expected, earlyPlayed: earlier.played.expected,
                                      best: best.expected, played: played.expected,
                                      agreed: grade != nil && earlier.best.root == best.root)
        return answer
    }
}

extension LabChoices {
    func reviewAnswer(move: Move, saved: String?) throws -> Assessment {
        guard let goal = before, let outcome = results[move], let best else { throw LabError.unavailable }
        let preferred = saved.flatMap { uci in
            results.first { $0.key.uci == uci && $0.value.preserves(goal) }?.key
        } ?? best
        let held = outcome.preserves(goal)
        let grade: Assessment.Grade? = goal == .loss ? nil : held ? .sound : .miss
        let verdict = grade == nil ? "Inconclusive" : !held ? "Result changed" :
            move == preferred ? "Best move" : "Good alternative"
        let detail = goal == .loss ? "Local tables show a loss even with best play." :
            "Local tables · \(goal.rawValue) before, \(outcome.rawValue.lowercased()) after your move."
        return Assessment(best: preferred.uci, bestLine: [preferred.uci], playedLine: [move.uci],
                          verdict: verdict, detail: detail, stable: grade != nil, grade: grade, exactReview: true,
                          firstMove: .exact(goal, outcome), puzzleFeedback: .exact(goal, outcome))
    }
}
