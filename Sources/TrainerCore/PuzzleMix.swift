import Foundation

/// The mix controls presentation order only. Each turn stays in its own
/// practice system, including its normal grading and exposure bookkeeping.
public enum MixTurn: Sendable {
    case personal(UUID, Exercise)
    case unfamiliar(ExampleInvitation)
}

extension Library {
    private enum MixError: LocalizedError {
        case changed
        var errorDescription: String? { "Practice changed while choosing a position. Try again." }
    }

    private enum Pool: CaseIterable { case personal, practical, lichess, collection }

    public func drawMix(excluding previous: [Exercise], range: ClosedRange<Int>,
                        store: ReferencePuzzleStore = .shared) async throws -> MixTurn? {
        guard ready, busy == nil, practice.active == nil, practice.daily == nil else { throw MixError.changed }
        let snapshot = changeNumber
        func check() throws {
            try Task.checkCancellation()
            guard snapshot == changeNumber, busy == nil, practice.active == nil, practice.daily == nil else { throw MixError.changed }
        }
        var history: ReferenceExposure?
        var storageError: Error?
        // Re-roll each turn. A fixed rotation would tell the player when to
        // look for a tactic. Reserve only the position we will actually show.
        for pool in Pool.allCases.shuffled() {
            try check()
            switch pool {
            case .personal, .practical:
                let worker = Task.detached(priority: .userInitiated) { [games, analyses, practice] in
                    var next = practice
                    if pool == .personal {
                        next.startPuzzles(PersonalPuzzles(games: games, analyses: analyses, practice: practice,
                                                          excluding: previous), count: 1)
                    } else {
                        next.startMixed(MixedDeck(games: games, analyses: analyses, practice: practice,
                                                  excluding: previous, mode: .practical), count: 1)
                    }
                    return next.active
                }
                let next = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                try check()
                guard let set = next, let id = set.puzzleSet ?? set.mixed, let exercise = set.current else { continue }
                guard edit({ $0.active = set }) else { throw MixError.changed }
                return .personal(id, exercise)
            case .lichess, .collection:
                do {
                    if history == nil { history = try await store.exposure(games: games, practice: practice) }
                    try check()
                    guard let history else { continue }
                    let turn = try await store.invite(nil, focus: nil, excluding: history,
                                                      source: pool == .lichess ? .lichess : .collection, range: range)
                    try check()
                    if let turn { return .unfamiliar(turn) }
                } catch {
                    try check()
                    storageError = error
                }
            }
        }
        if let storageError { throw storageError }
        return nil
    }

    @discardableResult
    public func finishMixTurn(_ id: UUID) -> Bool {
        guard let set = practice.active, (set.puzzleSet ?? set.mixed) == id,
              practice.confidencePrompt == nil, set.run?.pending == nil else { return false }
        return edit { $0.finish() }
    }
}
