#if os(macOS)
import CBlunderstudy
import CryptoKit
import Foundation

/// Files are data only. The compiled manifest is the only source of file names,
/// remote URLs and digests, including when importing a user-selected folder.
struct TableRelease: Sendable {
    struct Entry: Sendable {
        let name: String
        let digest: String

        var url: URL {
            let group = name.hasSuffix(".rtbw") ? "wdl" : "dtz"
            return URL(string: "https://tablebase.lichess.ovh/tables/standard/3-4-5-\(group)/\(name)")!
        }
    }

    let entries: [Entry]
    let bytes: Int

    static func standard() throws -> Self {
        var manifest = [UInt8](repeating: 0, count: st_table_catalog(nil, 0))
        let size = manifest.count
        let invalid = StorageError("The built-in table catalog is damaged. Rebuild Blunderstudy.")
        guard st_table_catalog(&manifest, size) == size,
              hex(SHA256.hash(data: manifest)) == EndgameTables.catalog else { throw invalid }
        let entries = try String(decoding: manifest, as: UTF8.self).split(separator: "\n").map { line in
            let fields = line.split(separator: " ")
            guard fields.count == 2, fields[0].count == 64,
                  fields[1].wholeMatch(of: /[KQRBNPv]{4,6}\.rtb[wz]/) != nil else { throw invalid }
            return Entry(name: String(fields[1]), digest: String(fields[0]))
        }
        guard entries.count == 290, Set(entries.map(\.name)).count == 290 else { throw invalid }
        return Self(entries: entries, bytes: 983_957_920)
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    func install(in root: URL, from folder: URL?, progress: @Sendable (Int) async -> Void,
                 verify: @Sendable (String) -> Bool) async throws {
        try Task.checkCancellation()
        let files = FileManager.default
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: attributes)
        guard folder?.isFileURL != false,
              try files.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw StorageError("Choose a local folder and check the Syzygy installation path.")
        }
        if let free = try root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           free < bytes + 128 * 1024 * 1024 {
            throw StorageError("Free at least 1.2 GB on this Mac before installing Syzygy.")
        }
        let name = "set-" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let stage = root.appendingPathComponent(name, isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: attributes)
        var published = false
        defer { if !published { try? files.removeItem(at: stage) } }

        let mirror = folder == nil ? Mirror.session() : nil
        defer { mirror?.invalidateAndCancel() }
        var remaining = bytes
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            let target = stage.appendingPathComponent(entry.name)
            if let folder {
                let source = folder.appendingPathComponent(entry.name)
                guard let info = try? files.attributesOfItem(atPath: source.path),
                      info[.type] as? FileAttributeType == .typeRegular,
                      let size = info[.size] as? Int, size <= remaining else {
                    throw StorageError("Choose a folder with all 290 original files. Check \(entry.name).")
                }
                try files.copyItem(at: source, to: target)
            } else if let mirror {
                try await Mirror.fetch(entry.url, using: mirror, to: target, limit: remaining)
            }
            try Task.checkCancellation()
            guard try files.attributesOfItem(atPath: target.path)[.type] as? FileAttributeType == .typeRegular else {
                throw StorageError("Expected a regular tablebase file.")
            }
            try files.setAttributes([.posixPermissions: 0o400], ofItemAtPath: target.path)
            let file = try FileHandle(forReadingFrom: target)
            defer { try? file.close() }
            var hash = SHA256()
            while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
                try Task.checkCancellation()
                remaining -= chunk.count
                guard remaining >= 0 else { throw StorageError("The tablebase set is larger than expected.") }
                hash.update(data: chunk)
            }
            guard Self.hex(hash.finalize()) == entry.digest else {
                throw StorageError("\(entry.name) failed verification. Try a fresh copy.")
            }
            await progress(index + 1)
        }
        try Task.checkCancellation()
        guard remaining == 0, verify(stage.path) else { throw StorageError("Couldn’t open the verified tables.") }
        try Task.checkCancellation()
        try Data((name + "\n").utf8).write(to: root.appendingPathComponent("CURRENT"), options: .atomic)
        published = true
    }

    /// The server cannot redirect a request or expand a response beyond the
    /// remaining size of the release. Download tasks stream to temporary files.
    private final class Mirror: NSObject, URLSessionDownloadDelegate {
        static func session() -> URLSession {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForResource = 300
            return URLSession(configuration: config)
        }

        let limit: Int
        init(limit: Int) { self.limit = limit }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > limit || totalBytesExpectedToWrite > limit { downloadTask.cancel() }
        }

        static func fetch(_ url: URL, using session: URLSession, to target: URL, limit: Int) async throws {
            var request = URLRequest(url: url)
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            for attempt in 0...2 {
                do {
                    try Task.checkCancellation()
                    let (temp, response) = try await session.download(for: request, delegate: Mirror(limit: limit))
                    defer { try? FileManager.default.removeItem(at: temp) }
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
                          http.expectedContentLength <= limit else {
                        throw StorageError("The tablebase mirror didn’t return the requested file.")
                    }
                    try Task.checkCancellation()
                    try FileManager.default.moveItem(at: temp, to: target)
                    return
                } catch let error as URLError where attempt < 2 &&
                    [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(error.code) {
                    try await Task.sleep(for: .seconds(attempt + 1))
                }
            }
        }
    }
}
#endif
