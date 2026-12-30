import Foundation
import Testing
@testable import TrainerCore

struct ArchiveTests {
    private let pgn = """
    [White "Light"]
    [Black "Dark"]
    [Link "https://www.chess.com/game/live/12345"]
    [TimeControl "600+5"]
    [UTCDate "2025.01.01"]
    [UTCTime "00:00:00"]

    1.e4 {[%clk 0:09:59]} e5 2.Nf3 Nc6 1-0
    """

    private var row: [String: Any] {
        ["white": ["username": "light", "result": "win"],
         "black": ["username": "dark", "result": "resigned"],
         "rules": "chess", "url": "https://www.chess.com/game/live/12345",
         "time_control": "600+5", "end_time": 1735689660, "rated": true, "pgn": pgn,
         "fen": "r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3"]
    }

    private func archive(_ rows: [Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["games": rows])
    }

    @Test func rejectsContradictionsAndContinues() throws {
        let changes: [[String: Any]] = [
            ["status": "playing"], ["rules": "chess960"], ["end_time": 0], ["end_time": 12345678900],
            ["start_time": 1735689760], ["url": "https://www.chess.com/game/live/12346"],
            ["white": ["username": "other", "result": "win"]],
            ["black": ["username": "dark", "result": "checkmated"]],
            ["black": ["username": "dark", "result": "win"]],
            ["black": ["username": "dark", "result": "aborted"]],
            ["fen": Position().fen], ["time_control": "600"], ["pgn": pgn + "\n\n1.e4 *"]
        ]
        var bad: [Any] = changes.map { row.merging($0) { _, value in value } }
        bad.append(NSNull())
        let report = try ChessArchive.parse(archive(bad + [row]))
        #expect(report.errors.count == bad.count)
        #expect(report.games.map(\.raw) == [Data(pgn.utf8)])
        #expect(throws: StorageError.self) { try ChessArchive.parse(Data("{}".utf8)) }
    }

    @Test func validatesBothStoredArchiveSourcesAndKeepsTheFilePGN() throws {
        // Without a final FEN, the move comparison itself must reject a different legal line.
        var sourceRow = row
        sourceRow["fen"] = nil
        let report = try ChessArchive.parse(archive([sourceRow]))
        let game = try #require(report.games.first)
        let metadata = try #require(game.archive)
        let edited = "[Event \"Annotated\"]\n" + pgn.replacingOccurrences(of: "0:09:59", with: "0:09:58")
        let other = try #require(PGN.parse(Data(edited.utf8)).games.first)
        func check(_ source: String, id: String? = nil, hasFile: Bool = true, received: Date? = nil,
                   accepted: Bool) throws {
            var entry = StoredGame(id: id ?? game.id, raw: game.raw, imported: metadata.finish, side: .white)
            entry.archive = hasFile ? nil : metadata
            entry.sync = SyncLink(archive: metadata, raw: Data(source.utf8),
                                  received: received ?? metadata.finish, hasFile: hasFile)
            var snapshot = LocalStore.Snapshot(revision: 0)
            snapshot.games = [entry]
            let games = try Library.validated(&snapshot).0
            #expect(games.map(\.record) == (accepted ? [entry] : []))
            #expect(snapshot.damagedGames == Set(accepted ? [] : [entry.id]))
            #expect(games.allSatisfy { $0.game.tags == game.tags && $0.game.clocks == game.clocks })
        }

        // The provider ID and moves match even when a file and export have different bytes.
        for source in [pgn, edited] {
            try check(source, accepted: true)
            try check(source, id: game.legacyFingerprint, accepted: true)
            try check(source, id: other.legacyFingerprint, accepted: false)
            try check(source, id: "chesscom-live-12346", accepted: false)
            try check(source, received: metadata.finish.addingTimeInterval(-1), accepted: false)
        }
        try check(pgn, hasFile: false, accepted: true)
        try check(pgn + "\n", hasFile: false, accepted: false)
        try check(String(pgn.dropLast(3)), accepted: false)
        try check(pgn + "\n\n1.e4 *", accepted: false)
        try check(pgn + "\n\n1.e4 e5 1-0", accepted: false)
        try check(pgn.replacingOccurrences(of: "Nf3", with: "Bc4"), accepted: false)
        try check(pgn.replacingOccurrences(of: "600+5", with: "600+3"), accepted: false)
        try check(pgn.replacingOccurrences(of: "12345", with: "12346"), accepted: false)
    }

    @MainActor @Test func archiveRestoresAndDeduplicatesAcrossFormats() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let database = dir.appendingPathComponent("Library.sqlite")
        let file = dir.appendingPathComponent("archive.json")
        let library = Library()
        await library.open(file: database)
        try archive([row, row]).write(to: file)
        await library.reviewImport(file)
        let batch = try #require(library.pending)
        #expect(batch.duplicates == 1)
        #expect(batch.matching("", fallback: .white).isEmpty)
        #expect(batch.matching("unmatched", fallback: .white).isEmpty)
        let selected = batch.matching("DARK", fallback: .white)
        library.confirmImport(selected, analyze: true)
        let next = Library()
        await next.open(file: database)
        let item = try #require(next.games.first)
        #expect(item.side == .black)
        #expect(item.game.fromArchive)
        #expect(item.game.raw == Data(pgn.utf8))
        #expect(item.game.clocks.first == "0:09:59")
        #expect(item.game.startedAt == Date(timeIntervalSince1970: 1735689600))
        #expect(item.game.finishedAt == Date(timeIntervalSince1970: 1735689660))
        let analyses = [item.id: try confirmedPracticeAnalysis(item, at: 3)]
        #expect(next.practice.queue(personal: true, library: next.games, minutes: 10,
                                    now: item.imported, analyses: analyses) == [.game(item.id, 3)])
        #expect(MaterialPool(item).rated == "Rated tag")
        #expect(MaterialPool(item).control == "600+5")
        #expect(next.hasQueuedAnalysis)
        #expect(ImportBatch(report: PGN.parse(Data(pgn.utf8)), existing: next.games).duplicates == 1)
        await next.reviewImport(file)
        #expect(next.pending?.duplicates == 2)
        #expect(next.pending?.games.isEmpty == true)
        var conflict = row
        conflict["rated"] = false
        let changed = ImportBatch(report: try ChessArchive.parse(archive([conflict])), existing: next.games)
        #expect(changed.issues.count == 1)
        #expect(changed.games.isEmpty)
    }
}

extension ArchiveTests {
    @Test func numericArchiveRequiresMatchingPGNUUID() throws {
        let id = "abcde012-3456-4789-a123-456789abcdef"
        var data = row
        data["uuid"] = id
        let text = pgn.replacingOccurrences(of: "live/12345", with: "live/" + id)
        data["pgn"] = text
        let report = try ChessArchive.parse(archive([data]))
        let game = try #require(report.games.first)
        #expect(game.id == "chesscom-live-" + id)
        #expect(game.raw == Data(text.utf8))
        data["uuid"] = UUID().uuidString
        #expect(try ChessArchive.parse(archive([data])).games.isEmpty)
        data["uuid"] = id
        data["url"] = "https://www.chess.com/game/daily/12345"
        #expect(try ChessArchive.parse(archive([data])).games.isEmpty)
        data["url"] = "https://example.org/game/live/12345"
        #expect(try ChessArchive.parse(archive([data])).games.isEmpty)
    }

    @MainActor @Test func legacyUUIDFileKeepsItsPracticeKeyAfterSync() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("Library.sqlite")
        let uuid = "abcde012-3456-4789-a123-456789abcdef"
        let text = pgn.replacingOccurrences(of: "live/12345", with: "live/" + uuid)
        var data = row
        data["uuid"] = uuid
        data["pgn"] = text
        let report = try ChessArchive.parse(archive([data]))
        let game = try #require(report.games.first)
        let old = StoredGame(id: game.legacyFingerprint, raw: game.raw, imported: .now, side: .white)
        let store = try LocalStore(file: db)
        var practice = Practice()
        let review = Exercise.game(old.id, 2)
        practice.scheduleReview(review, days: 1)
        try store.save(adding: [old], practice: JSONEncoder().encode(practice), revision: 0)
        let library = Library()
        await library.open(file: db)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        try library.merge([item], fromSync: true, analyze: true, state: library.syncState)
        let restored = Library()
        await restored.open(file: db)
        #expect(restored.games.count == 1 && restored.games.first?.synced == true)
        #expect(restored.analyses[old.id]?.state == .queued)
        #expect(restored.practice.reviewList == [review])
        #expect(Decision(review, library: restored.games) != nil)
    }
}
