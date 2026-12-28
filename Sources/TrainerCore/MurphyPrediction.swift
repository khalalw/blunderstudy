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

struct MurphyPrediction: Sendable {
    let policy: [(move: Move, probability: Double)]
    let searches: [MurphySearch]
    let inputs: [Double]
    let forecast: Double
}

/// The caller can screen the unrestricted search before running Maia or any
/// restricted searches. No played move, later board or grade enters this API.
actor MurphyPredictor {
    private let classifier: Murphy1
    private let maia: MaiaModel
    let engine: MurphyEngine

    init(engine: MurphyEngine, model: URL = MaiaModel.location) throws {
        self.engine = engine
        maia = MaiaModel(url: model)
        classifier = try .bundled()
    }

    func predict(_ line: LabLine, ratings: MurphyRatings, best: MurphySearch) async throws -> MurphyPrediction {
        let policy = try await maia.murphyPolicy(line: line, mover: ratings.mover, opponent: ratings.opponent)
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
        let inputs = [
            Double(ratings.mover), best.winPercent, mistakes / covered, probabilities[0],
            probabilities[0] - probabilities[1], entropy, Double(probabilities.count { $0 >= 0.05 })
        ]
        return try MurphyPrediction(policy: policy, searches: searches, inputs: inputs, forecast: classifier.predict(inputs))
    }
}
#endif
