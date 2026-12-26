import Foundation
import Testing
@testable import Blunderstudy

struct StorageUsageTests {
    @Test func ignoresLinkedRootsAndMissingFolders() async throws {
        let fs = FileManager.default
        let root = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let link = root.appendingPathComponent("Alias")
        let external = root.appendingPathComponent("External")
        try fs.createDirectory(at: external.appendingPathComponent("References"), withIntermediateDirectories: true)
        defer { try? fs.removeItem(at: root) }
        try Data([1]).write(to: external.appendingPathComponent("References/demo.stgames"))
        try fs.createSymbolicLink(at: link, withDestinationURL: external)
        let usage = try await StorageUsage.scan(support: link, caches: root.appendingPathComponent("Absent"))
        #expect(usage.references == 0 && usage.other == 0 && usage.caches == 0)
    }

    @Test func countsFilesOnceAndDeletesOnlySelectedAutomaticBackups() async throws {
        let fs = FileManager.default
        let root = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let support = root.appendingPathComponent("Support")
        let caches = root.appendingPathComponent("Caches")
        try fs.createDirectory(at: caches, withIntermediateDirectories: true)
        defer { try? fs.removeItem(at: root) }
        var folderBytes: Int64 = 0
        func file(_ name: String, _ size: Int) throws {
            let url = support.appendingPathComponent(name)
            try fs.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: size).write(to: url)
            folderBytes += Int64(size)
        }
        try file("Library.sqlite", 123)
        try file("Library.sqlite-wal", 12)
        try file("References/Collections/demo.stgames", 40)
        try file("References/collections-v2.json", 10)
        try file("References/positions-v1-demo.sqlite", 100)
        try file("References/positions-v2-demo.sqlite", 80)
        try file("Syzygy/CURRENT", 5)
        try file("Syzygy/set-1/KQvK.rtbw", 120)
        try file("Maia.mlmodelc/weights/weight.bin", 90)
        try file("Manual/Library.sqlite", 21)
        try file("Manual/Before-cleanup-\(UUID().uuidString).sqlite", 19)
        try file(".hidden", 7)
        try fs.linkItem(at: support.appendingPathComponent("Syzygy/set-1/KQvK.rtbw"),
                        to: support.appendingPathComponent("Syzygy/set-1/alias"))
        try fs.createSymbolicLink(at: support.appendingPathComponent("Syzygy/external"), withDestinationURL: caches)
        try fs.createSymbolicLink(at: support.appendingPathComponent("Manual/loop"), withDestinationURL: support)
        try Data([1, 2]).write(to: caches.appendingPathComponent("data"))
        try fs.createSymbolicLink(at: caches.appendingPathComponent("other"), withDestinationURL: support)
        let names = ["v26", "recovery", "cleanup"].map { "Before-\($0)-\(UUID().uuidString).sqlite" }
        for name in names { try file(name, 20) }
        for name in ["Before-v26-manual.sqlite", "Before-other-\(UUID().uuidString).sqlite", "Manual.sqlite"] {
            try file(name, 99)
        }
        let link = support.appendingPathComponent("Before-v26-\(UUID().uuidString).sqlite")
        try fs.createSymbolicLink(at: link, withDestinationURL: support.appendingPathComponent("Library.sqlite"))
        let usage = try await StorageUsage.scan(support: support, caches: caches)
        #expect(usage.library == 135 && usage.references == 50 && usage.indexes == 180 && usage.caches == 2)
        #expect(usage.backupBytes == 60 && Set(usage.backups.map(\.id)) == Set(names))
        #expect(usage.tools == 215)
        #expect(usage.other == 3 * 99 + 21 + 19 + 7)
        let supportRows = usage.library + usage.references + usage.indexes + usage.backupBytes + usage.tools + usage.other
        #expect(supportRows == folderBytes)
        #expect(supportRows + usage.caches == folderBytes + 2)
        let selected = usage.backups.filter { $0.id != names[1] }
        try StorageUsage.delete(selected, in: support)
        let after = try await StorageUsage.scan(support: support, caches: caches)
        #expect(after.backups.map(\.id) == [names[1]])
        #expect(after.tools == usage.tools && after.other == usage.other)
        #expect(after.library == usage.library && after.indexes == usage.indexes)
        #expect(fs.fileExists(atPath: link.path))
        #expect(fs.fileExists(atPath: support.appendingPathComponent("Before-v26-manual.sqlite").path))
        try file(names[1] + "-wal", 1)
        #expect(throws: CocoaError.self) { try StorageUsage.delete(after.backups, in: support) }
        try fs.removeItem(at: support.appendingPathComponent(names[1] + "-wal"))
        try file(names[1], 25)
        #expect(throws: CocoaError.self) { try StorageUsage.delete(after.backups, in: support) }
        #expect(fs.fileExists(atPath: support.appendingPathComponent(names[1]).path))
    }
}
