import Foundation
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct ReferenceShelfTests {
    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func writeGame(in folder: URL, name: String) throws -> URL {
        let file = folder.appendingPathComponent("\(name).pgn")
        let text = """
            [Event "\(name)"]
            [Result "1-0"]

            1. e4 e5 1-0
            """
        try Data(text.utf8).write(to: file)
        return file
    }

    @Test func archiveSurvivesImportAndUnlinkWithoutEnteringSearch() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pgn = try writeGame(in: folder, name: "Saved")
        var archive = try await ReferenceSource.importPGN(pgn, directory: folder.appendingPathComponent("Collections"))
        archive.retained = true
        let original = try JSONEncoder().encode([archive])
        let v2 = folder.appendingPathComponent("collections-v2.json")
        let previous = folder.appendingPathComponent("collections-v2.previous.json")
        try original.write(to: v2)
        let shelf = ReferenceShelf(folder: folder)
        shelf.load()
        #expect(!shelf.catalogUnavailable)
        #expect(shelf.sources == [archive])
        #expect(shelf.collections.isEmpty && shelf.source == nil && shelf.index == nil)
        let file = try writeGame(in: folder, name: "Test")
        shelf.add([.file(file), .file(file)])
        await shelf.work?.value
        #expect(!shelf.busy)
        let added = try #require(shelf.source)
        #expect(shelf.collections == [added])
        #expect(shelf.sources.count == 2)
        #expect(try Data(contentsOf: previous) == original)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("positions-v1-\(added.id).sqlite").path))
        let saved = try Data(contentsOf: v2)
        shelf.load()
        #expect(shelf.source == added)
        #expect(await ReferenceShelf.linkedCollections(in: folder).contains(added.id))
        shelf.unlink()
        shelf.load()
        #expect(shelf.sources == [archive])
        #expect(shelf.source == nil)
        #expect(try Data(contentsOf: previous) == saved)
        #expect(await ReferenceShelf.linkedCollections(in: folder) == [archive.id])
        let retained = try #require(shelf.sources.first)
        let game = try await retained.originalGame(.reference(archive.id, 1, 1))
        #expect(game.moves.map(\.uci) == ["e2e4", "e7e5"])
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func staleAndUnreadableCatalogsCannotBeOverwritten() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try writeGame(in: folder, name: "First")
        let other = try writeGame(in: folder, name: "Second")
        let shelf = ReferenceShelf(folder: folder)
        shelf.load()
        shelf.add([.file(file)])
        await shelf.work?.value
        let stale = ReferenceShelf(folder: folder)
        stale.load()
        shelf.add([.file(other)])
        await shelf.work?.value
        let v2 = folder.appendingPathComponent("collections-v2.json")
        let saved = try Data(contentsOf: v2)
        stale.unlink()
        #expect(stale.catalogUnavailable)
        #expect(try Data(contentsOf: v2) == saved)
        let unsupported = String(decoding: saved, as: UTF8.self).replacingOccurrences(of: ".stgames", with: ".pgn")
        for damaged in [Data("broken".utf8), Data(unsupported.utf8)] {
            try damaged.write(to: v2)
            shelf.load()
            #expect(shelf.catalogUnavailable && shelf.sources.isEmpty)
            shelf.add([.file(other)])
            #expect(shelf.work == nil)
            #expect(try Data(contentsOf: v2) == damaged)
        }
    }

    @Test func immediateCancellationLeavesNoCatalog() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelf = ReferenceShelf(folder: folder)
        shelf.load()
        shelf.add([.file(try writeGame(in: folder, name: "Cancelled"))])
        shelf.stop()
        await shelf.work?.value
        #expect(!shelf.busy && shelf.sources.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("collections-v2.json").path))
    }
}
