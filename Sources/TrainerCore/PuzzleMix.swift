import Foundation

/// The mix controls presentation order only. Each turn stays in its own
/// practice system, including its normal grading and exposure bookkeeping.
public enum MixTurn: Sendable {
    case personal(UUID, Exercise)
    case unfamiliar(ExampleInvitation)
}

/// A shuffled draw can include several reference pools ahead of the first
/// eligible personal turn. Only Next may reserve one of the reference rows.
public struct MixPreview: Sendable {
    package struct Request: Equatable, Sendable {
        fileprivate var snapshot: PracticeSnapshot
        fileprivate let store: ObjectIdentifier
        fileprivate let previous: [Exercise]
        fileprivate let range: ClosedRange<Int>
    }

    fileprivate var request: Request
    fileprivate let prepared: Date
    fileprivate let expires: Date
    fileprivate let pools: [MixPool]
    let personal: PracticeSet?
    fileprivate let history: ReferenceExposure?
    fileprivate let candidates: ExampleCandidates?
}

private enum MixPool: CaseIterable, Sendable {
    case personal, practical, lichess, collection

    var source: ExampleSource? {
        switch self {
        case .personal, .practical: nil
        case .lichess: .lichess
        case .collection: .collection
        }
    }

    func choose(games: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                excluding previous: [Exercise], now: Date) async -> PracticeSet? {
        guard !Task.isCancelled else { return nil }
        var draft = practice
        draft.finish()
        switch self {
        case .personal:
            draft.startPuzzles(PersonalPuzzles(games: games, analyses: analyses, practice: draft,
                                                now: now, excluding: previous), count: 1)
        case .practical:
            draft.startMixed(MixedDeck(games: games, analyses: analyses, practice: draft, now: now,
                                       excluding: previous, mode: .practical), count: 1)
        case .lichess, .collection:
            return nil
        }
        return draft.active
    }
}

extension Library {
    private enum MixError: LocalizedError {
        case changed
        var errorDescription: String? { "Practice changed while choosing a position. Try again." }
    }

    package func mixRequest(excluding previous: [Exercise], range: ClosedRange<Int>,
                            store: ReferencePuzzleStore = .shared) -> MixPreview.Request? {
        guard ready, busy == nil, practice.daily == nil, practice.confidencePrompt == nil else { return nil }
        if let set = practice.active {
            guard set.current == previous.last, set.puzzleSet != nil || set.mixed != nil,
                  practice.answer != nil, set.run?.pending == nil else { return nil }
        }
        return .init(snapshot: practiceSnapshot, store: ObjectIdentifier(store), previous: previous, range: range)
    }

    package func prepareMix(_ request: MixPreview.Request, store: ReferencePuzzleStore = .shared,
                            now: Date = .now) async -> MixPreview? {
        func current() -> Bool {
            !Task.isCancelled && request == mixRequest(excluding: request.previous, range: request.range, store: store)
        }
        var pools = MixPool.allCases.shuffled()
        var personal: PracticeSet?
        var history: ReferenceExposure?
        var candidates: ExampleCandidates?
        // Stop at the first likely match. Reference inventory can change
        // independently, so recheck those pools in the original order on Next.
        for pool in pools {
            guard current() else { return nil }
            if let source = pool.source {
                if history == nil {
                    history = try? await store.exposure(games: games, practice: practice)
                    guard current() else { return nil }
                    if let history {
                        candidates = try? await store.prepareExamples(excluding: history, range: request.range)
                    }
                }
                if candidates?.hasExamples(from: source) == true { break }
            } else {
                personal = await pool.choose(games: games, analyses: analyses, practice: practice,
                                             excluding: request.previous, now: now)
                if personal != nil { break }
                pools.removeAll { $0 == pool }
            }
        }
        guard current() else { return nil }
        return MixPreview(request: request, prepared: now, expires: practice.nextReviewChange(after: now),
                          pools: pools, personal: personal, history: history, candidates: candidates)
    }

    public func drawMix(excluding previous: [Exercise], range: ClosedRange<Int>,
                        store: ReferencePuzzleStore = .shared, prepared: MixPreview? = nil) async throws -> MixTurn? {
        try Task.checkCancellation()
        finishPendingWrite()
        guard ready, busy == nil, practice.active == nil, practice.daily == nil else { throw MixError.changed }
        let snapshot = practiceSnapshot
        func check() throws {
            try Task.checkCancellation()
            guard snapshot == practiceSnapshot, busy == nil, practice.active == nil, practice.daily == nil else { throw MixError.changed }
        }
        let now = Date.now
        let preview = prepared.flatMap {
            $0.request == mixRequest(excluding: previous, range: range, store: store) &&
            $0.prepared <= now && now < $0.expires ? $0 : nil
        }
        var history = preview?.history
        var storageError: Error?
        // Re-roll each turn. A fixed rotation would tell the player when to
        // look for a tactic. Reserve only the position we will actually show.
        for pool in preview?.pools ?? MixPool.allCases.shuffled() {
            try check()
            if let source = pool.source {
                do {
                    if history == nil { history = try await store.exposure(games: games, practice: practice) }
                    try check()
                    guard let history else { continue }
                    let turn = try await store.invite(nil, focus: nil, excluding: history,
                                                      source: source, range: range, prepared: preview?.candidates)
                    try check()
                    if let turn { return .unfamiliar(turn) }
                } catch {
                    try check()
                    storageError = error
                }
                continue
            }
            let next: PracticeSet?
            if let personal = preview?.personal { next = personal }
            else {
                next = await pool.choose(games: games, analyses: analyses, practice: practice,
                                         excluding: previous, now: .now)
            }
            try Task.checkCancellation()
            finishPendingWrite()
            try check()
            guard let set = next, let id = set.puzzleSet ?? set.mixed, let exercise = set.current else { continue }
            guard edit({ $0.active = set }) else { throw MixError.changed }
            return .personal(id, exercise)
        }
        if let storageError { throw storageError }
        return nil
    }

    @discardableResult
    public func finishMixTurn(_ id: UUID) -> Bool {
        var preview: MixPreview?
        return finishMixTurn(id, prepared: &preview)
    }

    package func finishMixTurn(_ id: UUID, prepared: inout MixPreview?) -> Bool {
        guard let set = practice.active, (set.puzzleSet ?? set.mixed) == id,
              practice.confidencePrompt == nil, set.run?.pending == nil else { return false }
        // Closing the answered set changes only its active state and the
        // observation's closed marker. Accept no other intervening writes.
        let finished = edit { next in
            if prepared?.request.snapshot != practiceSnapshot { prepared = nil }
            next.finish()
        }
        if finished { prepared?.request.snapshot = practiceSnapshot }
        return finished
    }
}
