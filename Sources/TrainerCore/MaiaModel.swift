#if os(macOS)
import CoreML
import CryptoKit
import Foundation
import OSLog
import Synchronization

/// Eight square histories in CSSLab Maia-3's order. Keep the app's fixed
/// board perspective independent of each frame's side-to-move transform.
package struct MaiaInput: Sendable {
    static let encoderVersion = "maia3-8x12-v1"
    package let tokens: [Float]
    package let indices: [Move: Int]
    package let mover: Int
    package let opponent: Int

    package init(line: LabLine, mover: Int, opponent: Int) throws {
        // Sparring and ranking apply their own 600–2400 limits. Murphy
        // passes both actual ratings through the model's 0–5000 clamp.
        guard mover > 0, opponent > 0, line.ended == nil else { throw MaiaOpponent.Failure.invalidRequest }
        self.mover = mover
        self.opponent = opponent
        // Left-pad with the earliest available frame. The final (ponder
        // label) column stays zero. Rights and en passant inform legality.
        let frames = Array(line.boards.suffix(8))
        var values = [Float](repeating: 0, count: 64 * 97)
        for t in 0..<8 {
            let frame = frames[max(0, t + frames.count - 8)]
            let black = frame.turn == .black
            let channels = Array(black ? "pnbrqkPNBRQK" : "PNBRQKpnbrqk")
            for (square, piece) in frame.pieces.enumerated() where piece != " " {
                guard let channel = channels.firstIndex(of: piece) else { throw MaiaOpponent.Failure.invalidRequest }
                values[(square ^ (black ? 56 : 0)) * 97 + t * 12 + channel] = 1
            }
        }
        tokens = values

        let flip = line.board.turn == .black ? 56 : 0
        var mask = [Move: Int]()
        for move in line.board.legalMoves {
            let from = move.from ^ flip, to = move.to ^ flip
            if let piece = move.promotion {
                guard let type = Array("qrbn").firstIndex(of: piece) else { throw MaiaOpponent.Failure.invalidRequest }
                mask[move] = 4096 + 4 * (from % 8 * 8 + to % 8) + type
            } else {
                mask[move] = from * 64 + to
            }
        }
        guard !mask.isEmpty, Set(mask.values).count == mask.count else { throw MaiaOpponent.Failure.invalidRequest }
        indices = mask
    }
}

package struct MaiaPolicy: Sendable {
    package let probabilities: [Move: Double]
    let ranked: [String]
    private let first: Move

    private static func legalLogits(input: MaiaInput, logits: [Float], prefer: (Move, Move) -> Bool) throws
        -> [(move: Move, logit: Float)] {
        guard logits.count == 4352, logits.allSatisfy(\.isFinite) else { throw MaiaOpponent.Failure.invalidResponse }
        // T=TopP=1. Gathering legal logits before softmax gives illegal
        // moves zero mass. Fix reduction and tie order independently of RNG.
        var moves: [(move: Move, logit: Float)] = input.indices.map { ($0.key, logits[$0.value]) }
        moves.sort {
            $0.logit == $1.logit ? prefer($0.move, $1.move) : $0.logit > $1.logit
        }
        return moves
    }

    init(input: MaiaInput, logits: [Float]) throws {
        let moves = try Self.legalLogits(input: input, logits: logits) { $0.uci < $1.uci }
        guard let best = moves.first else { throw MaiaOpponent.Failure.invalidResponse }
        first = best.move
        let weights = moves.map { exp($0.logit - best.logit) }
        let total = weights.reduce(0, +)
        probabilities = Dictionary(uniqueKeysWithValues: zip(moves, weights).map { ($0.move, Double($1 / total)) })
        ranked = moves.prefix(20).map { $0.move.uci }
    }

    /// Murphy's policy.py promotes legal logits to float64 before softmax.
    /// Its stable shortlist keeps python-chess move order for exact ties.
    static func murphy(input: MaiaInput, board: Position, logits: [Float]) throws
        -> [(move: Move, probability: Double)] {
        func order(_ move: Move) -> (Int, Int, Int, Int) {
            let piece = board.pieces[move.from]
            let distance = abs(move.to - move.from)
            let group: Int
            if piece == "P" || piece == "p" {
                if board.pieces[move.to] != " " { group = 3 } // capture
                else if distance == 8 { group = 4 }
                else if distance == 16 { group = 5 }
                else { group = 6 } // en passant
            } else if piece == "K" || piece == "k" {
                group = board.inCheck ? 0 : (distance == 2 ? 2 : 1)
            } else { group = 1 }
            let promotion = move.promotion.flatMap { Array("qrbn").firstIndex(of: $0) } ?? 0
            return (group, -move.from, -move.to, promotion)
        }
        let moves = try legalLogits(input: input, logits: logits) { order($0) < order($1) }
        guard moves.count >= 2 else { throw MaiaOpponent.Failure.invalidRequest }
        let peak = Double(moves[0].logit)
        let weights = moves.map { exp(Double($0.logit) - peak) }
        let total = weights.reduce(0, +)
        return zip(moves, weights).map { ($0.move, $1 / total) }
    }

    package func sample() -> Move {
        var remaining = Double.random(in: 0..<probabilities.values.reduce(0, +))
        for (move, probability) in probabilities {
            remaining -= probability
            if remaining < 0 { return move }
        }
        // Only reachable on a floating-point rounding boundary. Construction
        // requires a nonempty legal set and a positive maximum weight.
        return first
    }
}

/// Separate actor and MLModel per opponent and per serial background pass.
/// Neither a running rank prediction nor its teardown can queue ahead of play.
package actor MaiaModel {
    static let sha256 = "5e66e4794a377b65dab6b4f6c4dbd693f856504623af48957e95cdb903eda10f"
    static let bundledURL = bundledModel(in: Bundle.main.bundleURL)
    static let location = bundledURL ?? AppPaths.tool("Maia.mlmodelc")

    static func bundledModel(in bundle: URL) -> URL? {
        guard AppPaths.includesEngines(in: bundle) else { return nil }
        return bundle.appendingPathComponent("Contents/Resources/Maia.mlmodelc", isDirectory: true)
    }

    typealias Prediction = @Sendable (MaiaInput) async throws -> MaiaPolicy

    static func makePrediction() -> Prediction {
        let model = MaiaModel(url: location)
        return { try await model.predict($0) }
    }

    private let network: MaiaNetwork

    package init(url: URL) { network = MaiaNetwork(url: url, sha256: Self.sha256) }

    static func verified(_ root: URL) -> Bool {
        MaiaNetwork.verified(root, sha256: sha256)
    }

    func load(using open: @Sendable (URL, MLModelConfiguration) throws -> MLModel = {
        try MLModel(contentsOf: $0, configuration: $1)
    }) throws {
        try network.load(using: open)
    }

    package func predict(_ input: MaiaInput) throws -> MaiaPolicy {
        try MaiaPolicy(input: input, logits: network.output(input, name: "logits", shape: [1, 4352]))
    }

    func murphyPolicy(input: MaiaInput, board: Position) throws -> [(move: Move, probability: Double)] {
        try MaiaPolicy.murphy(input: input, board: board, logits: network.output(input, name: "logits", shape: [1, 4352]))
    }
}

/// Actor-confined FP32 inference shared by the Maia policy and Murphy Fast.
/// Each network has its own pinned graph and loaded MLModel.
final class MaiaNetwork {
    private let url: URL
    private let sha256: String
    private var model: MLModel?

    init(url: URL, sha256: String) {
        self.url = url
        self.sha256 = sha256
    }

    private static let paths = ["analytics/coremldata.bin", "coremldata.bin", "metadata.json", "model.mil", "weights/weight.bin"]
    private struct FileStamp: Equatable {
        let size: UInt64
        let modified: Date
        let inode: UInt64
    }

    private static func stamps(_ root: URL) -> [FileStamp]? {
        let files = FileManager.default
        // Inspect entries themselves. macOS can spell the same parent
        // /tmp or /private/tmp, even when every model entry is regular.
        let directories = ["analytics", "weights"]
        guard root.isFileURL, ([root] + directories.map { root.appendingPathComponent($0) }).allSatisfy({
            (try? files.attributesOfItem(atPath: $0.path)[.type] as? FileAttributeType) == .typeDirectory
        }),
              let names = files.subpaths(atPath: root.path),
              Set(names) == Set(paths + directories) else { return nil }
        var result = [FileStamp]()
        for path in paths {
            let url = root.appendingPathComponent(path)
            guard let info = try? files.attributesOfItem(atPath: url.path),
                  info[.type] as? FileAttributeType == .typeRegular,
                  let size = info[.size] as? UInt64, size <= 21_000_000,
                  let modified = info[.modificationDate] as? Date,
                  let inode = info[.systemFileNumber] as? UInt64 else { return nil }
            result.append(FileStamp(size: size, modified: modified, inode: inode))
        }
        return result
    }

    // Sparring, Settings and ranking can all request the first check concurrently.
    private static let verification = Mutex<[URL: (stamps: [FileStamp], digest: String)]>([:])

    static func verified(_ root: URL, sha256: String) -> Bool {
        verification.withLock { cache in
            guard let current = stamps(root) else {
                cache[root] = nil
                return false
            }
            if let saved = cache[root], saved.stamps == current { return saved.digest == sha256 }
            var listing = ""
            for path in paths {
                guard let data = try? Data(contentsOf: root.appendingPathComponent(path)) else { return false }
                listing += digest(data) + "  ./" + path + "\n"
            }
            guard stamps(root) == current else { return false }
            let actual = digest(Data(listing.utf8))
            cache[root] = (current, actual)
            return actual == sha256
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static let log = Logger(subsystem: "io.github.khalalw.blunderstudy", category: "Maia")

    private static func logFailure(_ error: NSError) {
        // Descriptions and userInfo can contain local paths.
        let domain = error.domain.allSatisfy { $0.isLetter || $0.isNumber || ".-_".contains($0) }
            ? error.domain : "unknown"
        log.error("Core ML load error (\(domain, privacy: .public), code \(error.code))")
    }

    func load(using open: @Sendable (URL, MLModelConfiguration) throws -> MLModel = {
        try MLModel(contentsOf: $0, configuration: $1)
    }) throws {
        try Task.checkCancellation()
        guard model == nil else { return }
        guard Self.verified(url, sha256: sha256) else { throw MaiaOpponent.Failure.unavailable }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        do {
            model = try open(url, config)
        } catch {
            let failure = error as NSError
            Self.logFailure(failure)
            if let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError { Self.logFailure(cause) }
            throw MaiaOpponent.Failure.loadFailed
        }
    }

    func output(_ input: MaiaInput, name: String, shape: [NSNumber]) throws -> [Float] {
        try load()
        guard let model else { throw MaiaOpponent.Failure.loadFailed }
        try Task.checkCancellation()
        let features: [String: MLMultiArray] = [
            "tokens": MLMultiArray(MLShapedArray(scalars: input.tokens, shape: [1, 64, 97])),
            "mover": MLMultiArray(MLShapedArray(scalars: [Int32(clamping: input.mover)], shape: [1])),
            "opponent": MLMultiArray(MLShapedArray(scalars: [Int32(clamping: input.opponent)], shape: [1]))
        ]
        guard let request = try? MLDictionaryFeatureProvider(dictionary: features),
              let output = try? model.prediction(from: request),
              let values = output.featureValue(for: name)?.multiArrayValue,
              values.dataType == .float32, values.shape == shape
        else { throw MaiaOpponent.Failure.invalidResponse }
        try Task.checkCancellation()
        return MLShapedArray<Float>(values).scalars
    }
}
#endif
