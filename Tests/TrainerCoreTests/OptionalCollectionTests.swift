#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct OptionalCollectionTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let password = UUID().uuidString

    private func open(_ name: String) async throws -> Library {
        let library = Library()
        await library.open(file: folder.appendingPathComponent(name + "/Library.sqlite"))
        try #require(library.canCompactHistory)
        return library
    }

    private func make(_ name: String, _ pgn: String, in directory: URL) async throws -> ReferenceSource {
        let input = folder.appendingPathComponent(name + ".pgn")
        try Data(pgn.utf8).write(to: input)
        return try await ReferenceSource.importPGN(input, directory: directory.appendingPathComponent("Collections"))
    }

    @Test func omissionIsExplicitAndPreservesDestinationCollections() async throws {
        let fs = FileManager.default
        defer { try? fs.removeItem(at: folder) }
        let source = try await open("First")
        let target = try await open("Second")
        let empty = folder.appendingPathComponent("Empty.blunderstudy")
        try await source.exportBackup(to: empty, password: password)
        let included = try await target.previewBackup(from: empty, password: password)
        #expect(included.includesReferenceCollections && included.collections == 0)

        let references = folder.appendingPathComponent("First/References")
        let missing = try await make("Openings", "1.d4 d5 1-0", in: references)
        try JSONEncoder().encode([missing]).write(to: references.appendingPathComponent(CollectionBackup.catalog))
        try fs.removeItem(at: missing.file)
        let file = folder.appendingPathComponent("Personal.blunderstudy")
        await #expect(throws: CollectionBackupError.unavailable("Openings")) {
            try await source.exportBackup(to: file, password: password)
        }
        #expect(!fs.fileExists(atPath: file.path))

        let destination = folder.appendingPathComponent("Second/References")
        let local = try await make("Local", "1.c4 e5 1-0", in: destination)
        let catalog = try JSONEncoder().encode([local])
        try catalog.write(to: destination.appendingPathComponent(CollectionBackup.catalog))
        let original = try local.originalPGN(id: 1)
        try await source.exportBackup(to: file, password: password, includeReferenceCollections: false)
        let preview = try await target.previewBackup(from: file, password: password)
        #expect(!preview.includesReferenceCollections && preview.collections == 0)
        try await target.restoreBackup(preview)
        #expect(try CollectionBackup.catalogBytes(in: destination) == catalog)
        #expect(try local.originalPGN(id: 1) == original)
    }

    @Test func countMetadataBase64AndSeparatorsAgainstRemainingSpace() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = try await make("One", "1.d4 d5 1-0", in: folder)
        let second = try await make("Two", "1.c4 e5 1-0\n\n1.e4 c5 0-1\n", in: folder)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        try encoder.encode([first, second]).write(to: folder.appendingPathComponent(CollectionBackup.catalog))
        func capture(_ available: Int) throws -> [CollectionBackup] {
            try CollectionBackup.capture(in: folder, using: encoder) { available }
        }
        let collections = try capture(PortableFile.maximumBytes)
        let exact = try encoder.encode(collections).count - 2 // The snapshot already has [].
        #expect(try capture(exact).count == 2)
        #expect(throws: CollectionBackupError.tooLarge("Two")) { try capture(exact - 1) }
        #expect(throws: CollectionBackupError.tooLarge("One")) { try capture(0) }
        #expect(throws: StorageError.self) { try capture(-1) }
    }

    @Test func unreadableRecordIdentifiesTheCollectionEvenWithMatchingFileMetadata() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await open("First")
        let references = folder.appendingPathComponent("First/References")
        let linked = try await make("Endings", "1.e4 e5 1-0", in: references)
        let unfinished = try ReferenceSource.convertPGN(Data("1.d4 *".utf8), decompress: false)
        try Connection.transaction(path: linked.file.path) { db in
            try db.run("UPDATE games SET raw=?", data: unfinished)
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: linked.file.path)
        let copy = ReferenceSource(file: linked.file, id: linked.id, count: 1, maximumID: 1,
                                   size: try #require(attrs[.size] as? Int),
                                   modified: try #require(attrs[.modificationDate] as? Date), title: linked.name)
        try JSONEncoder().encode([copy]).write(to: references.appendingPathComponent(CollectionBackup.catalog))
        let file = folder.appendingPathComponent("Damaged.blunderstudy")
        await #expect(throws: CollectionBackupError.unavailable("Endings")) {
            try await source.exportBackup(to: file, password: password)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
#endif
