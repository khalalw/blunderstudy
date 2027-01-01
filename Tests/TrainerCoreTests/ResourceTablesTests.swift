#if os(macOS)
import CryptoKit
import Foundation
import Testing
@testable import TrainerCore

struct ResourceTablesTests {
    @Test func compiledCatalogMatchesPinnedInstaller() throws {
        let catalog = try TableRelease.standard()
        #expect(catalog.entries.count == 290)
        #expect(catalog.entries.filter { $0.name.hasSuffix(".rtbw") }.count == 145)
        #expect(catalog.entries.allSatisfy {
            let group = $0.name.hasSuffix(".rtbw") ? "wdl" : "dtz"
            return $0.url.absoluteString == "https://tablebase.lichess.ovh/tables/standard/3-4-5-\(group)/\($0.name)"
        })
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let manifest = try String(contentsOf: root.appendingPathComponent("ChessCore/tables.sha256"), encoding: .utf8)
        #expect(catalog.entries.map { "\($0.digest)  \($0.name)\n" }.joined() == manifest)
    }

    private struct Fixture {
        let root: URL
        let folder: URL
        let release: TableRelease
        var marker: URL { root.appendingPathComponent("CURRENT") }
        var last: URL { folder.appendingPathComponent("KPvK.rtbz") }

        init() throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            root = directory.appendingPathComponent("Syzygy")
            folder = directory.appendingPathComponent("input")
            try FileManager.default.createDirectory(at: root.appendingPathComponent("set-old"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("set-old\n".utf8).write(to: root.appendingPathComponent("CURRENT"))
            let data = Data("synthetic".utf8)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let names = ["KPvK.rtbw", "KPvK.rtbz"]
            for name in names { try data.write(to: folder.appendingPathComponent(name)) }
            release = TableRelease(entries: names.map { .init(name: $0, digest: digest) }, bytes: data.count * 2)
        }

        func unchanged() throws {
            #expect(try String(contentsOf: marker, encoding: .utf8) == "set-old\n")
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["CURRENT", "set-old"])
        }

        func remove() { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    }

    @Test func publishesAfterVerificationAndPreservesOriginals() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try await fixture.release.install(in: fixture.root, from: fixture.folder, progress: { _ in }, verify: { _ in
            (try? String(contentsOf: fixture.marker, encoding: .utf8)) == "set-old\n"
        })
        let tables = EndgameTables(directory: fixture.root)
        let selected = try #require(await tables.installed)
        #expect(!selected.hasSuffix("set-old"))
        #expect(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("set-old").path))
        #expect(try Data(contentsOf: fixture.last) == Data("synthetic".utf8))
        let info = try FileManager.default.attributesOfItem(atPath: selected + "/KPvK.rtbz")
        #expect(info[.posixPermissions] as? Int == 0o400)
        // The production chess core must still reject this synthetic set.
        #expect(await !tables.verified())
    }

    @Test func insightStateTracksExternalSelectionsAndRemoval() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let tables = EndgameTables(directory: fixture.root)
        let first = await tables.insightState()
        #expect(await tables.insightState() == first)
        try Data("set-old\n".utf8).write(to: fixture.marker, options: .atomic)
        let replaced = await tables.insightState()
        #expect(replaced != first)
        try Data("set-new\n".utf8).write(to: fixture.marker)
        let missing = await tables.insightState()
        #expect(missing != replaced)
        try FileManager.default.moveItem(at: fixture.folder, to: fixture.root.appendingPathComponent("set-new"))
        let selected = await tables.insightState()
        #expect(selected != missing)
        try FileManager.default.removeItem(at: fixture.marker)
        let removed = await tables.insightState()
        #expect(removed != selected)
        #expect(await tables.insightState() == removed)
        #expect(await tables.installationGeneration == 0)
    }

    @Test func insightStateTracksInPlaceEditsAndReplacements() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = fixture.root.appendingPathComponent("set-old/KPvK.rtbz")
        try FileManager.default.copyItem(at: fixture.last, to: file)
        let tables = EndgameTables(directory: fixture.root)
        let original = await tables.insightState()
        // Change a byte without replacing the file or changing its length.
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("S".utf8))
        try handle.close()
        let edited = await tables.insightState()
        #expect(edited != original)
        try Data("Synthetic".utf8).write(to: file, options: .atomic)
        let replaced = await tables.insightState()
        #expect(replaced != edited)
        #expect(await tables.insightState() == replaced)
    }

    @Test func failedProbeBadDigestAndSymlinkNeverReplaceSelection() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let tables = EndgameTables(directory: fixture.root)
        await #expect(throws: StorageError.self) {
            try await tables.install(from: fixture.folder, progress: { _ in }, release: { fixture.release }, verify: { _ in false })
        }
        try fixture.unchanged()
        try Data("corrupted".utf8).write(to: fixture.last)
        await #expect(throws: StorageError.self) {
            try await tables.install(from: fixture.folder, progress: { _ in }, release: { fixture.release }, verify: { _ in true })
        }
        try fixture.unchanged()
        try FileManager.default.removeItem(at: fixture.last)
        let target = fixture.folder.appendingPathComponent("KPvK.rtbw")
        try FileManager.default.createSymbolicLink(at: fixture.last, withDestinationURL: target)
        await #expect(throws: StorageError.self) {
            try await tables.install(from: fixture.folder, progress: { _ in }, release: { fixture.release }, verify: { _ in true })
        }
        try fixture.unchanged()
        #expect(await tables.installationGeneration == 0)
    }

    @Test(arguments: [1, 2]) func canceledBeforePublication(_ stopAt: Int) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let tables = EndgameTables(directory: fixture.root)
        let work = Task {
            try await tables.install(from: fixture.folder, progress: { count in
                if count == stopAt { withUnsafeCurrentTask { $0?.cancel() } }
            }, release: { fixture.release }, verify: { _ in true })
        }
        await #expect(throws: CancellationError.self) { try await work.value }
        try fixture.unchanged()
        #expect(await tables.installationGeneration == 0)
    }
}
#endif
