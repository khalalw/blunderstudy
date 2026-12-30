#if os(macOS)
import CSQLite
import Foundation
import Testing
@testable import TrainerCore

struct PuzzleArchiveTests {
    private let fixture = UnfamiliarTests()
    private var file: URL { fixture.folder.appendingPathComponent("source.sqlite") }
    private var destination: URL { fixture.folder.appendingPathComponent("copy.sqlite") }

    private func attached<T>(_ file: URL, _ operation: (Connection) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: fixture.folder, withIntermediateDirectories: true)
        return try Connection.open(path: ":memory:", flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) { db in
            try db.run("ATTACH DATABASE ? AS puzzleStore", key: file.path)
            return try db.transaction(operation)
        }
    }

    private func copy(_ practice: Practice = Practice()) throws -> ReferencePuzzleStore {
        let archive = try attached(file, PuzzleArchive.read)
        let data = try JSONEncoder().encode(archive)
        let decoded = try JSONDecoder().decode(PuzzleArchive.self, from: data)
        try decoded.validate(for: practice)
        try attached(destination) { db in
            try decoded.replace(in: db)
            #expect(try PuzzleArchive.read(db) == archive)
        }
        return ReferencePuzzleStore(file: destination)
    }

    @Test func emptyStoreReplacesExistingRowsWithoutTouchingMain() async throws {
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let empty = try attached(file, PuzzleArchive.read)
        let store = ReferencePuzzleStore(file: destination)
        _ = try await store.expose(Position())
        try attached(destination) { db in
            try db.run("CREATE TABLE main.seen(id TEXT)")
            try db.run("INSERT INTO main.seen VALUES ('kept')")
            try empty.replace(in: db)
            #expect(try db.number("SELECT COUNT(*) FROM main.seen") == 1)
            #expect(try PuzzleArchive.read(db) == empty)
        }
        #expect(try await store.load().seen.isEmpty)
    }

    @Test func combinationResumesWithFirstAttemptAndFeedbackAfterRemoval() async throws {
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = ReferencePuzzleStore(file: file)
        let (_, puzzle) = try await fixture.prepareQueenSacrifice(store)
        var daily = DailySession(minutes: 5, count: 1, samples: false, seed: 0)
        daily.slot = DailySlot(kind: .reference, due: false, reason: "", use: DailyUse(skill: .mate), skill: .mate)
        var practice = Practice()
        practice.daily = daily
        // Today commits its ID before reserving the example in the other store.
        try attached(file, PuzzleArchive.read).validate(for: practice)
        let history = try ReferenceExposure(games: [], practice: practice)
        let turn = try #require(try await store.invite(.mate, focus: nil, excluding: history, source: .lichess,
                                                     range: 1000...1600, turnID: daily.nextID))
        daily.current = .reference(turn.id)
        daily.slot?.use.board = puzzle.board.practiceKey
        practice.daily = daily
        let wrong = try #require(puzzle.board.parse("h6f5"))
        _ = try await store.playExample(turn, at: 0, move: wrong)
        let event = try #require(try await store.recordExampleFeedback(turn))
        _ = try await store.playExample(turn, at: 0, move: puzzle.solution)
        let restored = try copy(practice)
        let saved = try #require(try await restored.dailyReference(turn.id))
        #expect(saved.cursor.ply == 2 && saved.cursor.retry)
        #expect(try await restored.pendingExampleFeedback() == [event])
        #expect(try attached(file, PuzzleArchive.read).count == 1)
        try await store.removeImportedExamples()
        #expect(throws: StorageError.self) { try attached(file, PuzzleArchive.read).validate(for: practice) }
        let removed = try copy()
        #expect(try await removed.pendingExampleFeedback() == [event])
        #expect(try await removed.exampleResults().results[.mate]?.attempted == 1)
        let replacement = PuzzleRow(id: "New", fen: puzzle.line.boards[0].fen,
                                    moves: ["a4a3", "h6f5"], rating: 1200, themes: "fork",
                                    url: "", digest: fixture.digest, row: 2)
        try await store.cache(#require(try replacement.publishedExample()))
        let reimported = try copy()
        #expect(try await reimported.exampleResults().results[.mate]?.attempted == 1)
        #expect(throws: StorageError.self) { try attached(file, PuzzleArchive.read).validate(for: practice) }
    }

    @Test func repeatedVisitsAndPendingReviewKeepTheirOrderAndRevision() async throws {
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = ReferencePuzzleStore(file: file)
        let (candidate, puzzle) = try await fixture.prepareQueenSacrifice(store)
        try await store.finish(candidate, puzzle: puzzle)
        let saved = try #require(try await store.load().puzzles.first)
        let missed = try await store.answer(saved, move: nil, result: nil, blind: true)
        let due = try #require(missed.due)
        let prior = UUID()
        _ = try await store.beginDue(missed, turnID: prior, now: due)
        let next = try await store.answer(missed, move: nil, result: nil, blind: false, now: due, turnID: prior)
        var daily = DailySession(minutes: 5, count: 1, samples: false, seed: 0)
        daily.slot = DailySlot(kind: .reference, due: true, reason: "", use: DailyUse(board: puzzle.board.practiceKey),
                               referenceKey: puzzle.id)
        daily.current = .reference(daily.nextID)
        var practice = Practice()
        practice.daily = daily
        #expect(throws: StorageError.self) { try attached(file, PuzzleArchive.read).validate(for: practice) }
        _ = try await store.beginDue(next, turnID: daily.nextID, now: #require(next.due))
        try await store.submitDailyReference(daily.nextID, move: #require(puzzle.solution))
        let restored = try copy(practice)
        let review = try #require(try await restored.dailyReference(daily.nextID))
        #expect(review.cursor.pending == puzzle.best && review.puzzle.revision == next.revision)
        #expect(try attached(file, PuzzleArchive.read).count == 2)
        try attached(file) { try $0.run("DELETE FROM puzzleStore.visits WHERE rowid=1") }
        #expect(throws: StorageError.self) { try attached(file, PuzzleArchive.read).validate(for: practice) }
    }

    @Test func refusesUnknownSchemaAndDamagedProofs() async throws {
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = ReferencePuzzleStore(file: file)
        _ = try await fixture.prepareQueenSacrifice(store)
        try attached(file) { db in
            try db.run("CREATE TABLE puzzleStore.extra(id TEXT)")
            #expect(throws: StorageError.self) { try PuzzleArchive.read(db) }
            try db.run("DROP TABLE puzzleStore.extra")
            try db.run("UPDATE puzzleStore.examples SET record=x'FF'")
            #expect(throws: (any Error).self) { try PuzzleArchive.read(db).validate(for: Practice()) }
        }
    }
}
#endif
