#if os(macOS)
import Darwin
import Foundation
import Testing
@testable import TrainerCore

struct PortableFileTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("backup") }
    private let password = "Example café"
    private let sample = Data("Synthetic library contents".utf8)

    private func setUp() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
    private func clean() { try? FileManager.default.removeItem(at: folder) }

    @Test func privateFilesUseFreshSaltAndSupportEquivalentPasswordSpellings() throws {
        try setUp()
        defer { clean() }
        let second = folder.appendingPathComponent("another")
        try PortableFile.write(sample, to: file, password: password)
        try PortableFile.write(sample, to: second, password: password)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        let bytes = try Data(contentsOf: file)
        #expect(bytes.range(of: sample) == nil)
        let start = "Blunderstudy".utf8.count + 1 + 8
        let salt = start..<(start + 16)
        #expect(try bytes[salt] != Data(contentsOf: second)[salt])
        #expect(try PortableFile.read(from: file, password: "Example cafe\u{301}") == sample)
    }

    @Test func refusesWrongPasswordTamperingTruncationAndUnsupportedFiles() throws {
        try setUp()
        defer { clean() }
        try PortableFile.write(sample, to: file, password: password)
        #expect(throws: StorageError.self) { try PortableFile.read(from: file, password: "Another example") }
        let bytes = try Data(contentsOf: file)
        let version = "Blunderstudy".utf8.count
        for offset in [0, version, version + 1, version + 4, version + 5, version + 8, version + 9, bytes.count - 1] {
            var altered = bytes
            altered[offset] ^= 0xff
            try altered.write(to: file)
            #expect(throws: StorageError.self) { try PortableFile.read(from: file, password: password) }
        }
        for altered in [bytes.prefix(5), bytes.dropLast(), bytes + [0]] {
            try altered.write(to: file)
            #expect(throws: StorageError.self) { try PortableFile.read(from: file, password: password) }
        }
    }

    @Test func rejectsReorderedAuthenticatedBlocks() throws {
        try setUp()
        defer { clean() }
        let size = 1024 * 1024
        var random = Data(count: size * 2 + 4096)
        random.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        let payload = random.dropFirst(3)
        try PortableFile.write(payload, to: file, password: password)
        #expect(try PortableFile.read(from: file, password: password) == payload)
        let bytes = try Data(contentsOf: file)
        let start = "Blunderstudy".utf8.count + 1 + 8 + 16
        let middle = start + size + 28
        let end = middle + size + 28
        try #require(bytes.count > end)
        var swapped = bytes.prefix(start)
        swapped.append(bytes[middle..<end])
        swapped.append(bytes[start..<middle])
        swapped.append(bytes[end...])
        try swapped.write(to: file)
        #expect(throws: StorageError.self) { try PortableFile.read(from: file, password: password) }
    }

    @Test func refusesEmptyPayloadInvalidPasswordsOverwritesAndLinks() throws {
        try setUp()
        defer { clean() }
        #expect(throws: StorageError.self) { try PortableFile.write(Data(), to: file, password: password) }
        for bad in ["12345678901", String(repeating: " ", count: 12), String(repeating: "a", count: 4097)] {
            #expect(throws: StorageError.self) { try PortableFile.write(sample, to: file, password: bad) }
        }
        try PortableFile.write(sample, to: file, password: password)
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let before = try Data(contentsOf: file)
        #expect(throws: StorageError.self) { try PortableFile.write(sample, to: file, password: password) }
        #expect(throws: StorageError.self) { try PortableFile.write(sample, to: link, password: password) }
        #expect(throws: StorageError.self) { try PortableFile.read(from: link, password: password) }
        #expect(try Data(contentsOf: file) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["backup", "link"])
    }

    @Test func compressionRequiresTheExactBoundedLengthAndOneCompleteStream() throws {
        try setUp()
        defer { clean() }
        let payload = Data(repeating: 42, count: 3 * 1024 * 1024 + 5)
        try PortableFile.write(payload, to: file, password: password)
        let bytes = try Data(contentsOf: file)
        let start = "Blunderstudy".utf8.count + 1
        let sizes = bytes.withUnsafeBytes { raw in
            (Int(raw.loadUnaligned(fromByteOffset: start, as: UInt32.self).bigEndian),
             Int(raw.loadUnaligned(fromByteOffset: start + 4, as: UInt32.self).bigEndian))
        }
        #expect(sizes.0 < 64 * 1024 && sizes.1 == payload.count)
        #expect(bytes.count == start + 8 + 16 + sizes.0 + 12 + 16)
        #expect(try PortableFile.read(from: file, password: password) == payload)
        let stream = try PortableFile.transform(payload, expandingTo: nil)
        for count in [0, 1, payload.count - 1, payload.count + 1, PortableFile.maximumBytes + 1] {
            #expect(throws: StorageError.self) { try PortableFile.transform(stream, expandingTo: count) }
        }
        for bad in [stream.dropLast(), stream + [0], stream + stream] {
            #expect(throws: StorageError.self) { try PortableFile.transform(bad, expandingTo: payload.count) }
        }
    }

    @Test(arguments: [ENOTSUP, EINVAL])
    func exclusiveLinkFallbackNeverReplacesAFile(_ failure: Int32) throws {
        try setUp()
        defer { clean() }
        let fallback = BackupPublication(rename: { _, _, _ in failure })
        let url = try PortableFile.write(sample, to: file, password: password, publication: fallback)
        #expect(url == file)
        #expect(try PortableFile.read(from: url, password: password) == sample)
        let saved = try Data(contentsOf: file)
        #expect(throws: StorageError.self) {
            try PortableFile.write(sample, to: file, password: password, publication: fallback)
        }
        #expect(try Data(contentsOf: file) == saved)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["backup"])
    }

    @Test func noLinksPublishesAFinishedFolderAndRefusesRacingTargets() throws {
        try setUp()
        defer { clean() }
        var fallback = BackupPublication(rename: { _, _, _ in ENOTSUP }, link: { _, _, _ in ENOTSUP })
        let saved = try PortableFile.write(sample, to: file, password: password, publication: fallback)
        #expect(saved.lastPathComponent == file.lastPathComponent)
        #expect(saved.deletingLastPathComponent().lastPathComponent.hasPrefix("Blunderstudy Backup "))
        #expect(try PortableFile.read(from: saved, password: password) == sample)
        let sentinel = Data("Keep this file".utf8)
        fallback.rename = { _, _, _ in
            try? sentinel.write(to: file, options: .withoutOverwriting)
            return EINVAL
        }
        #expect(throws: StorageError.self) {
            try PortableFile.write(sample, to: file, password: password, publication: fallback)
        }
        #expect(try Data(contentsOf: file) == sentinel)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }

    @Test func interruptedWritesAndOtherRenameFailuresDoNotPublish() throws {
        try setUp()
        defer { clean() }
        let publication = BackupPublication(rename: { _, _, _ in EIO })
        #expect(throws: StorageError.self) {
            try publication.write(to: file) { handle in
                try handle.write(contentsOf: sample)
                #expect(!FileManager.default.fileExists(atPath: file.path))
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        #expect(throws: StorageError.self) {
            try PortableFile.write(sample, to: file, password: password, publication: publication)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_BACKUP_VOLUME"] != nil))
    func roundTripOnSelectedVolume() throws {
        let root = try #require(ProcessInfo.processInfo.environment["VERIFY_BACKUP_VOLUME"])
        let folder = URL(fileURLWithPath: root).appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fs = FileManager.default
        try fs.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fs.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Migration.blunderstudy")
        let url = try PortableFile.write(sample, to: file, password: password)
        #expect(try PortableFile.read(from: url, password: password) == sample)
        #expect(url.lastPathComponent == file.lastPathComponent)
        print(url == file ? "Direct publication" : "Folder publication")
        let contents = try Data(contentsOf: url)
        #expect(throws: StorageError.self) { try PortableFile.write(sample, to: url, password: password) }
        #expect(try Data(contentsOf: url) == contents)
    }

    @Test func cancelledWorkNeverPublishes() async throws {
        try setUp()
        defer { clean() }
        let write = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try PortableFile.write(sample, to: file, password: password)
        }
        await #expect(throws: CancellationError.self) { try await write.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        let read = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try PortableFile.read(from: file, password: password)
        }
        await #expect(throws: CancellationError.self) { try await read.value }
    }
}
#endif
