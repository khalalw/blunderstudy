import Foundation

public enum TodayContinuation: Sendable {
    case mix, similar
}

extension Practice {
    func completed(_ session: PracticeSet) -> Bool {
        guard let active, active.minutes > 0, active.current == nil, !active.needsMore,
              let id = active.observationID else { return false }
        return session.observationID == id && session.items == active.items && session.cursor == active.cursor
    }
}

public extension Library {
    func finishToday(_ session: PracticeSet) -> Bool {
        guard practice.completed(session) else { return false }
        return edit { $0.finish() }
    }

    // Read availability only. A draw reserves novelty and must wait for a click.
    func continuation(after session: PracticeSet, range: ClosedRange<Int>,
                      store: ReferencePuzzleStore = .shared) async -> TodayContinuation? {
        guard practice.completed(session) else { return nil }
        let worker = Task.detached(priority: .utility) { [games, analyses, practice] () -> TodayContinuation? in
            let now = Date.now
            guard !Task.isCancelled else { return nil }
            if !PersonalPuzzles(games: games, analyses: analyses, practice: practice, now: now,
                                excluding: session.items).items.isEmpty ||
                !MixedDeck(games: games, analyses: analyses, practice: practice, now: now,
                           excluding: session.items).items.isEmpty { return .mix }
            if let history = try? await store.exposure(games: games, practice: practice),
               let counts = try? await store.reserveCounts(excluding: history, range: range),
               !counts.ready.isEmpty { return .mix }
            return .similar
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, practice.completed(session) else { return nil }
        return result
    }
}
