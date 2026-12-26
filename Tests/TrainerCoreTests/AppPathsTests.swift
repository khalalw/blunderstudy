import Foundation
import Testing
@testable import TrainerCore

struct AppPathsTests {
    @Test func onlyUseTheAppDirectory() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let current = root.appendingPathComponent("Blunderstudy", isDirectory: true)
        #expect(AppPaths.storage(in: root) == current)
        #expect(!files.fileExists(atPath: root.path))

        let sibling = root.appendingPathComponent("Unrelated", isDirectory: true)
        try files.createDirectory(at: sibling.appendingPathComponent("References"), withIntermediateDirectories: true)
        try Data().write(to: sibling.appendingPathComponent("Library.sqlite"))
        #expect(AppPaths.storage(in: root) == current)
        #expect(!files.fileExists(atPath: current.path))
        #expect(AppPaths.references == AppPaths.support.appendingPathComponent("References", isDirectory: true))
        for name in ["Maia.mlmodelc", "Syzygy"] {
            #expect(AppPaths.tool(name) == AppPaths.support.appendingPathComponent(name, isDirectory: true))
        }
    }
}
