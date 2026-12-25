import Foundation

public enum TodayContinuation: Sendable {
    case ending(LabSuggestion)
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
    func continuation(after session: PracticeSet, linked: Set<String>, engineAvailable: Bool,
                      range: ClosedRange<Int>, store: ReferencePuzzleStore = .shared,
                      includeEndgames: Bool = false) async -> TodayContinuation? {
        guard practice.completed(session), lab.current == nil else { return nil }
        let worker = Task.detached(priority: .utility) { [games, analyses, practice] () -> TodayContinuation? in
            let now = Date.now
            var study: LabSuggestion?
            if includeEndgames {
                let book = practice.lab
                let index = games.indexed
                let boards = Set(session.items.compactMap { Decision($0, library: index)?.position.referenceKey })
                func available(_ seed: LabExercise) -> Bool {
                    !boards.contains(seed.line.board.referenceKey) && (seed.source.collection.map(linked.contains) ?? true)
                        && (seed.line.board.smallEnding || engineAvailable) && seed.valid
                        && seed.eligible(in: games, practice: practice, analyses: analyses)
                }
                if let due = book.due(at: now).first(where: available) {
                    return .ending(LabSuggestion(exercise: due, selection: .due, relatedTo: nil))
                }
                let seen = book.seenPositions
                study = book.catalog?.entries.first {
                    !$0.heldBack && $0.seed.savedByPlayer == true && !seen.contains($0.seed.line.key) && available($0.seed)
                }.map { LabSuggestion(exercise: $0.seed, selection: .chosen, relatedTo: nil) }
                if let study, session.items.contains(where: { Decision($0, library: index)?.position.labEnding == true }) {
                    return .ending(study)
                }
            }
            guard !Task.isCancelled else { return nil }
            if !PersonalPuzzles(games: games, analyses: analyses, practice: practice, now: now,
                                excluding: session.items).items.isEmpty ||
                !MixedDeck(games: games, analyses: analyses, practice: practice, now: now,
                           excluding: session.items).items.isEmpty { return .mix }
            if let history = try? await store.exposure(games: games, practice: practice),
               let counts = try? await store.reserveCounts(excluding: history, range: range),
               !counts.ready.isEmpty { return .mix }
            return study.map { .ending($0) } ?? .similar
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, practice.completed(session), lab.current == nil else { return nil }
        return result
    }
}
