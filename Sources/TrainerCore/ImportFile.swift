#if os(macOS)
import CryptoKit
import Foundation

extension FileHandle {
    // Foundation can retain each read's NSData until the entire import
    // returns. Drain it per chunk, including during the verification passes.
    func readImportChunk() throws -> Data? {
        try autoreleasepool { try read(upToCount: 1 << 20) }
    }

    func importSHA256() throws -> String {
        try seek(toOffset: 0)
        var hash = SHA256()
        while let bytes = try readImportChunk(), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        try seek(toOffset: 0)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
#endif
