import Foundation

public enum StudyVerificationMode: String, Identifiable, Sendable {
    case tactical = "Tactical puzzle"
    case practical = "Practical decision"
    public var id: Self { self }
}

/// The solver never supplies a proposed answer to discovery. The only input
/// from the notebook is the legal history leading to the current position.
struct StudyProof: Sendable {
    let proof: MixedProof
    let solution: [String]

    static func checkHistory(_ line: LabLine) throws {
        guard line.ended == nil, !line.claimable, line.board.legalMoves.count > 1 else {
            throw StorageError("Choose an unfinished position with at least two moves and no claimable draw.")
        }
        guard line.clock <= line.moves.count else {
            throw StorageError("Some earlier moves are missing. Start from an earlier PGN or choose a position after a capture or pawn move.")
        }
        guard line.board.needsTables || line.supportsEstimate else {
            throw StorageError("Repetition or the draw clock makes this position unsuitable for an engine estimate.")
        }
    }

    // Match the tactical scope of ReferencePuzzle without creating a source
    // game, reference candidate or scheduled exercise.
    static func qualify(_ proof: MixedProof, at board: Position, mode: StudyVerificationMode) -> Self? {
        guard proof.valid(on: board), let first = proof.choices.first, !first.alreadyLostForStudy,
              let best = board.parse(proof.best) else { return nil }
        if proof.kind == .plans {
            guard mode == .practical, proof.choices.filter({ $0.grade == .sound }).count >= 2,
                  proof.choices.contains(where: { $0.grade == .miss }) else { return nil }
        } else {
            guard proof.uniqueness != nil,
                  proof.choices.dropFirst().allSatisfy({ $0.grade == .miss && $0.firstMove?.grade != .sound })
            else { return nil }
        }
        if mode == .tactical {
            switch proof.kind {
            case .tactic, .defense, .prevention: break
            case .transition, .exchange, .simplify:
                guard board.captures(best) && (proof.exact || board.winsExchange(best)) else { return nil }
            default: return nil
            }
        }
        return Self(proof: proof, solution: [best.uci])
    }

    static func verify(_ line: LabLine, mode: StudyVerificationMode, executable: URL,
                       worker: EngineWorker) async throws -> Self? {
        try checkHistory(line)
        guard let proof = try await MixedDetector.detect(line, executable: executable, worker: worker),
              let root = qualify(proof, at: line.board, mode: mode) else { return nil }
        // MixedDetector already checked every rival to the first move with
        // PuzzleCheck.compare. Extend only when every further turn also passes.
        guard mode == .tactical, let best = proof.choices.first, let earlier = best.witness?.best,
              let plan = PuzzlePlan(root: line.board, best: best.bestLine, earlier: earlier),
              plan.line.count > 1 else { return root }
        let check = try await PuzzleCheck.verify(line, plan: plan, executable: executable, worker: worker)
        try Task.checkCancellation()
        guard check.accepted, check.valid(at: line.board, plan: plan) else { return nil }
        return Self(proof: proof, solution: plan.line)
    }
}

/// Short-lived study state. It has no game-result, personal-attempt or FSRS key.
public struct StudyVerification: Sendable {
    struct Notebook: Sendable {
        let id: UUID
        let revision: Date
        let path: [String]
    }

    // A decision following a real opponent reply has no authored solution.
    let notebook: Notebook?
    let connection: UUID?
    let evidence: StudyProof
    let root: LabLine
    var history: LabLine
    public let mode: StudyVerificationMode
    public let source: String
    public internal(set) var feedback: Feedback?

    public struct Feedback: Sendable {
        public let title: String
        public let explanation: String
        public let played: String?
        public let solution: String
        public let alternatives: [String]
        public let grade: Assessment.Grade?
    }

    public var position: Position { history.board }
    public var previousPosition: Position? { history.boards.dropLast().last }
    public var previous: Move? { ply > 0 ? history.moves.last : nil }
    public var ply: Int { history.moves.count - root.moves.count }

    private var notation: String { root.board.replayForDisplay(evidence.solution).map(\.san).joined(separator: " ") }

    var alternatives: [Move] {
        evidence.proof.choices.dropFirst().compactMap { trial in
            guard trial.grade == .sound, let uci = trial.playedLine.first else { return nil }
            return root.board.parse(uci)
        }
    }

    @MainActor
    static func check(_ line: LabLine, mode: StudyVerificationMode, engine: LocalEngine,
                      notebook: Notebook? = nil) async throws -> Self? {
        try StudyProof.checkHistory(line)
        let evidence: StudyProof?
        let connection: UUID?
        let source: String
        if line.board.needsTables {
            let choices = try await EndgameTables.shared.choices(line)
            let proof = MixedDetector.exact(line.board, choices: choices, allowPlans: true)
            evidence = proof.flatMap { StudyProof.qualify($0, at: line.board, mode: mode) }
            connection = nil
            source = "Local tablebases"
        } else {
            guard let session = engine.interactiveSession, let name = engine.name else {
                throw StorageError("Choose local Stockfish in Settings → Analysis to check this position.")
            }
            connection = session
            source = "\(name) · local estimate"
            evidence = try await engine.studyProof(line, mode: mode)
        }
        try Task.checkCancellation()
        guard let evidence else { return nil }
        return Self(notebook: notebook, connection: connection, evidence: evidence, root: line,
                    history: line, mode: mode, source: source)
    }

    @MainActor
    func available(in library: Library, engine: LocalEngine) -> Bool {
        guard connection == nil || engine.interactiveSession == connection else { return false }
        let hidden = library.hiddenLabBoards
        guard !hidden.isEmpty else { return true }
        return !hidden.contains(position.practiceKey)
            && root.board.replayForDisplay(evidence.solution).allSatisfy { !hidden.contains($0.position.practiceKey) }
            && alternatives.allSatisfy { !hidden.contains(root.board.playing($0).practiceKey) }
    }

    @MainActor
    func responding(_ selected: Move?, engine: LocalEngine) async throws -> Self {
        try Task.checkCancellation()
        guard feedback == nil, ply.isMultiple(of: 2), evidence.solution.indices.contains(ply),
              let expected = position.parse(evidence.solution[ply]) else { throw LabError.invalid }
        var next = self
        guard let move = selected else {
            next.feedback = Feedback(title: "Line revealed", explanation: "Revealing the line gives no grade.",
                                     played: nil, solution: notation, alternatives: alternatives.map(root.board.san), grade: nil)
            return next
        }
        guard history.ended == nil, position.legalMoves.contains(move) else { throw LabError.invalid }
        let assessment: Assessment?
        if ply == 0, let known = evidence.proof.match(move) {
            assessment = known
        } else if move == expected {
            assessment = nil // Every continuation already passed PuzzleCheck.
        } else if position.needsTables {
            let choices = try await EndgameTables.shared.choices(history)
            assessment = try choices.reviewAnswer(move: move, saved: expected.uci)
        } else {
            guard connection == engine.interactiveSession, connection != nil else { throw LabError.changed }
            let policy: PracticeMissCache.Policy = mode == .tactical ? .reference :
                (evidence.proof.kind == .plans ? .plans : .mixed)
            assessment = try await engine.compareAnswer(history, reference: expected, move: move, policy: policy)
        }
        try Task.checkCancellation()
        if let assessment, !Decision.validate(assessment, on: position, for: move) { throw LabError.invalid }
        next.history.append(move)
        let played = position.san(move)
        if move == expected, evidence.solution.indices.contains(ply + 2) {
            guard next.history.ended == nil,
                  let reply = next.position.parse(evidence.solution[ply + 1]) else { throw LabError.invalid }
            next.history.append(reply)
            return next
        }
        let grade: Assessment.Grade? = move == expected ? .sound : (assessment?.stable == true ? assessment?.grade : nil)
        let title: String = switch grade {
        case .sound: move == expected ? "Well played" : "Sound alternative"
        case .miss: "Try another move"
        case nil: "Inconclusive"
        }
        // Generic game-review explanations can refer to a second replay
        // that this single-board exercise does not display.
        let detail: String
        if grade == nil {
            detail = "The checks didn’t agree on your move. No grade was given."
        } else if position.needsTables, let assessment {
            detail = assessment.detail
        } else if grade == .miss {
            detail = "Both local searches found a stronger move."
        } else if move != expected {
            detail = "Your move also passed the local checks."
        } else {
            detail = ply > 0 ? "You completed the checked sequence." : "You found the checked move."
        }
        next.feedback = Feedback(title: title, explanation: detail, played: played, solution: notation,
                                 alternatives: alternatives.map(root.board.san), grade: grade)
        return next
    }
}

public extension Library {
    func verifyStudy(_ id: UUID, path: [String], mode: StudyVerificationMode,
                     engine: LocalEngine) async throws -> StudyVerification? {
        try Task.checkCancellation()
        guard let study = practice.studies.first(where: { $0.id == id }),
              study.path == path, canBrowse(study) else { throw LabError.changed }
        let item = study.gameID.flatMap { gamesByID[$0] }
        let line = try study.legalLine(in: item)
        let notebook = StudyVerification.Notebook(id: id, revision: study.updated, path: path)
        guard let run = try await StudyVerification.check(line, mode: mode, engine: engine, notebook: notebook)
        else { return nil }
        guard canShowVerification(run, engine: engine), sawStudyPath(id, path: path) else { throw LabError.changed }
        return run
    }

    func canShowVerification(_ run: StudyVerification, engine: LocalEngine) -> Bool {
        guard let notebook = run.notebook,
              let study = practice.studies.first(where: { $0.id == notebook.id }),
              study.updated == notebook.revision, study.path == notebook.path,
              canBrowse(study) else { return false }
        return run.available(in: self, engine: engine)
    }

    func answerVerification(_ run: StudyVerification, move: Move?, engine: LocalEngine) async throws -> StudyVerification {
        guard canShowVerification(run, engine: engine) else { throw LabError.changed }
        let next = try await run.responding(move, engine: engine)
        try Task.checkCancellation()
        guard canShowVerification(next, engine: engine),
              let notebook = run.notebook,
              let study = practice.studies.first(where: { $0.id == notebook.id }) else { throw LabError.changed }
        // A displayed continuation can affect later novelty, but is never a
        // graded game, personal attempt, authored recall or scheduled review.
        let boards = next.history.boards.dropFirst(run.history.boards.count)
        let revealed = next.feedback == nil ? [] : next.root.board.replayForDisplay(next.evidence.solution).map(\.position)
        let options = next.feedback == nil ? [] : next.alternatives.map(next.root.board.playing)
        guard boards.allSatisfy(canPreviewLab), revealed.allSatisfy(canPreviewLab) else { throw LabError.changed }
        if !boards.isEmpty || !revealed.isEmpty {
            guard edit({ state in
                for (i, board) in boards.enumerated() {
                    state.exposeStudy(study, board: board, ply: notebook.path.count + run.ply + i + 1, at: .now)
                }
                for (i, board) in revealed.enumerated() {
                    state.exposeStudy(study, board: board, ply: notebook.path.count + i + 1, at: .now)
                }
                for board in options {
                    state.exposeStudy(study, board: board, ply: notebook.path.count + 1, at: .now)
                }
            }) else { throw LabError.changed }
        }
        return next
    }
}
