// Standalone CPU-only experiment. LabLine legally replays the same FEN and
// UCI prefix as MaiaOpponent. No Python predictions or legal lists as input.
import CoreML
import Foundation
import TrainerCore

struct Request: Decodable {
    let line: LabLine
    let mover: Int32
    let opponent: Int32

    func encodeHistory() -> [Float] {
        let frames = Array(line.boards.suffix(8))
        var tokens = [Float](repeating: 0, count: 64 * 97)
        for t in 0..<8 {
            let frame = frames[max(0, t + frames.count - 8)]
            let black = frame.turn == .black
            let channels = Array(black ? "pnbrqkPNBRQK" : "PNBRQKpnbrqk")
            for (square, piece) in frame.pieces.enumerated() where piece != " " {
                let index = (square ^ (black ? 56 : 0)) * 97 + t * 12
                tokens[index + channels.firstIndex(of: piece)!] = 1
            }
        }
        return tokens
    }

    func policyIndex(_ move: Move) -> Int {
        let flip = line.board.turn == .black ? 56 : 0
        let from = move.from ^ flip, to = move.to ^ flip
        if let piece = move.promotion {
            let type = Array("qrbn").firstIndex(of: piece)!
            return 4096 + 4 * ((from % 8) * 8 + to % 8) + type
        }
        return from * 64 + to
    }
}

struct Prediction: Encodable {
    let tokens: Data
    let mover: Int32
    let opponent: Int32
    let indices: [String: Int]
    let probs: [String: Double]

    init(_ request: Request, model: MLModel) throws {
        mover = request.mover
        opponent = request.opponent
        guard (600...2400).contains(mover), (600...2400).contains(opponent),
              request.line.ended == nil else { throw LabError.invalid }
        let history = request.encodeHistory()
        tokens = history.withUnsafeBytes { Data($0) }
        let features = try MLDictionaryFeatureProvider(dictionary: [
            "tokens": MLMultiArray(MLShapedArray(scalars: history, shape: [1, 64, 97])),
            "mover": MLMultiArray(MLShapedArray(scalars: [mover], shape: [1])),
            "opponent": MLMultiArray(MLShapedArray(scalars: [opponent], shape: [1]))
        ])
        let output = try model.prediction(from: features)
        guard let policy = output.featureValue(for: "logits")?.multiArrayValue,
              policy.dataType == .float32, policy.shape == [1, 4352] else { throw LabError.invalid }
        let logits = MLShapedArray<Float>(policy).scalars
        guard logits.allSatisfy(\.isFinite) else { throw LabError.invalid }

        // At T=TopP=1 the legal-only softmax is the full -infinity mask
        // with all zero-mass entries omitted. Keep original board UCI keys.
        let moves = request.line.board.legalMoves.map {
            ($0.uci, request.policyIndex($0))
        }
        indices = Dictionary(uniqueKeysWithValues: moves)
        let legal = moves.map { logits[$0.1] }
        guard let peak = legal.max(), Set(indices.values).count == indices.count
        else { throw LabError.invalid }
        let weights = legal.map { exp($0 - peak) }
        let total = weights.reduce(0, +)
        // Widen after FP32 softmax to preserve the Float values in JSON.
        probs = Dictionary(uniqueKeysWithValues: zip(moves, weights).map { ($0.0, Double($1 / total)) })
    }

    func sample() -> String {
        var remaining = Double.random(in: 0..<probs.values.reduce(0, +))
        for (move, probability) in probs {
            remaining -= probability
            if remaining < 0 { return move }
        }
        return probs.max(by: { $0.value < $1.value })!.key
    }
}

let config = MLModelConfiguration()
config.computeUnits = .cpuOnly
let model = try MLModel(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]), configuration: config)
let sample = CommandLine.arguments.last == "--sample"
while let text = readLine() {
    try autoreleasepool {
        let request = try JSONDecoder().decode(Request.self, from: Data(text.utf8))
        let result = try Prediction(request, model: model)
        if sample {
            print(result.sample())
        } else {
            print(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
        }
        fflush(stdout)
    }
}
