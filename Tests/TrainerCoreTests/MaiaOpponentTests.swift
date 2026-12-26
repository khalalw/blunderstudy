#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct MaiaOpponentTests {
    @Test func packagedModelNeverFallsBackToSourceInstallation() throws {
        let files = FileManager.default
        let app = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".app")
        defer { try? files.removeItem(at: app) }
        let stockfish = app.appendingPathComponent("Contents/Helpers/stockfish")
        let model = app.appendingPathComponent("Contents/Resources/Maia.mlmodelc", isDirectory: true)
        try files.createDirectory(at: stockfish.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(MaiaModel.bundledModel(in: app) == nil)
        try Data().write(to: stockfish)
        #expect(MaiaModel.bundledModel(in: app) == model)
        #expect(!MaiaModel.verified(model))
        try files.removeItem(at: stockfish)
        let sources = app.appendingPathComponent("Contents/Resources/Stockfish")
        try files.createDirectory(at: sources, withIntermediateDirectories: true)
        #expect(MaiaModel.bundledModel(in: app) == model)
        try files.removeItem(at: sources)
        try files.createDirectory(at: model, withIntermediateDirectories: true)
        #expect(MaiaModel.bundledModel(in: app) == model)
        #expect(!MaiaModel.verified(model))
    }

    @Test func longerGameRetainsEightBoardsFromTheCorrectRoot() async throws {
        var line = try LabLine(start: Position())
        for san in ["e4", "e5", "Nf3", "Nc6", "Bb5", "a6", "Ba4", "Nf6", "O-O"] {
            line.append(try #require(line.board.parse(san)))
        }
        let recent = try LabLine(start: line.boards[2], moves: Array(line.moves.suffix(7)))
        let expected = try MaiaInput(line: recent, mover: 1500, opponent: 1500)
        let player = MaiaOpponent { input in
            #expect(input.tokens == expected.tokens)
            #expect(input.indices == expected.indices)
            return try MaiaPolicy(input: input, logits: [Float](repeating: 0, count: 4352))
        }
        let move = try await player.reply(in: line, elo: 1500)
        #expect(line.board.legalMoves.contains(move))
    }

    @Test func samplesLegalUnderpromotionDespiteLargerIllegalLogit() async throws {
        let board = try Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1")
        let player = MaiaOpponent { input in
            #expect(input.mover == 1400 && input.opponent == 1400)
            let move = try #require(input.indices.first { $0.key.uci == "c7c8n" })
            var logits = [Float](repeating: -200, count: 4352)
            logits[0] = 10 // a1a1 is never legal
            logits[move.value] = 0
            return try MaiaPolicy(input: input, logits: logits)
        }
        let move = try await player.reply(in: LabLine(start: board), elo: 1400)
        #expect(move.uci == "c7c8n")
    }

    @Test func rejectsFinishedGamesAndInvalidLevelsBeforePrediction() async throws {
        let player = MaiaOpponent { _ in throw MaiaOpponent.Failure.invalidResponse }
        let mate = try LabLine(start: Position(fen: "7k/6Q1/6K1/8/8/8/8/8 b - - 0 1"))
        await #expect(throws: MaiaOpponent.Failure.invalidRequest) {
            try await player.reply(in: mate, elo: 1500)
        }
        for level in [599, 2401] {
            await #expect(throws: MaiaOpponent.Failure.invalidRequest) {
                try await player.reply(in: LabLine(start: Position()), elo: level)
            }
        }
    }
}
#endif
