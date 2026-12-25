import Foundation
#if os(macOS)
import CryptoKit
#endif

/// Disposable evidence for one committed move. Never store an attempt, a
/// puzzle-wide verdict or a schedule here. The exact turn is checked again on read.
actor PracticeMissCache {
    enum Policy: String, Codable, Sendable {
        case puzzle, mixed, plans, review, reference

        var reviewing: Bool { self == .plans || self == .review || self == .reference }
    }

    struct Key: Hashable, Encodable, Sendable {
        let search: EngineAnalysis.CacheKey
        let policy: Policy

        func accepts(_ result: Assessment, on board: Position, for move: Move) -> Bool {
            guard result.stable, result.grade == .miss, search.move == move.uci,
                  result.best != move.uci, result.searchProfile == .init(.standard),
                  Decision.validate(result, on: board, for: move) else { return false }
            if policy == .puzzle {
                let nodes = AnalysisProfile.Preset.standard.nodes
                return result.best == search.puzzleSolution &&
                    (result.comparisonBudgets == [nodes, 3 * nodes] || result.comparisonBudgets == [3 * nodes, 6 * nodes])
            }
            return result.comparisonBudgets == MixedSearch.budgets && (!policy.reviewing || result.scores != nil)
        }
    }

    private let directory: URL?
    private let digest: Data?
    private var recent = [(Key, Assessment)]()

    init(directory: URL? = nil, digest: Data? = nil) {
        self.directory = directory
        self.digest = digest
    }

    func lookup(_ key: Key, on board: Position, for move: Move) -> Assessment? {
        guard !Task.isCancelled else { return nil }
        if let result = recent.last(where: { $0.0 == key })?.1 {
            return key.accepts(result, on: board, for: move) ? result : nil
        }
        #if os(macOS)
        guard let (url, identity) = location(key), let record = read(url),
              record.identity == identity, record.checksum == Data(SHA256.hash(data: record.payload)),
              let result = try? JSONDecoder().decode(Assessment.self, from: record.payload),
              key.accepts(result, on: board, for: move) else { return nil }
        remember(key, result)
        return result
        #else
        return nil
        #endif
    }

    private func remember(_ key: Key, _ result: Assessment) {
        if recent.count >= 128 { recent.removeFirst() }
        recent.append((key, result))
    }

    func update(_ key: Key, with result: Assessment, on board: Position, for move: Move) {
        guard !Task.isCancelled else { return }
        recent.removeAll { $0.0 == key }
        let accepted = key.accepts(result, on: board, for: move)
        if accepted { remember(key, result) }
        #if os(macOS)
        guard let (url, identity) = location(key) else { return }
        guard accepted else {
            // A fresh comparison can supersede a previously stable miss.
            if read(url)?.identity == identity {
                try? FileManager.default.removeItem(at: url)
            }
            return
        }
        let encoder = JSONEncoder()
        guard let payload = try? encoder.encode(result),
              let data = try? encoder.encode(Record(identity: identity, payload: payload,
                                                    checksum: Data(SHA256.hash(data: payload)))),
              data.count <= maximumBytes else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? data.write(to: url, options: .atomic)
        #endif
    }

    #if os(macOS)
    private struct Record: Codable {
        let identity: Data
        let payload: Data
        let checksum: Data
    }

    private let maximumBytes = 65_536

    private func read(_ url: URL) -> Record? {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let bytes = try? file.read(upToCount: maximumBytes + 1), bytes.count <= maximumBytes else { return nil }
        return try? JSONDecoder().decode(Record.self, from: bytes)
    }

    /// Bump this namespace when discovery, grading, or search settings change.
    /// A 12-bit slot bounds the directory to 4096 files. Collisions evict only.
    /// Persist the digest of the request, never its FEN, source history or path.
    private func location(_ key: Key) -> (URL, Data)? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let directory, let digest, let request = try? encoder.encode(key) else { return nil }
        var hash = SHA256()
        hash.update(data: Data("practice-miss-v1".utf8))
        hash.update(data: digest)
        hash.update(data: request)
        let identity = Data(hash.finalize())
        let slot = (Int(identity[0]) << 4) | Int(identity[1] >> 4)
        return (directory.appendingPathComponent(String(slot)), identity)
    }
    #endif
}
