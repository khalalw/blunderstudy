import Foundation

public enum PreparationTarget: Hashable, Sendable {
    case response(OpeningID)
    case chapter(UUID)
}

/// One first decision per normalized position, independent of recall and FSRS.
struct PreparationResult: Codable, Sendable, Equatable {
    let submitted: Date
    let move: String
    let grade: Assessment.Grade?
    let reference: Bool
}

#if os(macOS)
import Observation

public struct PreparationTurn: Sendable, Identifiable {
    public let id = UUID()
    let sample: PreparationSample
    var check: StudyVerification
    var commitment: (move: Move, at: Date)?
    public var submitted: Move? { commitment?.move }

    public var before: Position { sample.line.boards[sample.line.moves.count - 1] }
    public var reply: Move { sample.line.moves[sample.line.moves.count - 1] }
    public var position: Position { check.position }
    public var played: Move? { check.previous }

    public struct Feedback: Sendable {
        public let decision: StudyVerification.Feedback
        public let verifier: String
        public let example: String
        public let source: String
        public let reference: Bool
    }

    // Even accessibility and menu clients have no example until a move is committed.
    public var feedback: Feedback? {
        guard let result = check.feedback, result.played != nil else { return nil }
        return Feedback(decision: result, verifier: check.source, example: sample.line.board.san(sample.example),
                        source: sample.label, reference: sample.isReference)
    }
}

private extension PreparationSample {
    var isReference: Bool {
        if case .reference = origin { return true }
        return false
    }
}

private extension ReferencePuzzleStore {
    func preparationLinks() throws -> ReferenceLinks {
        guard hasStorage else { return ReferenceLinks() }
        return try load().links
    }
}

private extension PreparationSearch {
    // Run legal replay, index reads and exposure checks away from the UI.
    static func candidates(target: PreparationTarget, side: BoardPerspective, pool: MaterialPool?,
                           games: [LibraryGame], index: [String: LibraryGame], analyses: [String: GameAnalysis],
                           practice: Practice, sources: [ReferenceSource], directory: URL,
                           store: ReferencePuzzleStore, now: Date) async throws -> Self {
        let lines = try PreparationLines.collect(target: target, side: side, pool: pool, games: index,
                                                 practice: practice, hidden: practice.labProtectedBoards, now: now, analyses: analyses)
        var skipping = lines.covered
        if let results = practice.preparationResults { skipping.formUnion(results.keys) }
        skipping.formUnion(practice.attempts.compactMap { $0.exercise.practiceKey(in: index) })
        skipping.formUnion((practice.mixedViews ?? []).compactMap { $0.exercise.practiceKey(in: index) })
        skipping.formUnion(practice.familyHolds(at: now).compactMap { $0.practiceKey(in: index) })
        let search = try await find(ends: lines.ends, side: side, pool: pool, games: games, analyses: analyses,
                                    practice: practice, sources: sources, directory: directory,
                                    excluding: skipping)
        guard !search.samples.isEmpty else { return search }
        let viewed = try ReferenceExposure(games: [], practice: practice)
        let personal = try search.samples.contains(where: \.isReference)
            ? ReferenceExposure(games: games, practice: practice) : nil
        let links = try await store.preparationLinks()
        var fresh = [PreparationSample]()
        for sample in search.samples {
            try Task.checkCancellation()
            let board = sample.line.board
            guard !viewed.contains(board), !links.seen.contains(sample.line.key) else { continue }
            if case let .reference(source, row) = sample.origin {
                let origin = ReferenceOrigin(digest: source.id, row: row.id, ply: row.ply, label: "", lichessID: row.lichessID)
                guard personal?.contains(board) == false, links.related.isDisjoint(with: origin.gameKeys),
                      personal?.linkedGames.isDisjoint(with: origin.gameKeys) == true else { continue }
            }
            fresh.append(sample)
        }
        return Self(samples: fresh.shuffled(), partial: search.partial)
    }
}

@MainActor @Observable public final class PreparationDrill {
    public let side: BoardPerspective
    private let target: PreparationTarget
    private let pool: MaterialPool?
    private let library: Library
    private let engine: LocalEngine
    private let store: ReferencePuzzleStore
    private var revision: Int
    private var samples: [PreparationSample]?
    public private(set) var current: PreparationTurn?
    public private(set) var partial = false
    public private(set) var missingTables = false
    public var hasMore: Bool { samples?.isEmpty == false }

    public init(target: PreparationTarget, side: BoardPerspective, pool: MaterialPool?,
                library: Library, engine: LocalEngine, store: ReferencePuzzleStore = .shared) {
        self.target = target
        self.side = side
        self.pool = pool
        self.library = library
        self.engine = engine
        self.store = store
        revision = library.practiceChangeNumber
    }

    public var available: Bool {
        guard library.ready, library.practiceChangeNumber == revision, library.practice.active == nil,
              library.practice.daily?.finished != false, !library.labBlocksOtherPractice else { return false }
        return current?.check.available(in: library, engine: engine) ?? true
    }

    public func next(sources: [ReferenceSource], directory: URL) async throws {
        try await next(sources: sources, directory: directory) { line in
            try await StudyVerification.check(line, mode: .practical, engine: self.engine)
        }
    }

    // The verifier sees only the legal prefix. Never seed it with the example.
    func next(sources: [ReferenceSource], directory: URL,
              verify: @MainActor (LabLine) async throws -> StudyVerification?) async throws {
        try Task.checkCancellation()
        guard available, current == nil || current?.feedback != nil else { throw LabError.changed }
        current = nil
        if samples == nil {
            let search = try await PreparationSearch.candidates(target: target, side: side, pool: pool,
                games: library.games, index: library.gamesByID, analyses: library.analyses, practice: library.practice,
                sources: sources, directory: directory, store: store, now: .now)
            try Task.checkCancellation()
            guard available else { throw LabError.changed }
            partial = search.partial
            samples = search.samples
        }
        // Bound the wait for sparse branches. Continue only on an explicit request.
        for _ in 0..<6 {
            try Task.checkCancellation()
            guard let sample = samples?.last else { return }
            guard available else { throw LabError.changed }
            let proof: StudyVerification?
            do { proof = try await verify(sample.line) }
            catch LabError.unavailable {
                try Task.checkCancellation()
                missingTables = true
                samples?.removeLast()
                continue
            }
            try Task.checkCancellation()
            guard available else { throw LabError.changed }
            guard let proof, proof.available(in: library, engine: engine),
                  proof.mode == .practical, proof.root.board == sample.line.board else {
                samples?.removeLast()
                continue
            }
            guard valid(sample) else { throw LabError.changed }
            if case let .reference(source, row) = sample.origin {
                try await store.expose(sample.line.board, digest: source.id, row: row.id, lichessID: row.lichessID)
            }
            try Task.checkCancellation()
            let turn = PreparationTurn(sample: sample, check: proof)
            guard available, valid(sample), proof.available(in: library, engine: engine),
                  library.edit({ $0.sawPreparation([turn.before, turn.position], at: .now) })
            else { throw LabError.changed }
            revision = library.practiceChangeNumber
            samples?.removeLast()
            current = turn
            return
        }
    }

    private func valid(_ sample: PreparationSample) -> Bool {
        library.practice.preparationResults?[sample.line.board.practiceKey] == nil &&
            sample.available(in: library.gamesByID, analyses: library.analyses, practice: library.practice)
    }

    // Latch the first legal choice synchronously. A cancelled comparison may
    // be retried with the same move, never replaced with a second guess.
    public func commit(_ move: Move, turnID: UUID) throws {
        try Task.checkCancellation()
        guard var turn = current, turn.id == turnID, turn.commitment == nil, available, valid(turn.sample),
              turn.position.legalMoves.contains(move) else { throw LabError.changed }
        turn.commitment = (move, .now)
        current = turn
    }

    public func checkAnswer(turnID: UUID) async throws {
        try Task.checkCancellation()
        guard var turn = current, turn.id == turnID, let choice = turn.commitment, turn.feedback == nil,
              available, valid(turn.sample) else { throw LabError.changed }
        let move = choice.move
        let board = turn.position
        let answer = try await turn.check.responding(move, engine: engine)
        try Task.checkCancellation()
        guard current?.id == turnID, available, valid(turn.sample), answer.available(in: library, engine: engine),
              let feedback = answer.feedback else { throw LabError.changed }
        let result = PreparationResult(submitted: choice.at, move: move.uci, grade: feedback.grade,
                                       reference: turn.sample.isReference)
        let displayed = [answer.position, board.playing(turn.sample.example)]
            + board.replayForDisplay(answer.evidence.solution).map(\.position)
            + answer.alternatives.map(board.playing)
        guard library.edit({ state in
            if state.preparationResults == nil { state.preparationResults = [:] }
            state.preparationResults?[board.practiceKey] = result
            state.sawPreparation(displayed, at: result.submitted)
        }) else { throw LabError.changed }
        revision = library.practiceChangeNumber
        turn.check = answer
        current = turn
    }
}

private extension Practice {
    mutating func sawPreparation(_ boards: [Position], at now: Date) {
        if measurements == nil { measurements = ObservationLog() }
        for board in boards { measurements?.studyView(nil, board: board, at: now) }
    }
}
#endif
