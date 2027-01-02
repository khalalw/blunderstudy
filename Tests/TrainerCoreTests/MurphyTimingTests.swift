#if os(macOS)
import Foundation
import Testing
@testable import TrainerCore

struct MurphyTimingTests {
    private struct Sample: Decodable {
        let moves: [String]
        let white, black: Int
        let player: BoardPerspective
        let result: String
        let timeControl: String

        func imported() throws -> LibraryGame {
            let line = try LabLine(initialFEN: Position().fen, prefix: moves)
            let text = moves.indices.map { ply in
                let number = ply.isMultiple(of: 2) ? "\(ply / 2 + 1). " : ""
                return number + line.notation(ply)
            }.joined(separator: " ")
            let pgn = """
            [White "Alpha"]
            [Black "Beta"]
            [WhiteElo "\(white)"]
            [BlackElo "\(black)"]
            [TimeControl "\(timeControl)"]
            [Result "\(result)"]

            \(text) \(result)
            """
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            try #require(game.moves == line.moves)
            return LibraryGame(game: game, side: player, imported: .distantPast)
        }
    }

    // Use the completed CC0 games from murphy_reference.py. Time scoring,
    // including a fresh engine for each pass, separately from PGN import.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MEASURE_MURPHY"] == "1"))
    func scoreOneHundredGames() async throws {
        let env = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: try #require(env["VERIFY_MURPHY2"]))
        let executable = URL(fileURLWithPath: try #require(env["VERIFY_STOCKFISH"]))
        let rows = try Data(contentsOf: root.appendingPathComponent("games.jsonl")).split(separator: 10).prefix(100)
        try #require(rows.count == 100)
        let games = try rows.map { try JSONDecoder().decode(Sample.self, from: $0).imported() }
        try #require(Set(games.map(\.id)).count == 100)
        try #require(games.allSatisfy { MurphyPosition($0) != nil })
        let candidates = games.reduce(0) { count, item in
            count + item.playerPlies.count { $0 >= 10 && item.game.positions[$0].legalMoves.count > 1 }
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Murphy.sqlite")
        for pass in ["cold", "warm"] {
            let start = ContinuousClock.now
            let engine = try await MurphyEngine(executable: executable)
            let stats = try await MurphyScoring.run(games: games, engine: engine,
                model: root.appendingPathComponent("Maia.mlmodelc"),
                fastModel: root.appendingPathComponent("MurphyFast.mlmodelc"), file: file)
            let elapsed = start.duration(to: ContinuousClock.now)
            print("Murphy \(pass) cache · 100 games in \(elapsed) · \(stats.scored) forecasts · " +
                  "\(stats.skipped) out of range · \(stats.reused) reused")
            #expect(stats.scored + stats.skipped + stats.reused == candidates)
            if pass == "cold" {
                #expect(stats.reused == 0 && stats.scored > 0 && stats.skipped > 0)
            } else {
                #expect(stats.reused == candidates && stats.scored == 0 && stats.skipped == 0)
            }
        }
    }
}
#endif
