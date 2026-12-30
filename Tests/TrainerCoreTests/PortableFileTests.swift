#if canImport(CommonCrypto) && canImport(CryptoKit)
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
        let start = "Blunderstudy".utf8.count + 1 + 4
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
        for offset in [0, version, version + 1, version + 5, bytes.count - 1] {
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
        let payload = Data(repeating: 7, count: size * 2 + 9).dropFirst(3)
        try PortableFile.write(payload, to: file, password: password)
        #expect(try PortableFile.read(from: file, password: password) == payload)
        let bytes = try Data(contentsOf: file)
        let start = "Blunderstudy".utf8.count + 1 + 4 + 16
        let middle = start + size + 28
        let end = middle + size + 28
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
