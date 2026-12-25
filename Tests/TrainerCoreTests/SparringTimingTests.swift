import Foundation
import Testing
@testable import TrainerCore

struct SparringTimingTests {
    private func recorded(_ index: Int, tags: String = "") throws -> LibraryGame {
        let data = Data("""
        [Event "Synthetic clock game \(index)"]
        [TimeControl "600+0"]
        \(tags)
        1. e4 {[%clk 0:10:00]} e5 {[%clk 0:10:00]}
        2. Nf3 {[%clk 0:09:10]} Nc6 {[%clk 0:09:58]}
        3. Bc4 {[%clk 0:08:20]} Bc5 {[%clk 0:09:54]}
        4. d3 {[%clk 0:07:30]} d6 {[%clk 0:09:52]}
        5. O-O {[%clk 0:06:40]} Nf6 {[%clk 0:09:48]} 1-0
        """.utf8)
        let game = try #require(PGN.parse(data).games.first)
        return LibraryGame(game: game, side: .white, imported: .distantPast)
    }

    @Test func opponentOnlyAndNoSelfTraining() throws {
        let item = try recorded(1)
        let (_, samples, _) = try #require(SparringTiming.opponent(item))
        #expect(samples.compactMap(\.charged) == [200, 400, 200, 400])
        let bot = try recorded(2, tags: #"[BlackTitle "BOT"]"#)
        let program = try recorded(3, tags: #"[WhiteType "program"]"#)
        let local = try recorded(4, tags: #"[\#(PGN.sparringTag) "8D68373F-253F-45DE-B7DE-ACF455D2E722"]"#)
        #expect(local.isSparring)
        let computer = try recorded(5, tags: #"[WhiteType "Computer"]"#)
        let ai = try recorded(6, tags: #"[Black "lichess AI level 3"]"#)
        let incomplete = try recorded(7, tags: #"[ArchivedSparring "unknown"]"#)
        #expect(!incomplete.isSparring)
        for excluded in [bot, program, local, computer, ai, incomplete] {
            #expect(SparringTiming.opponent(excluded) == nil)
        }
    }

    @Test func empiricalDrawsUseSeedAndScaleWithoutChangingTheBoard() throws {
        let games = try (1...5).map { try recorded($0) }
        let model = SparringTiming(games: games)
        let line = try LabLine(start: Position())
        let control = try #require(SparringTimeControl(base: 900, increment: 0))
        func draws() -> Set<Duration> {
            var rng = DailyRandom(state: 42)
            return Set((0..<80).map { _ in
                model.delay(line: line, control: control, remaining: .seconds(900), rating: 1500, using: &rng)
            })
        }
        #expect(draws() == [.seconds(3), .seconds(6)])
        #expect(line.moves.isEmpty && line.board == Position())
    }

    @Test func sparseFallbackIsVariableRepeatableAndCanExceedRemainingTime() throws {
        let sparse = SparringTiming(games: [try recorded(1)])
        let empty = SparringTiming(games: [])
        let line = try LabLine(start: Position())
        for seconds in [1, 60, 180, 600, 900, 10_800] {
            let control = try #require(SparringTimeControl(base: seconds, increment: seconds == 900 ? 10 : 0))
            func draws(_ model: SparringTiming) -> [Duration] {
                var rng = DailyRandom(state: 13)
                return (0..<100).map { _ in
                    model.delay(line: line, control: control, remaining: .milliseconds(1), rating: 1500, using: &rng)
                }
            }
            let values = draws(empty)
            #expect(values == draws(sparse))
            #expect(Set(values).count > 1 && values.min()! >= .zero && values.max()! > .milliseconds(1))
        }
    }

    @Test func recaptureMeansAvailableBeforeChoosingAMove() throws {
        let board = Position()
        let game = try #require(PGN.parse(Data("1. e4 d5 2. exd5 Nf6 1-0".utf8)).games.first)
        #expect(!TimingContext(game, ply: 2).recapture)
        #expect(TimingContext(game, ply: 3).recapture)
        #expect(game.positions[0] == board)
        let forced = try Position(fen: "k7/R1K5/8/8/8/8/8/8 b - - 0 1")
        let context = TimingContext(board: forced, previous: nil, last: nil)
        #expect(context.inCheck && context.forced)
    }
}
