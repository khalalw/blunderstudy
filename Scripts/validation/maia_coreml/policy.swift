// Drive the exact production encoder, verified loader, legal mask and sampler.
// The only inputs from the reference are the two levels and legal history.
import Foundation
import TrainerCore

struct Request: Decodable {
    let line: LabLine
    let mover: Int
    let opponent: Int
}

struct Prediction: Encodable {
    let tokens: Data
    let mover: Int
    let opponent: Int
    let indices: [String: Int]
    let probs: [String: Double]

    init(_ input: MaiaInput, _ result: MaiaPolicy) {
        tokens = input.tokens.withUnsafeBytes { Data($0) }
        mover = input.mover
        opponent = input.opponent
        indices = Dictionary(uniqueKeysWithValues: input.indices.map { ($0.key.uci, $0.value) })
        probs = Dictionary(uniqueKeysWithValues: result.probabilities.map { ($0.key.uci, $0.value) })
    }
}

guard CommandLine.arguments.count >= 2 else { exit(64) }
do {
    let model = MaiaModel(url: URL(fileURLWithPath: CommandLine.arguments[1]))
    let sample = CommandLine.arguments.last == "--sample"
    while let text = readLine() {
        let request = try JSONDecoder().decode(Request.self, from: Data(text.utf8))
        let input = try MaiaInput(line: request.line, mover: request.mover, opponent: request.opponent)
        let policy = try await model.predict(input)
        if sample {
            print(policy.sample().uci)
        } else {
            print(String(decoding: try JSONEncoder().encode(Prediction(input, policy)), as: UTF8.self))
        }
        fflush(stdout)
    }
} catch {
    FileHandle.standardError.write(Data("Maia validation failed: \(error)\n".utf8))
    exit(1)
}
