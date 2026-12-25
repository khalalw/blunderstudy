import Foundation
import Testing
import TrainerCore

/// Synthetic standard games with independently generated SAN and final FENs.
/// python-chess 1.11.2, seed 7708, random legal play biased toward captures.
/// Unfinished lines use synthetic adjudications. No user history is included.
@Test func referenceReplay() throws {
    let url = try #require(Bundle.module.url(forResource: "reference", withExtension: "pgn", subdirectory: "Fixtures"))
    let bytes = try Data(contentsOf: url)
    let report = PGN.parse(bytes)
    #expect(report.errors.isEmpty)
    #expect(report.games.count == 100)
    #expect(Set(report.games.map(\.id)).count == 100)
    #expect(report.games.reduce(into: Data()) { $0.append($1.raw) } == bytes)
    for game in report.games {
        #expect(game.positions.last?.fen == game.tags["FinalFEN"])
        #expect(game.moves.count == game.san.count)
        #expect(game.positions.count == game.moves.count + 1)
    }
}
