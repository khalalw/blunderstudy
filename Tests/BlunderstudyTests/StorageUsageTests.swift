import Foundation
import Testing
@testable import Blunderstudy

struct StorageUsageTests {
    @Test func countsFilesOnceAndDeletesOnlySelectedAutomaticBackups() async throws {
        let fs = FileManager.default
        let root = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let support = root.appendingPathComponent("Support")
        let caches = root.appendingPathComponent("Caches")
        let collections = support.appendingPathComponent("References/Collections")
        try fs.createDirectory(at: collections, withIntermediateDirectories: true)
        try fs.createDirectory(at: caches, withIntermediateDirectories: true)
        defer { try? fs.removeItem(at: root) }
        func file(_ name: String, _ size: Int) throws {
            try Data(repeating: 1, count: size).write(to: support.appendingPathComponent(name))
        }
        try file("Library.sqlite", 123)
        try file("Library.sqlite-wal", 12)
        try file("References/Collections/demo.stgames", 40)
        try file("References/collections-v2.json", 10)
        try file("References/positions-v1-demo.sqlite", 100)
        try file("References/positions-v2-demo.sqlite", 80)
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
        let selected = usage.backups.filter { $0.id != names[1] }
        try StorageUsage.delete(selected, in: support)
        let after = try await StorageUsage.scan(support: support, caches: caches)
        #expect(after.backups.map(\.id) == [names[1]])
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
