#if os(macOS)
import CryptoKit
import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct LibraryBackupTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let password = UUID().uuidString
    private var file: URL { folder.appendingPathComponent("Copy.blunderstudy") }
    private var original: URL { folder.appendingPathComponent("First/Library.sqlite") }
    private var destination: URL { folder.appendingPathComponent("Second/Library.sqlite") }
    private func references(_ store: URL) -> URL {
        store.deletingLastPathComponent().appendingPathComponent("References")
    }

    private func open(_ file: URL) async throws -> Library {
        let library = Library()
        await library.open(file: file)
        try #require(library.ready && !library.temporary)
        return library
    }

    // Permanent export from 233a1f1. Never regenerate it or update the digest.
    @Test func restoresVersion1Schema30Fixture() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try #require(Bundle.module.url(forResource: "backup-v1-schema-30",
                                                     withExtension: "blunderstudy", subdirectory: "Fixtures"))
        let bytes = try Data(contentsOf: fixture)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try #require(digest == "f4258750c8fb8e9e544990c094d9c786b8d71cfb40be6e303dadf2514580c541")

        let target = try await open(destination)
        let preview = try await target.previewBackup(from: fixture, password: "Blunderstudy v1 test fixture")
        #expect(preview.games == 2 && preview.studies == 2 && preview.attempts == 2 && preview.reviews == 2)
        #expect(target.games.isEmpty && target.practice == Practice())
        try await target.restoreBackup(preview)

        let white = StoredGame(id: "pgn-ca890e467a64020d",
                               raw: Data("[Event \"Synthetic A\"]\r\n\r\n1. e4 e5 2. Bc4 Nc6 3. Qh5 Nf6 4. Qxf7# 1-0\r\n".utf8),
                               imported: Date(timeIntervalSince1970: 1_700_000_000), side: .white)
        let black = StoredGame(id: "pgn-d0e3d1000384f9ab",
                               raw: Data("[Event \"Synthetic B\"]\n\n1. f3 e5 2. g4 Qh4# 0-1\n".utf8),
                               imported: Date(timeIntervalSince1970: 1_700_003_600), side: .black)
        let reopened = try await open(destination)
        for library in [target, reopened] {
            #expect(library.games.map(\.record) == [black, white])
            #expect(library.analyses.count == 2)
            #expect(library.analyses[white.id]?.results[6]?.assessment.bestLine == ["h5f7"])
            #expect(library.analyses[black.id]?.results[3]?.assessment.bestLine == ["d8h4"])

            let practice = library.practice
            let first = Exercise.game(white.id, 6)
            let second = Exercise.game(black.id, 3)
            try #require(practice.studies.map(\.title) == ["Attack on f7", "Queen on h4"])
            #expect(practice.studies[0].source == first)
            #expect(practice.studies[0].note == "The bishop guards f7.")
            let diagonal = practice.studies[1].nodes.first { $0.id == ["f2f3", "e7e5", "g2g4"] }
            #expect(diagonal?.note == "Weakens the diagonal.")
            #expect(practice.attempts.map(\.exercise) == [first, second])
            #expect(practice.attempts.map(\.uci) == ["h5f7", "d8h4"])
            #expect(practice.attempts.map(\.submitted.timeIntervalSince1970) == [1_700_000_600, 1_700_004_200])
            #expect(practice.reviewList == [second, first])
            #expect(practice.dueDate(first) == Date(timeIntervalSince1970: 1_701_210_200))
            #expect(practice.dueDate(second) == Date(timeIntervalSince1970: 1_700_263_400))
        }
    }

    @Test func freshMacKeepsOriginalBytesAnalysisReviewDatesAndDisconnectsProviders() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await open(original)
        let item = try ThinkingTests().timed()
        let other = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        source.confirmImport([item, LibraryGame(game: other, side: .black, imported: .now)], analyze: false)
        try #require(source.addChessAccount("Example", authorizationConfirmed: true))
        try #require(source.addLichessAccount("Example", confirmed: true))
        let before = try await open(original).games.map(\.record)
        let exercise = Exercise.game(item.id, 4)
        let move = item.game.moves[4]
        var job = GameAnalysis(item)
        let evidence = Assessment(best: move.uci, bestLine: [move.uci], playedLine: [move.uci],
                                  verdict: "Synthetic", detail: "", stable: true)
        try job.record(ReviewedMove(assessment: evidence, engine: "Synthetic", checked: .now), at: 4, in: item)
        source.checkpoint([job])
        let chapter = try Study.importing("\u{feff}[Event \"Chapter\"]\r\n\r\n1. d4 {Café} d5 *\r\n",
                                          metadata: .init(title: "Study"))
        try #require(source.edit {
            $0.notebook = [chapter]
            $0.start(items: [exercise], minutes: 5)
            _ = $0.submit(move, library: [item])
            $0.scheduleReview(exercise, days: 14)
        })
        try #require(source.practice.attempts.count == 1)
        try await source.exportBackup(to: file, password: password)
        let target = try await open(destination)
        var local = SyncAccounts()
        local.chessRetry = Date.now.addingTimeInterval(500)
        local.lichessRetry = Date.now.addingTimeInterval(200)
        try #require(target.save(target.practice, state: local))
        let preview = try await target.previewBackup(from: file, password: password)
        #expect(preview.games == 2 && preview.attempts == 1 && preview.reviews == 1 && preview.studies == 1)
        #expect(target.games.isEmpty && target.practice == Practice())
        try FileManager.default.removeItem(at: file)
        try await target.restoreBackup(preview)
        let reopened = try await open(destination)
        for library in [target, reopened] {
            #expect(library.games.map(\.record) == before)
            #expect(library.practice == source.practice)
            #expect(library.analyses[item.id]?.results[4]?.assessment == evidence)
            #expect(library.analyses[item.id]?.generation != job.generation)
            #expect(library.chessAccounts.first?.connected == false && library.lichessAccounts.first?.connected == false)
            #expect(library.chessRetryAfter == local.chessRetry && library.lichessRetryAfter == local.lichessRetry)
            #expect(library.practice.dueDate(exercise) == source.practice.dueDate(exercise))
        }
        #expect(source.chessAccounts.first?.authorized == true && source.lichessAccounts.first?.connected == true)
        #expect(reopened.edit { $0.finish() })
    }

    @Test func referencesMoveAcrossHomesAndOriginalLibraryHasRollbackCopy() async throws {
        let fixture = UnfamiliarTests()
        defer {
            try? FileManager.default.removeItem(at: fixture.folder)
            try? FileManager.default.removeItem(at: folder)
        }
        let source = try await open(original)
        let from = references(original)
        let raw = Data("\u{feff}[Event \"Game\"]\r\n\r\n1.e4 e5 1-0\r\n\r\n[Event \"Unfinished\"]\n1.d4 *\n\n[Event \"Game two\"]\n1.c4 0-1\n".utf8)
        let input = folder.appendingPathComponent("Fixture.pgn")
        try raw.write(to: input)
        let reference = try await ReferenceSource.importPGN(input, directory: from.appendingPathComponent("Collections"))
        try #require(reference.count == 2 && reference.maximumID == 3)
        try JSONEncoder().encode([reference]).write(to: from.appendingPathComponent(CollectionBackup.catalog))
        let store = ReferencePuzzleStore(file: from.appendingPathComponent("puzzles-v1.sqlite"))
        let (candidate, puzzle) = try await fixture.prepareQueenSacrifice(store)
        _ = try await store.finish(candidate, puzzle: puzzle)
        let first = try #require(try await store.load().puzzles.first)
        let missed = try await store.answer(first, move: nil, result: nil, blind: true)
        try await source.exportBackup(to: file, password: password)
        let target = try await open(destination)
        let old = try ThinkingTests().timed()
        target.confirmImport([old], analyze: false)
        let previous = try #require(target.games.first?.record)
        let into = references(destination)
        let second = ReferencePuzzleStore(file: into.appendingPathComponent("puzzles-v1.sqlite"))
        _ = try await second.expose(Position())
        let preview = try await target.previewBackup(from: file, password: password)
        #expect(preview.collections == 1 && preview.puzzleVisits == 1)
        try await target.restoreBackup(preview)
        let copy = try #require(ReferenceSource.catalog(CollectionBackup.catalogBytes(in: into)).first)
        #expect(copy.id == reference.id && copy.file.path.hasPrefix(into.path + "/"))
        #expect(try copy.originalPGN(id: 3) == reference.originalPGN(id: 3))
        #expect(try await second.load().puzzles.first?.due == missed.due)
        #expect(target.games.isEmpty)
        let dirs = try FileManager.default.contentsOfDirectory(at: destination.deletingLastPathComponent(),
                                                               includingPropertiesForKeys: nil)
        let saved = try #require(dirs.first { $0.lastPathComponent.hasPrefix("Before-restore-") })
        let rollback = try LocalStore(file: saved.appendingPathComponent("Library.sqlite"))
        #expect(try rollback.read().games == [previous])
        let restored = ReferencePuzzleStore(file: saved.appendingPathComponent("References/puzzles-v1.sqlite"))
        #expect(try await restored.load().seen.count == 1)
    }

    @Test func lateConflictRollsBackBothStoresAndRemovesOnlyNewCollections() async throws {
        let fs = FileManager.default
        defer { try? fs.removeItem(at: folder) }
        let source = try await open(original)
        let target = try await open(destination)
        let game = try ThinkingTests().timed()
        target.confirmImport([game], analyze: false)
        let into = references(destination)
        let puzzles = ReferencePuzzleStore(file: into.appendingPathComponent("puzzles-v1.sqlite"))
        _ = try await puzzles.expose(Position())
        let oldRevision = target.changeNumber
        let input = folder.appendingPathComponent("Test.pgn")
        let from = references(original)
        let collections = into.appendingPathComponent("Collections")
        var sources = [ReferenceSource]()
        for pgn in ["1.d4 d5 1-0", "1.e4 e5 0-1", "1.c4 c5 1-0"] {
            try Data(pgn.utf8).write(to: input)
            sources.append(try await ReferenceSource.importPGN(input, directory: from.appendingPathComponent("Collections")))
        }
        try JSONEncoder().encode(sources).write(to: from.appendingPathComponent(CollectionBackup.catalog))
        try await source.exportBackup(to: file, password: password)
        // One equivalent file, one new file, then a collision after the SQL writes.
        try fs.createDirectory(at: collections, withIntermediateDirectories: true)
        let existing = collections.appendingPathComponent(sources[0].file.lastPathComponent)
        try fs.copyItem(at: sources[0].file, to: existing)
        let conflict = collections.appendingPathComponent(sources[2].file.lastPathComponent)
        let sentinel = Data("Original".utf8)
        try sentinel.write(to: conflict)
        let preview = try await target.previewBackup(from: file, password: password)
        await #expect(throws: StorageError.self) { try await target.restoreBackup(preview) }
        let files = try fs.contentsOfDirectory(atPath: collections.path)
        #expect(Set(files) == [existing.lastPathComponent, conflict.lastPathComponent])
        #expect(try Data(contentsOf: conflict) == sentinel)
        #expect(try CollectionBackup.catalogBytes(in: into) == nil)
        #expect(target.canCompactHistory && target.changeNumber == oldRevision && target.restoreGeneration == 0)
        #expect(try await open(destination).games.first?.record == game.record)
        #expect(try await puzzles.load().seen.count == 1)
    }

    @Test func rejectsUnknownVersionsAndInvalidGamesBeforePreview() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await open(original)
        source.confirmImport([try ThinkingTests().timed()])
        try await source.exportBackup(to: file, password: password)
        let raw = try PortableFile.read(from: file, password: password)
        let json = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        for field in ["version", "games"] {
            var broken = json
            if field == "version" {
                broken[field] = 2
            } else {
                var games = try #require(json[field] as? [[String: Any]])
                games[0]["raw"] = Data("1.e4 *".utf8).base64EncodedString()
                broken[field] = games
            }
            let bad = folder.appendingPathComponent("\(field).blunderstudy")
            try PortableFile.write(JSONSerialization.data(withJSONObject: broken), to: bad, password: password)
            await #expect(throws: StorageError.self) { try await source.previewBackup(from: bad, password: password) }
        }
        #expect(source.canCompactHistory && source.games.count == 1)
    }

    @Test func schemaMustBeSupportedBeforeDecodingRecords() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await open(original)
        source.confirmImport([try ThinkingTests().timed()])
        try await source.exportBackup(to: file, password: password)
        let raw = try PortableFile.read(from: file, password: password)
        let current = LocalStore.schemaVersion
        let json = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        #expect(json["schemaVersion"] as? Int == current)
        let revision = source.changeNumber
        // Schema 29 predates portable backups. Schema 30 must always restore.
        for version in [current + 1, 29, 0] {
            var modified = json
            modified["schemaVersion"] = version
            // A future build can change the game type. The user must still
            // get the upgrade instruction, before decoding that new shape.
            if version > current {
                modified["version"] = "new format"
                modified["games"] = "new game structure"
            }
            let bad = folder.appendingPathComponent("Schema-\(version).blunderstudy")
            try PortableFile.write(JSONSerialization.data(withJSONObject: modified), to: bad, password: password)
            do {
                _ = try await source.previewBackup(from: bad, password: password)
                Issue.record("Unexpectedly accepted incompatible schema")
            } catch let error as StorageError {
                if version > current {
                    #expect(error.errorDescription == "Update Blunderstudy to restore this backup.")
                } else {
                    #expect(error.errorDescription?.contains("older backup") == true)
                }
            }
        }
        var missing = json
        missing.removeValue(forKey: "schemaVersion")
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(LibraryBackup.self, from: JSONSerialization.data(withJSONObject: missing))
        }
        #expect(source.canCompactHistory && source.changeNumber == revision && source.games.count == 1)
    }

    @Test func cancellationWrongPasswordStalePersonalOrPuzzleStateCannotReplaceAnything() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await open(original)
        let target = try await open(destination)
        try await source.exportBackup(to: file, password: password)
        await #expect(throws: StorageError.self) { try await target.previewBackup(from: file, password: "Incorrect password") }
        let first = try await target.previewBackup(from: file, password: password)
        let item = try ThinkingTests().timed()
        target.confirmImport([item], analyze: false)
        await #expect(throws: StorageError.self) { try await target.restoreBackup(first) }
        let second = try await target.previewBackup(from: file, password: password)
        let cancelled = Task { try await target.restoreBackup(second) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        let puzzles = ReferencePuzzleStore(file: references(destination).appendingPathComponent("puzzles-v1.sqlite"))
        _ = try await puzzles.expose(Position())
        await #expect(throws: StorageError.self) { try await target.restoreBackup(second) }
        #expect(try await puzzles.load().seen.count == 1)
        #expect(target.canCompactHistory && target.games.first?.record == item.record)
        #expect(try await open(destination).games.first?.record == item.record)
    }
}
#endif
