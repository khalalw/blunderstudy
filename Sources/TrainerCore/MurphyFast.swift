#if os(macOS)
import CryptoKit
import Foundation

/// Murphy 2 appends Murphy Fast's calibrated probability to the seven
/// policy/search features. Only the network runs in FP32.
struct MurphyFast {
    // Source builds look in Resources even when Maia lives in Application Support.
    static let location = MurphyPredictor.resources.appendingPathComponent("MurphyFast.mlmodelc")
    static let sha256 = "1cba7ef23db8284828d41367b6fd208dcc2971c827e87a27ef890ef2bd0d1e1e"
    static let calibrationSHA256 = "b403cc1f0873b9521bf72b66e1ebeb9b9d00ebcf909767b4996208d3e528a4e5"
    static let treesSHA256 = "0cb00ebf6989a2bb8a85b64ce0c09d1489cdc1ebcdd2ec7ccfcf816cb7bf5340"

    private struct Export: Decodable {
        let format, architecture, weights_sha256, link: String
        let calibration: [Double]
        let calibration_order: [String]
    }

    private let network: MaiaNetwork
    private let slope, intercept: Double

    private static func read(_ file: String, in resources: URL, sha256: String) throws -> Data {
        let data = try Data(contentsOf: resources.appendingPathComponent(file))
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw MurphyTrees.PredictionError.unsupportedFormat
        }
        return data
    }

    static func verified(_ url: URL, resources: URL) -> Bool {
        MaiaNetwork.verified(url, sha256: sha256) &&
            (try? read("murphy-2.json", in: resources, sha256: treesSHA256)) != nil &&
            (try? read("murphy-fast.json", in: resources, sha256: calibrationSHA256)) != nil
    }

    static func trees(in resources: URL) throws -> MurphyTrees {
        let data = try read("murphy-2.json", in: resources, sha256: treesSHA256)
        return try MurphyTrees(data: data)
    }

    init(url: URL, resources: URL) throws {
        let data = try Self.read("murphy-fast.json", in: resources, sha256: Self.calibrationSHA256)
        let spec = try JSONDecoder().decode(Export.self, from: data)
        guard spec.format == "murphy-fast-v1", spec.architecture == "mean-max-mlp-v1",
              spec.weights_sha256 == "35cb6be1cef64d2758837576462a6e0084187127ae2b6f67455732c671174516",
              spec.link == "sigmoid(slope * logit + intercept)", spec.calibration_order == ["slope", "intercept"],
              spec.calibration.count == 2, spec.calibration.allSatisfy(\.isFinite)
        else { throw MurphyTrees.PredictionError.unsupportedFormat }
        slope = spec.calibration[0]
        intercept = spec.calibration[1]
        network = MaiaNetwork(url: url, sha256: Self.sha256)
    }

    func probability(logit: Double) throws -> Double {
        let score = slope * logit + intercept
        guard score.isFinite else { throw MurphyTrees.PredictionError.invalidScore }
        return MurphyTrees.sigmoid(score)
    }

    func logit(_ input: MaiaInput) throws -> Double {
        let result = try network.output(input, name: "logit", shape: [1])
        guard result.count == 1, result[0].isFinite else { throw MaiaOpponent.Failure.invalidResponse }
        return Double(result[0])
    }
}
#endif
