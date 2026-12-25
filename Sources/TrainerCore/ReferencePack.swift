#if os(macOS)
import CryptoKit
import Foundation

/// Only these pinned public archives can be downloaded. Keep the original
/// license, upstream URL and selection criteria with the imported collection.
public struct ReferencePack: Identifiable, Sendable, Hashable {
    public let id, name, detail, license: String
    public let licenseURL, sourceURL: URL
    public let bytes: Int64
    private let archiveSHA256: String
    private let fullMonthBytes: Int64?
    private let pgnBytes: Int
    private let pgnSHA256: String

    public static let all = [
        ReferencePack(
            id: "broadcast-2026-11", name: "Lichess broadcasts · Nov 2026",
            detail: "Completed standard games from Lichess broadcasts.",
            license: "CC BY-SA 4.0", licenseURL: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!,
            sourceURL: URL(string: "https://database.lichess.org/broadcast/lichess_db_broadcast_2026-11.pgn.zst")!,
            bytes: 23_066_630,
            archiveSHA256: "b6803dbb689344ada45fd0562a4f921a0b344596918774a1dddc09503977812d",
            fullMonthBytes: nil, pgnBytes: 159_878_225,
            pgnSHA256: "4f1f5369023419301124d14d555e1db046da4ed9d220733addd1bdf9a4034a2c"
        ),
        ReferencePack(
            id: "rapid-2025-01-prefix", name: "Lichess club rapid · Jan 2025",
            detail: "Rated rapid, both players 1200–1799. Sample from the first 16 MiB of the month.",
            license: "CC0 1.0", licenseURL: URL(string: "https://creativecommons.org/publicdomain/zero/1.0/")!,
            sourceURL: URL(string: "https://database.lichess.org/standard/lichess_db_standard_rated_2025-01.pgn.zst")!,
            bytes: 16_777_216,
            archiveSHA256: "6420cf36861ef9b067e3e1af92126f3b9fef87931ef7425ec3aa91b723d6352d",
            fullMonthBytes: 32_870_953_370, pgnBytes: 120_717_189,
            pgnSHA256: "e2cbff708a44d7056b01a7d48b6c2b30f3828a0dc1693eb33825dc81deaf87ff"
        )
    ]

    /// PGN.parse already verifies the standard variant, legal replay and finish.
    func includes(_ game: Game) -> Bool {
        guard !game.moves.isEmpty else { return false }
        guard fullMonthBytes != nil else { return true }
        let tags = game.tags
        let prefix = "lichess-"
        guard game.id.hasPrefix(prefix), tags["Site"] == "https://lichess.org/" + game.id.dropFirst(prefix.count),
              ["Normal", "Time forfeit"].contains(tags["Termination"] ?? ""),
              let clock = tags["TimeControl"]?.split(separator: "+", omittingEmptySubsequences: false),
              clock.count == 2, let base = Int(clock[0]), let increment = Int(clock[1]),
              LichessRapid(baseSeconds: base, increment: increment) != nil else { return false }
        return ["White", "Black"].allSatisfy { side in
            guard let name = tags[side], !name.isEmpty, name != "?", name != "Anonymous",
                  tags[side + "Title"]?.uppercased() != "BOT",
                  let rating = tags[side + "Elo"].flatMap(Int.init) else { return false }
            return (1200...1799).contains(rating)
        }
    }

    var request: URLRequest {
        var request = URLRequest(url: sourceURL)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if fullMonthBytes != nil { request.setValue("bytes=0-\(bytes - 1)", forHTTPHeaderField: "Range") }
        return request
    }

    /// Reject a server that ignores Range before reading a multi-GB body.
    func accepts(_ response: HTTPURLResponse) -> Bool {
        guard response.url == sourceURL else { return false }
        if let length = response.value(forHTTPHeaderField: "Content-Length"), Int64(length) != bytes { return false }
        let range = response.value(forHTTPHeaderField: "Content-Range")
        if let fullMonthBytes {
            return response.statusCode == 206 && range == "bytes 0-\(bytes - 1)/\(fullMonthBytes)"
        }
        return response.statusCode == 200 && range == nil
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private func fetch() async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, accepts(http) else {
                throw StorageError("Lichess did not return the requested archive or range.")
            }
            var data = Data()
            data.reserveCapacity(Int(bytes))
            for try await byte in stream {
                guard data.count < bytes else { throw StorageError("Oversized Lichess archive.") }
                if data.count % 65536 == 0 { try Task.checkCancellation() }
                data.append(byte)
            }
            try Task.checkCancellation()
            guard data.count == bytes, Self.hex(SHA256.hash(data: data)) == archiveSHA256 else {
                throw StorageError("The Lichess archive failed verification.")
            }
            return data
        } onCancel: { session.invalidateAndCancel() }
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    public static var zstdPath: String? {
        ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"].first(where: FileManager.default.isExecutableFile(atPath:))
    }

    /// Work in a fresh private directory owned by the caller. Verify compressed
    /// bytes before decoding and the exact complete-record prefix before import.
    func downloadPGN(in scratch: URL) async throws -> URL {
        try Task.checkCancellation()
        guard let binary = Self.zstdPath else {
            throw StorageError("Install zstd with brew install zstd to download Lichess collections.")
        }
        let archive = scratch.appendingPathComponent("games.pgn.zst")
        let pgn = scratch.appendingPathComponent("games.pgn")
        let data = try await fetch()
        try data.write(to: archive)
        try Data().write(to: pgn)
        let file = try FileHandle(forWritingTo: pgn)
        defer { try? file.close() }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["-dc", "-M128MB", "--", archive.path]
        process.standardOutput = pipe
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            try? pipe.fileHandleForReading.close()
        }
        return try await withTaskCancellationHandler {
            var count = 0, hash = SHA256()
            let invalid = StorageError("Could not verify the expanded Lichess games.")
            // A range ends mid-frame. Keep only bytes through the final intact
            // PGN, allowing at most one trailing partial zstd block.
            let limit = pgnBytes + (fullMonthBytes == nil ? 0 : 128 * 1024)
            while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
                try Task.checkCancellation()
                guard count + chunk.count <= limit else { throw invalid }
                let complete = chunk.prefix(max(0, pgnBytes - count))
                hash.update(data: complete)
                try file.write(contentsOf: complete)
                count += chunk.count
            }
            process.waitUntilExit()
            try Task.checkCancellation()
            // zstd reports premature EOF for the pinned 16 MiB range only.
            guard process.terminationReason == .exit,
                  process.terminationStatus == 0 || (fullMonthBytes != nil && process.terminationStatus == 1),
                  count >= pgnBytes, Self.hex(hash.finalize()) == pgnSHA256 else { throw invalid }
            return pgn
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

public extension ReferenceSource {
    static func download(_ pack: ReferencePack, directory: URL,
                         progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Self {
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        do {
            let pgn = try await pack.downloadPGN(in: scratch)
            try Task.checkCancellation()
            return try await importPGN(pgn, directory: directory, pack: pack, progress: progress)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }
}
#endif
