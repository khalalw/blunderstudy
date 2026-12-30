#if os(macOS)
import CommonCrypto
import Compression
import CryptoKit
import Darwin
import Foundation
import Security

/// Version 1 fixes the KDF and block sizes. A file starts with the versioned
/// prefix, big-endian compressed and original lengths, then salt. Each tag authenticates
/// that header and its block's byte offset, including the final short block.
enum PortableFile {
    private static let prefix = Data("Blunderstudy".utf8) + [1]
    private static let saltSize = 16
    private static let blockSize = 1024 * 1024
    private static let overhead = 12 + 16 // CryptoKit's random nonce and tag per block
    // Leave headroom over the two-sided 3,000-game fixture. Even an
    // incompressible collection may grow slightly in its LZ4 frame.
    static let maximumBytes = 320 * blockSize
    static let maximumCompressedBytes = maximumBytes + blockSize
    static let sizeLimitMessage = "A backup can hold up to \(maximumBytes / blockSize) MiB before compression."
    private static let headerSize = prefix.count + 8 + saltSize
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

    @discardableResult
    static func write(_ data: Data, to destination: URL, password: String,
                      publication: BackupPublication = .init()) throws -> URL {
        try checkPassword(password)
        guard (1...maximumBytes).contains(data.count) else { throw StorageError(sizeLimitMessage) }
        let compressed = try transform(data, expandingTo: nil)
        var salt = [UInt8](repeating: 0, count: saltSize)
        guard SecRandomCopyBytes(kSecRandomDefault, saltSize, &salt) == errSecSuccess else { throw failed }
        let header = prefix + word(compressed.count) + word(data.count) + salt
        let secret = try key(password, salt: salt)
        return try publication.write(to: destination) { file in
            try file.write(contentsOf: header)
            for offset in stride(from: 0, to: compressed.count, by: blockSize) {
                try Task.checkCancellation()
                let block = compressed[offset..<min(offset + blockSize, compressed.count)]
                let sealed = try AES.GCM.seal(block, using: secret, authenticating: header + word(offset))
                guard let combined = sealed.combined else { throw failed }
                try file.write(contentsOf: combined)
            }
        }
    }

    /// One bounded LZ4 stream. Require its end marker, exact input
    /// consumption and exact output size, even for authenticated archives.
    static func transform(_ data: Data, expandingTo original: Int?) throws -> Data {
        guard !data.isEmpty else { throw invalid }
        if let original {
            guard (1...maximumBytes).contains(original), data.count <= maximumCompressedBytes else { throw invalid }
        } else if data.count > maximumBytes { throw StorageError(sizeLimitMessage) }
        let limit = original ?? maximumCompressedBytes
        let operation = original == nil ? COMPRESSION_STREAM_ENCODE : COMPRESSION_STREAM_DECODE
        let failure = original == nil ? failed : invalid
        return try data.withUnsafeBytes { raw in
            guard let source = raw.bindMemory(to: UInt8.self).baseAddress else { throw failure }
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: blockSize)
            defer { buffer.deallocate() }
            var stream = compression_stream(dst_ptr: buffer, dst_size: blockSize,
                                            src_ptr: source, src_size: data.count, state: nil)
            guard compression_stream_init(&stream, operation, COMPRESSION_LZ4) == COMPRESSION_STATUS_OK
            else { throw failure }
            defer { compression_stream_destroy(&stream) }
            stream.src_ptr = source
            stream.src_size = data.count
            var output = Data()
            if let original { output.reserveCapacity(original) }
            while true {
                try Task.checkCancellation()
                let before = stream.src_size
                let room = min(blockSize, limit - output.count + 1)
                stream.dst_ptr = buffer
                stream.dst_size = room
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let written = room - stream.dst_size
                guard status != COMPRESSION_STATUS_ERROR, written <= limit - output.count else { throw failure }
                output.append(buffer, count: written)
                if status == COMPRESSION_STATUS_END {
                    guard stream.src_size == 0, original == nil || output.count == original else { throw failure }
                    return output
                }
                guard written > 0 || stream.src_size < before else { throw failure }
            }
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
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let header = try? file.read(upToCount: headerSize), header.count == headerSize,
              header.starts(with: prefix) else { throw invalid }
        let (length, original) = header.withUnsafeBytes { bytes in
            (Int(bytes.loadUnaligned(fromByteOffset: prefix.count, as: UInt32.self).bigEndian),
             Int(bytes.loadUnaligned(fromByteOffset: prefix.count + 4, as: UInt32.self).bigEndian))
        }
        guard (1...maximumCompressedBytes).contains(length), (1...maximumBytes).contains(original),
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
            return try transform(result, expandingTo: original)
        } catch {
            try Task.checkCancellation()
            throw invalid
        }
    }
}
#endif
