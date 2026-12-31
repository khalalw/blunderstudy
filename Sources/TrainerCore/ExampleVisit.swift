import Foundation

/// One invitation's training state. Keep the flat Codable fields compatible
/// with earlier visits, including those that recorded only a first move.
struct ExampleVisit: Codable, Sendable {
    let id: UUID
    let skill: ExampleSkill
    private(set) var attempt: ReferenceAttempt?
    private var lineInputs: [Int: TrainingContext]?
    private(set) var latestRetry: TrainingContext?
    private(set) var retired = false
    private(set) var ply: Int?
    private(set) var finished: Bool?
    private(set) var firstAttemptPly: Int?
    // Only a newly recorded first outcome opens a feedback opportunity.
    // Legacy answers and retries cannot manufacture an earlier exposure.
    private var awaitingFeedback: Bool?
    private(set) var feedback: ExampleFeedback?

    init(_ invitation: ExampleInvitation) {
        id = invitation.id
        skill = invitation.skill
        ply = invitation.example.fromCSV ? 0 : nil
    }

    /// The cursor may advance on a retry. Only the first error or a clean
    /// finish determines the blind result and the inputs recorded with it.
    mutating func playPublished(_ example: UnfamiliarExample, at ply: Int, move: Move?,
                                now: Date, context: TrainingContext?) throws
        -> (progress: ExampleProgress, exposed: [Position]) {
        guard self.ply == ply, finished != true else { throw LabError.changed }
        let step = try example.gradePublished(move, at: ply)
        if step.progress == .reply { self.ply = ply + 2 }
        if step.progress == .solved { finished = true }

        if attempt != nil {
            latestRetry = context
            awaitingFeedback = nil
            return step
        }
        if let context {
            if lineInputs == nil { lineInputs = [:] }
            lineInputs?[ply] = context
        }
        if step.progress != .reply {
            awaitingFeedback = true
            firstAttemptPly = ply
            attempt = ReferenceAttempt(date: now, move: move?.uci, hint: move == nil,
                                       grade: step.progress == .solved ? .sound : .miss, blind: true,
                                       interactions: lineInputs)
            lineInputs = nil
        }
        return step
    }

    mutating func answerCollection(_ example: UnfamiliarExample, move: Move?, result: Assessment?,
                                   retry: Bool, now: Date, context: TrainingContext?) throws
        -> (puzzle: ReferencePuzzle, result: Assessment?) {
        guard !example.fromCSV, ply == nil,
              retry ? attempt?.grade == .miss : attempt == nil else { throw LabError.changed }
        var puzzle = example.puzzle
        if retry { puzzle.restoreMiss(attempt) }
        let checked = move.flatMap(puzzle.cached) ?? result
        try puzzle.record(move, result: checked, retry: retry, blind: true, now: now, schedule: false, context: context)
        if retry { latestRetry = puzzle.latestRetry }
        attempt = puzzle.first
        awaitingFeedback = retry ? nil : true
        retired = puzzle.retired
        return (puzzle, checked)
    }

    mutating func recordFeedback(for example: UnfamiliarExample, at date: Date) -> ExampleFeedback? {
        guard awaitingFeedback == true, feedback == nil,
              let attempt, attempt.blind, attempt.date <= date,
              example.skills.contains(skill), example.fromCSV == (ply != nil) else { return nil }
        let puzzle = example.puzzle
        let proof = puzzle.proof?.choices.first
        let detector = proof == nil ? nil : (skill == .defense ? example.attack?.detector : MaterialReview.version)
        // A collection puzzle can teach several skills. Only the invited endgame uses its phase rule.
        let method = skill == .endgame && !example.fromCSV ? example.phaseMethod ?? SkillBaseline.method : SkillBaseline.method
        let event = ExampleFeedback(id: id, exampleID: example.id, board: puzzle.board.practiceKey,
                                    skill: skill, submitted: attempt.date, feedback: date,
                                    grade: attempt.grade, hint: attempt.hint, fromCSV: example.fromCSV,
                                    method: method, detector: detector,
                                    rules: ReviewedMove.rulesVersion, engine: puzzle.engine,
                                    profile: proof?.searchProfile, budgets: proof?.comparisonBudgets,
                                    exact: puzzle.proof?.exact == true, interactions: attempt.interactions)
        awaitingFeedback = nil
        feedback = event
        return event
    }
}

private extension UnfamiliarExample {
    /// Only a published continuation exposes two more boards. An immediate
    /// legal mate also solves the puzzle, even if the published line differs.
    func gradePublished(_ move: Move?, at ply: Int) throws -> (progress: ExampleProgress, exposed: [Position]) {
        guard let solution, solution.indices.contains(ply), ply.isMultiple(of: 2),
              let frames = puzzle.board.replay(solution) else { throw LabError.changed }
        guard let move else { return (.missed, []) }
        let board = ply == 0 ? puzzle.board : frames[ply - 1].position
        guard board.legalMoves.contains(move) else { throw LabError.invalid }
        let after = board.playing(move)
        if after.inCheck && after.legalMoves.isEmpty { return (.solved, []) }
        guard move.uci == solution[ply] else { return (.missed, []) }
        if ply + 1 == solution.count { return (.solved, []) }
        return (.reply, [after, frames[ply + 1].position])
    }
}
