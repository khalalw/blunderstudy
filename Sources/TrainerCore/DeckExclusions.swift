import Foundation

/// A single draw, keyed by position so an equivalent board in another game stays hidden.
/// Mixed practice counts qualified positions before applying temporary holds, but never
/// counts positions retired because a second answer was verified.
struct DeckExclusions {
    let schedule: [Exercise: Practice.Reminder]
    let familyHolds: Set<Exercise>
    let excludedGames: Set<String>
    let retiredBoards: Set<String>
    let blockedBoards: Set<String>

    init(_ practice: Practice, in games: some GameLookup, at now: Date,
         excluding: [Exercise] = [], reserveEvenWhenDue: Set<Exercise> = []) {
        func key(_ exercise: Exercise) -> String? { exercise.practiceKey(in: games) }

        schedule = practice.schedule
        familyHolds = practice.familyHolds(at: now)
        excludedGames = Set(excluding.compactMap(\.gameID))
        retiredBoards = Set(practice.ambiguousPuzzles.compactMap(key))
        var blocked = retiredBoards.union(practice.labProtectedBoards)
        blocked.formUnion(familyHolds.compactMap(key))
        blocked.formUnion(excluding.compactMap(key))
        for (exercise, reminder) in schedule where reminder.due > now || reserveEvenWhenDue.contains(exercise) {
            if let board = key(exercise) { blocked.insert(board) }
        }
        blockedBoards = blocked
    }
}
