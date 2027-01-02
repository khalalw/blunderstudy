#if os(macOS)
import CryptoKit
import Foundation

extension Murphy1 {
    static let sha256 = "7d262056ce0ce32f21efc48e40c061da58780778293521f356c127cf7c3ccb52"

    static func bundled() throws -> Self {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        guard let url = bundle.url(forResource: "murphy-1", withExtension: "json") else {
            throw PredictionError.unsupportedFormat
        }
        return try Self(verified: Data(contentsOf: url))
    }

    init(verified data: Data) throws {
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == Self.sha256 else {
            throw PredictionError.unsupportedFormat
        }
        try self.init(data: data)
    }
}

struct MurphyRatings: Sendable, Equatable {
    let mover: Int
    let opponent: Int
}

extension MurphyRatings {
    init?(_ item: LibraryGame) {
        let other = LibraryGame(game: item.game, side: item.side == .white ? .black : .white, imported: item.imported)
        guard let own = item.lichessRating(), let theirs = other.lichessRating() else { return nil }
        mover = own
        opponent = theirs
    }
}

package struct MurphyPrediction: Sendable {
    let policy: [(move: Move, probability: Double)]
    let searches: [MurphySearch]
    let inputs: [Double]
    let fastLogit: Double?
    package let forecast: Double
}

/// The caller can screen the unrestricted search before running Maia or any
/// restricted searches. No played move, later board or grade enters this API.
package actor MurphyPredictor {
    private let classifier: MurphyTrees
    private let fast: MurphyFast?
    private let maia: MaiaModel
    let engine: MurphyEngine

    init(engine: MurphyEngine, model: URL = MaiaModel.location) throws {
        self.engine = engine
        maia = MaiaModel(url: model)
        classifier = try Murphy1.bundled().trees
        fast = nil
    }

    // Only the package verifier and parity tests opt into v2. A failed
    // model check must never silently substitute the watch-mode classifier.
    package init(murphy2At models: URL, stockfish: URL, resources: URL? = nil) async throws {
        let assets = resources ?? Self.resources
        classifier = try MurphyFast.trees(in: assets)
        fast = try MurphyFast(url: models.appendingPathComponent("MurphyFast.mlmodelc"), resources: assets)
        maia = MaiaModel(url: models.appendingPathComponent("Maia.mlmodelc"))
        engine = try await MurphyEngine(executable: stockfish)
    }

    static var resources: URL {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        return bundle.resourceURL ?? bundle.bundleURL
    }

    package func predict(_ line: LabLine, mover: Int, opponent: Int) async throws -> MurphyPrediction {
        guard mover > 0, opponent > 0, line.board.legalMoves.count >= 2 else {
            throw Murphy1.PredictionError.invalidInputs
        }
        let best = try await engine.search(line)
        return try await predict(line, ratings: MurphyRatings(mover: mover, opponent: opponent), best: best)
    }

    func predict(_ line: LabLine, ratings: MurphyRatings, best: MurphySearch) async throws -> MurphyPrediction {
        try Task.checkCancellation()
        let input = try MaiaInput(line: line, mover: ratings.mover, opponent: ratings.opponent)
        let policy = try await maia.murphyPolicy(input: input, board: line.board)
        var searches = [best]
        var covered = 0.0, mistakes = 0.0
        for (move, weight) in policy.prefix(8) {
            try Task.checkCancellation()
            if move.uci != best.root {
                let result = try await engine.search(line, only: move.uci)
                searches.append(result)
                if best.winPercent - result.winPercent >= 10 { mistakes += weight }
            }
            covered += weight
            if covered >= 0.95 { break }
        }
        try Task.checkCancellation()
        let probabilities = policy.map(\.probability)
        let entropy = probabilities.filter { $0 > 0 }.reduce(0.0) { $0 - $1 * log($1) }
        var inputs = [
            Double(ratings.mover), best.winPercent, mistakes / covered, probabilities[0],
            probabilities[0] - probabilities[1], entropy, Double(probabilities.count { $0 >= 0.05 })
        ]
        let logit = try fast?.logit(input)
        if let fast, let logit { inputs.append(try fast.probability(logit: logit)) }
        try Task.checkCancellation()
        return try MurphyPrediction(policy: policy, searches: searches, inputs: inputs,
                                    fastLogit: logit, forecast: classifier.predict(inputs))
    }
}
#endif
