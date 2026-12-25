import Foundation

public extension Assessment {
    private var studyScores: MatchedScores? {
        guard let scores, (0...2000).contains(scores.earlyBest), (0...2000).contains(scores.best) else { return nil }
        return scores
    }

    /// All scores are for the solver at the root. The move actually played
    /// can lose a winning position and must never decide this filter.
    var alreadyLostForStudy: Bool {
        switch firstMove?.source {
        case .table: return false
        case .exactLoss, .estimatedLoss: return true
        default: break
        }
        if let evidence = reviewEvidence, evidence.early.best.valid, evidence.late.best.valid {
            func losing(_ best: ReviewEvaluation) -> Bool {
                if let mate = best.mate { return mate < 0 }
                return (best.centipawns ?? 0) <= -500
            }
            if losing(evidence.early.best) && losing(evidence.late.best) { return true }
        }
        // Older reviews can have matched expected scores without cp or mate.
        // At most 50 half-points out of 2,000 at each search budget.
        guard let scores = studyScores else { return false }
        return max(scores.earlyBest, scores.best) <= 50
    }

    fileprivate var supportsStudyDespiteDeficit: Bool {
        if firstMove?.source == .table { return true }
        if let scores = studyScores { return min(scores.earlyBest, scores.best) >= 900 }
        guard let evidence = reviewEvidence, evidence.early.best.valid, evidence.late.best.valid else { return false }
        return [evidence.early.best, evidence.late.best].allSatisfy { best in
            if let mate = best.mate { return mate > 0 }
            return (best.centipawns ?? -1) >= 0
        }
    }
}

private extension PuzzleCheck {
    var tableAtRoot: Bool {
        guard case .unique(let steps) = self, case .table(let catalog)? = steps.first else { return false }
        return catalog == EndgameTables.catalog
    }
}

/// Practice.record can be the only assessment of an ordinary decision.
/// Keep offsets into the append-only history so a pass need not copy each
/// assessment, or rescan attempts for each candidate.
struct StudyAttempts: Sendable {
    private let attempts: [Attempt]
    private var latest = [Exercise: Int]()
    private(set) var gameMissOnly = Set<Exercise>()

    init(_ attempts: [Attempt]) {
        self.attempts = attempts
        for (index, attempt) in attempts.enumerated() {
            guard case .game = attempt.exercise else { continue }
            // Only a fresh, sound correction gets the automatic three-day
            // interval. A later practice miss gives the card its own reason.
            if attempt.puzzle?.retry != true {
                if attempt.manualOverride == true || attempt.score == .miss {
                    gameMissOnly.remove(attempt.exercise)
                } else if attempt.score == .sound, attempt.revisit, attempt.intervalDays == 3,
                          attempt.wasDueReview != true, attempt.mixed?.proof.exact != true {
                    gameMissOnly.insert(attempt.exercise)
                }
            }
            guard attempt.uci != nil, attempt.hint == nil,
                  attempt.puzzleSet == nil, attempt.puzzle == nil, attempt.pair == nil,
                  attempt.mixed == nil, attempt.assessment != nil else { continue }
            latest[attempt.exercise] = index
        }
    }

    subscript(_ exercise: Exercise) -> Assessment? {
        latest[exercise].flatMap { attempts[$0].assessment }
    }
}

public extension Exercise {
    /// Selection only. Manual study, already committed turns, reports and
    /// scheduler state retain their existing checks independently.
    func eligibleForStudy(in games: some GameLookup, analyses: [String: GameAnalysis], prior: Assessment? = nil) -> Bool {
        guard let id = gameID, let source = sourcePly else { return true }
        guard let item = games.game(withID: id), item.game.moves.indices.contains(source),
              item.game.positions[source].turn == item.side else { return false }
        // A punishment is solved by the other side, after the mistake.
        let root = isPunishment ? source + 1 : source
        let board = item.game.positions[root]
        let job = analyses[id]
        guard job == nil || job?.gameID == id else { return false }
        let review = job?.reportMove(at: root)?.assessment
        let mixed = job?.mixed?[root]?.qualified
        let episode = job?.episode(at: source)
        let role = isPunishment ? episode?.punishment : episode?.prevention
        let puzzle = isPunishment ? nil : job?.puzzleChecks?[root]
        if board.smallEnding {
            if let goal = job?.ending(at: root)?.before { return goal.labOutcome != .loss }
            if review?.firstMove?.source == .exactLoss { return false }
            if review?.firstMove?.source == .table { return true }
            // The previous ply's played child is this exact position and
            // already uses the new side to move, including a punishment.
            if root > 0, let child = job?.ending(at: root - 1)?.played { return child.labOutcome != .loss }
            // Both exact detectors require a win or draw at this root.
            // A later table step in an engine combination proves no such thing.
            if mixed?.exact == true || role?.alternatives?.exact == true ||
                role?.proof.tableAtRoot == true || puzzle?.tableAtRoot == true { return true }
        }
        guard review?.alreadyLostForStudy != true, mixed?.choices.first?.alreadyLostForStudy != true,
              role?.alternatives?.choices.first?.alreadyLostForStudy != true else { return false }

        // A missing evaluation cannot establish a loss. Hold back a deficit
        // of a minor piece until a credible save or verified task is available.
        if review?.supportsStudyDespiteDeficit == true || mixed != nil || role?.trainable == true { return true }
        if puzzle?.accepted == true { return true }
        if review == nil, let prior {
            if prior.alreadyLostForStudy { return false }
            if prior.supportsStudyDespiteDeficit { return true }
        }
        return board.balance(for: board.turn) > -3
    }
}
