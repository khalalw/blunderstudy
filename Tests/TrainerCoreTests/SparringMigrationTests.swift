import Foundation
import Testing
@testable import TrainerCore

struct SparringMigrationTests {
    @Test(arguments: [false, true])
    func newGamesUseCurrentSessionAndPrivacyTags(firstTurnFlag: Bool) throws {
        let id = UUID()
        let date = Date(timeIntervalSince1970: 1_735_689_590)
        var line = try LabLine(start: Position())
        if !firstTurnFlag { line.append(try #require(line.board.parse("e4"))) }
        let control = try #require(SparringTimeControl(base: 600, increment: 0))
        let item = try LibraryGame.sparring(line: line, plies: line.moves.count, side: .white,
            opponent: "Maia", level: 1500, coached: false, assisted: false, ending: .flagged(line.board.turn),
            id: id, started: date, finished: date.addingTimeInterval(605), control: control,
            clocks: firstTurnFlag ? [] : [59_500], localOnly: true)
        let game = try #require(PGN.parse(item.game.raw).games.first)
        #expect(game.tags["Event"] == "Blunderstudy Sparring")
        #expect(game.tags["BlunderstudySparring"] == id.uuidString)
        #expect(game.tags["BlunderstudyLocalOnly"] == "yes")
        #expect(item.isSparring && item.requiresLocalAnalysis)
    }

    @MainActor @Test func schema20PreservesUntimedSparringAndProtectsFirstTurnFlags() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Library.sqlite")

        // Freeze a legacy game independently of the current writer.
        let raw = Data("""
        [Event "Archive Edition Sparring"]
        [Site "Local"]
        [White "You"]
        [Black "Maia"]
        [Result "0-1"]
        [TimeControl "-"]
        [Termination "Resignation"]
        [OriginalSparring "0DC025A2-E449-4C12-8F83-04C60ED6C68C"]
        [OriginalLocalOnly "yes"]

        1. e4 c5 0-1
        """.utf8)
        let date = Date(timeIntervalSince1970: 1_735_689_590)
        let game = try #require(PGN.parse(raw).games.first)
        let old = LibraryGame(game: game, side: .white, imported: date)
        let exercise = Exercise.game(old.id, 0)
        var practice = Practice()
        practice.scheduleReview(exercise, days: 3)
        let due = try #require(practice.dueDate(exercise))
        let store = try LocalStore(file: file)
        try store.save(adding: [old.record], practice: JSONEncoder().encode(practice), revision: 0)
        // The table layouts are identical. Only the reader contract changes.
        try Connection.transaction(path: file.path) { try $0.run("PRAGMA user_version = 20") }
        let original = try store.snapshot()
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && !library.temporary && library.problem == nil)
        #expect(library.changeNumber == original.revision + 1)
        #expect(throws: StorageError.self) { try store.checkpoint([], revision: original.revision) }
        #expect(library.games.first?.isSparring == true)
        #expect(library.games.first?.requiresLocalAnalysis == true)
        #expect(library.games.first?.timeControl == "Untimed")
        #expect(library.games.first?.record == old.record)
        #expect(library.practice.dueDate(exercise) == due)

        let control = try #require(SparringTimeControl(base: 600, increment: 0))
        let flag = try LibraryGame.sparring(line: LabLine(start: Position()), plies: 0,
            side: .white, opponent: "Maia", level: 1500, coached: false, assisted: false,
            ending: .flagged(.white), id: UUID(), started: date, finished: date.addingTimeInterval(600),
            control: control)
        try library.saveSparring(flag)
        let reopened = Library()
        await reopened.open(file: file)
        try #require(reopened.ready && !reopened.temporary && reopened.problem == nil)
        #expect(reopened.gamesByID[old.id]?.record == old.record)
        #expect(reopened.gamesByID[flag.id]?.record == flag.record)
        #expect(!reopened.hasQueuedAnalysis)
        #expect(reopened.practice.dueDate(exercise) == due)

        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-v21-") }
        try #require(backups.count == 1)
        try Connection.transaction(path: backups[0].path) { db in
            #expect(try db.number("PRAGMA user_version") == 20)
            let saved = try LocalStore.snapshot(db, recover: false)
            #expect(saved.games == original.games && saved.revision == original.revision)
            #expect(saved.rawPractice == original.rawPractice)
        }
        try Connection.transaction(path: file.path) { db in
            #expect(try db.number("PRAGMA user_version") >= 21)
            // Simulate opening the upgraded file with a reader one version behind.
            try db.run("PRAGMA user_version = \(LocalStore.schemaVersion + 1)")
        }
        #expect(throws: StorageError.self) { _ = try LocalStore(file: file) }
        #expect(throws: StorageError.self) { try store.checkpoint([], revision: reopened.changeNumber) }
    }
}
