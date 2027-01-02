import Foundation
import TrainerCore

// Use only the extracted ZIP's engine and model, even on a development Mac.
guard CommandLine.arguments.count == 2 else { exit(64) }
let app = URL(fileURLWithPath: CommandLine.arguments[1])
let contents = app.appendingPathComponent("Contents")
do {
    let start = Position()
    guard let opening = start.parse("e2e4") else { throw LabError.invalid }
    let line = try LabLine(start: start, moves: [opening])
    let legal = line.board.legalMoves

    let connection = EngineConnection()
    await connection.restore(in: app)
    let engine = connection.engine
    defer { engine.disconnect() }
    guard connection.usingIncluded, engine.name == "Stockfish 19", engine.usesSmallNet else {
        throw EngineProbe.Failure.wrongEngine
    }
    print("Verified automatic connection to packaged Stockfish 19 and Stockfish 19 SmallNet.")
    let reply = try await engine.opponentMove(in: line, settings: LabSettings())
    guard legal.contains(reply) else { throw EngineProbe.Failure.invalidResponse }
    print("Verified legal reply from packaged Stockfish 19.")

    let model = MaiaModel(url: contents.appendingPathComponent("Resources/Maia.mlmodelc"))
    let input = try MaiaInput(line: line, mover: 1500, opponent: 1500)
    let policy = try await model.predict(input)
    guard legal.contains(policy.sample()) else { throw MaiaOpponent.Failure.invalidResponse }
    print("Verified legal reply from packaged Maia-3 5M.")

    let resources = contents.appendingPathComponent("Resources")
    let murphy = try await MurphyPredictor(murphy2At: resources, stockfish: contents.appendingPathComponent("Helpers/stockfish"),
                                           resources: resources)
    let moves = "d2d4 d7d5 c2c4 e7e6 b1c3 g8f6 c1g5 b8d7 c4d5 e6d5".split(separator: " ").map(String.init)
    let trap = try LabLine(initialFEN: start.fen, prefix: moves)
    for (rating, expected) in [(1000, 6524), (1500, 5581), (2000, 2383)] {
        let result = try await murphy.predict(trap, mover: rating, opponent: rating)
        guard (result.forecast * 10000).rounded() == Double(expected) else {
            throw MaiaOpponent.Failure.invalidResponse
        }
    }
    print("Verified packaged Murphy 2 on the Elephant Trap at three ratings.")
} catch {
    FileHandle.standardError.write(Data("Packaged player check failed: \(error.localizedDescription)\n".utf8))
    exit(1)
}
