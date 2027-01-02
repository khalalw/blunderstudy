#if os(macOS)
import Foundation

/// Adapted from the upstream Swift reader for Murphy 2's frozen tree export.
struct MurphyTrees {
    private static let features = [
        "rating", "win_chance", "mistake_chance", "top_probability",
        "top_gap", "entropy", "moves_at_5pct", "network_probability"
    ]

    enum PredictionError: Error {
        case unsupportedFormat, wrongFeatureOrder, invalidTree, invalidInputs, invalidScore
    }

    private enum Node: Decodable {
        case leaf(Double)
        case split(feature: Int, threshold: Double, left: Int, right: Int)

        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            switch row.count {
            case 1:
                self = .leaf(try row.decode(Double.self))
            case 4:
                self = .split(
                    feature: try row.decode(Int.self),
                    threshold: try row.decode(Double.self),
                    left: try row.decode(Int.self),
                    right: try row.decode(Int.self)
                )
            default:
                throw PredictionError.invalidTree
            }
        }
    }

    private struct Export: Decodable {
        let format: String
        let features: [String]
        let fast_sha256: String
        let base: Double
        let trees: [[Node]]
    }

    private let model: Export

    init(data: Data) throws {
        model = try JSONDecoder().decode(Export.self, from: data)
        guard model.format == "murphy-2-v1", model.fast_sha256 == MurphyFast.calibrationSHA256,
              model.trees.count == 100 else {
            throw PredictionError.unsupportedFormat
        }
        guard model.features == Self.features else { throw PredictionError.wrongFeatureOrder }
        guard model.base.isFinite else { throw PredictionError.invalidTree }
        for tree in model.trees {
            // Validate the entire tree once, including child bounds and cycles.
            var pending = [0]
            var visited = Set<Int>()
            while let i = pending.popLast() {
                guard tree.indices.contains(i), visited.insert(i).inserted else {
                    throw PredictionError.invalidTree
                }
                switch tree[i] {
                case .leaf(let value):
                    guard value.isFinite else { throw PredictionError.invalidTree }
                case .split(let feature, let threshold, let left, let right):
                    guard Self.features.indices.contains(feature), threshold.isFinite else {
                        throw PredictionError.invalidTree
                    }
                    pending.append(contentsOf: [left, right])
                }
            }
            guard visited.count == tree.count else { throw PredictionError.invalidTree }
        }
    }

    func predict(_ inputs: [Double]) throws -> Double {
        guard inputs.count == model.features.count, inputs.allSatisfy(\.isFinite) else {
            throw PredictionError.invalidInputs
        }
        var score = model.base
        for tree in model.trees {
            var node = tree[0]
            while case .split(let feature, let threshold, let left, let right) = node {
                node = tree[inputs[feature] <= threshold ? left : right]
            }
            if case .leaf(let value) = node { score += value }
        }
        guard score.isFinite else { throw PredictionError.invalidScore }
        return Self.sigmoid(score)
    }

    static func sigmoid(_ score: Double) -> Double {
        if score >= 0 { return 1 / (1 + exp(-score)) }
        let odds = exp(score)
        return odds / (1 + odds)
    }
}
#endif
