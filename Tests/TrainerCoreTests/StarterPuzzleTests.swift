import Foundation
import Testing
@testable import TrainerCore

struct StarterPuzzleTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var file: URL { folder.appendingPathComponent("reference.sqlite") }
    var store: ReferencePuzzleStore { ReferencePuzzleStore(file: file, includeStarters: true) }

    @Test func packagedProofsHaveLegalLinesAndDistinctSources() async throws {
        let examples = try await store.starterPuzzles().values
        #expect(examples.count == 1_966)
        var games = Set<String>(), puzzles = Set<String>()
        var ratings = [ExampleSkill: [Int]]()
        for row in examples {
            let puzzle = row.puzzle
            let origin = try #require(puzzle.origins.first)
            let label = try #require(row.skills.first)
            let rating = try #require(row.rating)
            ratings[label, default: []].append(rating)
            let source = try #require(row.game)
            #expect(puzzles.insert(origin.label).inserted && games.insert(source).inserted)
            #expect(origin.digest == "aed98374d5c2d043b5044cd4b165a13c67bd95597fafcea59449537235a9e533")
            #expect(puzzle.engine == "Stockfish 19" && puzzle.first == nil && !puzzle.retired)
            #expect(row.skills.count == 1 && row.solution?.first == puzzle.proof.best)
            let answer = try #require(puzzle.proof.choices.first)
            #expect(answer.comparisonBudgets == MixedSearch.budgets)
            if let motif = label.motif, motif.materialTactic {
                #expect(TacticalOpportunity.confirmed(motif, history: puzzle.line, assessment: answer) != nil)
            }
        }
        for skill in ExampleSkill.allCases {
            let values = try #require(ratings[skill])
            #expect(values.count == (skill == .defense ? 166 : 300))
            #expect(values.contains { (1000...1600).contains($0) })
            #expect(values.contains { $0 < 1100 })
            #expect(values.contains { $0 > 1600 })
        }
    }

    @Test @MainActor func emptyLibraryCanStartOfflineAndResumeAfterUpgrade() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(), reference = store
        let original = folder.appendingPathComponent("old.sqlite")
        await library.open(file: original)
        let preview = try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: false,
                                 linked: [], engineAvailable: false, range: 1000...1600, store: reference))
        #expect(preview.count > 0 && preview.daily?.first.slot.kind == .reference)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try #require(await library.beginToday(preview))
        let before = try #require(library.practice.daily)
        try #require(try await library.nextToday(before, linked: [], engineAvailable: false,
                                                range: 1000...1600, store: reference))
        let id = before.nextID
        let first = try #require(try await reference.dailyReference(id)?.invitation)
        let board = first.example.puzzle.board
        try await reference.displayDailyReference(id)
        try await reference.removeImportedExamples()
        // An already reserved turn must not depend on a future app bundle.
        let copy = folder.appendingPathComponent("copy.sqlite")
        try FileManager.default.copyItem(at: file, to: copy)
        let reopened = ReferencePuzzleStore(file: copy)
        let restored = try #require(try await reopened.dailyReference(id)?.invitation)
        #expect(first.example.id == restored.example.id)
        let solution = try #require(restored.example.solution)
        let frames = try #require(board.replay(solution))
        for ply in stride(from: 0, to: frames.count, by: 2) {
            let grade = try await reopened.playExample(restored, at: ply, move: frames[ply].move)
            #expect(grade == (ply == frames.count - 1 ? .solved : .reply))
        }
        #expect(try await reopened.difficulty().graded == 1)
        #expect(try await reopened.exampleResults().results[first.skill]?.solved == 1)
        #expect(library.practice.attempts.isEmpty && library.practice.schedule.isEmpty)
    }

    @Test func importsShareExposureWithoutChangingRefillOrCountingTwice() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = store
        let abandoned = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await store.starterPuzzles()
        }
        await #expect(throws: CancellationError.self) { try await abandoned.value }
        #expect(await store.starters == nil)
        var history = try ReferenceExposure(games: [], practice: Practice())
        let range = 1000...1600
        let empty = try await store.reserveCounts(excluding: history, range: range)
        #expect(empty.ready.isEmpty)
        let before = try await store.exampleSummary(excluding: history, source: .lichess)
        let rows = try await store.starterPuzzles()
        let groups = Dictionary(grouping: rows.values, by: { $0.rating })
        var row = try #require(groups.values.first { $0.count == 1 && range.contains($0.first?.rating ?? 0) }?.first)
        let rating = try #require(row.rating)
        let key = try #require(row.skills.first)
        let count = try #require(before.available[key])
        let game = try #require(row.game)
        history.linkedGames.insert(game)
        #expect(try await store.exampleSummary(excluding: history).available[key] == count - 1)
        history.linkedGames.remove(game)
        row = UnfamiliarExample(puzzle: row.puzzle, skills: row.skills, attack: row.attack,
                                 rating: row.rating, game: "lichess/ABCDEFGH", solution: row.solution)
        try await store.cache(row)
        #expect(try await store.exampleSummary(excluding: history).available[key] == count)
        #expect(try await store.reserveCounts(excluding: history, range: range).ready[key] == 1)
        history.linkedGames.insert(game)
        #expect(try await store.exampleSummary(excluding: history).available[key] == count - 1)
        history.linkedGames.remove(game)
        let invitation = try #require(try await store.invite(key, focus: nil, excluding: history, source: .lichess,
                                                             range: rating...rating))
        #expect(invitation.example.id == row.id && invitation.example.game == row.game)
        try await store.removeImportedExamples()
        #expect(try await store.exampleSummary(excluding: history).available[key] == count - 1)
    }
}
