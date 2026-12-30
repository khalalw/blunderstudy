#if canImport(CommonCrypto) && canImport(CryptoKit)
import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import Security

/// Version 1 fixes the KDF and block sizes. A file starts with the versioned
/// prefix, big-endian plaintext length and salt. Every GCM tag authenticates
/// that header and its block's byte offset, including the final short block.
enum PortableFile {
    private static let prefix = Data("Blunderstudy".utf8) + [1]
    private static let saltSize = 16
    private static let blockSize = 1024 * 1024
    private static let overhead = 12 + 16 // CryptoKit's random nonce and tag per block
    static let maximumBytes = 512 * blockSize
    private static let invalid = StorageError("Check the password and choose an intact, supported Blunderstudy backup.")
    private static let failed = StorageError("Couldn’t save the encrypted backup. Choose a new filename in a writable folder.")

    private static func word(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
    }

    private static func checkPassword(_ password: String) throws {
        try Task.checkCancellation()
        guard password.utf8.count <= 4096 else { throw StorageError("Use a password up to 4,096 UTF-8 bytes.") }
        guard password.count >= 12, password.contains(where: { !$0.isWhitespace }) else {
            throw StorageError("Use a password of at least 12 characters with more than just spaces.")
        }
    }

    private static func key(_ password: String, salt: [UInt8]) throws -> SymmetricKey {
        let text = password.precomposedStringWithCanonicalMapping
        var bytes = [UInt8](repeating: 0, count: 32)
        defer { _ = memset_s(&bytes, 32, 0, 32) }
        let result = text.withCString { pointer in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pointer, text.utf8.count, salt, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &bytes, 32)
        }
        try Task.checkCancellation()
        guard result == kCCSuccess else { throw failed }
        return SymmetricKey(data: bytes)
    }

    static func write(_ data: Data, to destination: URL, password: String) throws {
        try checkPassword(password)
        guard (1...maximumBytes).contains(data.count) else {
            throw StorageError("The backup must contain data and fit within 512 MiB before encryption.")
        }
        let name = destination.lastPathComponent
        guard destination.isFileURL, !destination.hasDirectoryPath, !destination.path.contains("\0"),
              !name.isEmpty, !name.contains("/") else { throw failed }
        let directory = open(destination.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw failed }
        defer { close(directory) }

        var salt = [UInt8](repeating: 0, count: saltSize)
        guard SecRandomCopyBytes(kSecRandomDefault, saltSize, &salt) == errSecSuccess else { throw failed }
        let header = prefix + word(data.count) + salt
        let secret = try key(password, salt: salt)
        let temporary = ".\(UUID().uuidString).tmp"
        let fd = openat(directory, temporary, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw failed }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: header)
            for offset in stride(from: 0, to: data.count, by: blockSize) {
                try Task.checkCancellation()
                let start = data.startIndex + offset
                let block = data[start..<min(start + blockSize, data.endIndex)]
                let sealed = try AES.GCM.seal(block, using: secret, authenticating: header + word(offset))
                guard let combined = sealed.combined else { throw failed }
                try file.write(contentsOf: combined)
            }
            try file.synchronize()
            try file.close()
            try Task.checkCancellation()
            guard renameatx_np(directory, temporary, directory, name, UInt32(RENAME_EXCL)) == 0 else { throw failed }
        } catch {
            unlinkat(directory, temporary, 0)
            try Task.checkCancellation()
            throw failed
        }
    }

    static func read(from url: URL, password: String) throws -> Data {
        try checkPassword(password)
        guard url.isFileURL, !url.path.contains("\0") else { throw invalid }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        let headerSize = prefix.count + 4 + saltSize
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let header = try? file.read(upToCount: headerSize), header.count == headerSize,
              header.starts(with: prefix) else { throw invalid }
        let length = header.withUnsafeBytes {
            Int($0.loadUnaligned(fromByteOffset: prefix.count, as: UInt32.self).bigEndian)
        }
        guard (1...maximumBytes).contains(length),
              info.st_size == headerSize + length + ((length + blockSize - 1) / blockSize) * overhead else { throw invalid }
        do {
            let secret = try key(password, salt: Array(header.suffix(saltSize)))
            var result = Data()
            for offset in stride(from: 0, to: length, by: blockSize) {
                try Task.checkCancellation()
                let size = min(blockSize, length - offset) + overhead
                guard let bytes = try file.read(upToCount: size), bytes.count == size else { throw invalid }
                let sealed = try AES.GCM.SealedBox(combined: bytes)
                let block = try AES.GCM.open(sealed, using: secret, authenticating: header + word(offset))
                // Reserve only after authenticating the length. Never write plaintext to disk.
                if offset == 0 { result.reserveCapacity(length) }
                result.append(block)
            }
            guard try file.read(upToCount: 1)?.isEmpty != false else { throw invalid }
            try Task.checkCancellation()
            return result
        } catch {
            try Task.checkCancellation()
            throw invalid
        }
    }
}
#endif
