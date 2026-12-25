import Testing
import TrainerCore
@testable import Blunderstudy

struct ChessnutSyncTests {
    private func game(side: BoardPerspective = .white, position: Position = Position()) throws -> LocalGame {
        try LocalGame(line: LabLine(start: position), side: side, opponent: .maia(elo: 1500))
    }

    private func reading(_ position: Position) throws -> ChessnutPlacement {
        try #require(ChessnutPlacement(pieces: Array(position.pieces)))
    }

    @Test func untimedStartRequiresTheLatestPlacementAndArmsOnlyTheFirstTurn() throws {
        let start = Position()
        let initial = try reading(start)
        let move = try #require(start.parse("e4"))
        let e4 = try reading(start.playing(move))
        var game = try LocalGame(line: LabLine(start: start), side: .white, opponent: .maia(elo: 1500), chessnut: true)
        var sync = ChessnutSync()

        for mismatch in [e4, nil] {
            sync.immediateReading(initial, game: &game, at: .zero)
            #expect(game.canStart)
            sync.immediateReading(mismatch, game: &game, at: .zero)
            game.startGame()
            #expect(!game.canStart && game.preparing && game.tree.ply == 0)
        }

        sync.immediateReading(initial, game: &game, at: .zero)
        game.startGame()
        // No intervening view update. The move must still settle before it commits.
        sync.immediateReading(e4, game: &game, at: .zero)
        #expect(game.myTurn && game.tree.ply == 0)
        #expect(sync.read(e4, game: game) == .play(move))
        game.play(move)
        game.restart(at: 0)
        #expect(sync.read(e4, game: game) == .adjust([12, 28], reply: nil))
    }

    @Test(arguments: BoardPerspective.allCases)
    func timedBatchPreservesTheCopyAndUsesTheArrivalTimeOfEveryReading(facing: BoardPerspective) throws {
        let start = Position()
        let e4 = start.playing(try #require(start.parse("e4")))
        let reply = try #require(e4.parse("d5"))
        let d5 = e4.playing(reply)
        let capture = d5.playing(try #require(d5.parse("exd5")))
        let control = try #require(SparringTimeControl(base: 10, increment: 0))
        var game = try LocalGame(line: LabLine(start: start), side: .white, opponent: .maia(elo: 1500),
                                 control: control, now: .zero)
        var sync = ChessnutSync()
        sync.immediateReading(try reading(start).oriented(facing), game: &game, at: .zero)
        #expect(sync.orientation == facing)
        game.startGame(at: .zero)
        // This complete move arrived 1 ms before the deadline.
        sync.immediateReading(try reading(e4).oriented(facing), game: &game, at: .milliseconds(9_999))
        #expect(game.tree.ply == 1 && game.clock?.readings == [1])
        game.play(reply, replyTo: game.revision, at: .seconds(11))
        #expect(game.boardLink == .waiting && game.clock?.paused == true)

        // The decoder can deliver both placements in one Bluetooth notification.
        for position in [d5, capture] {
            sync.immediateReading(try reading(position).oriented(facing), game: &game, at: .seconds(100))
        }
        #expect(game.tree.ply == 3 && game.tree.position == capture)
        #expect(game.clock?.readings == [1, 900, 1])
        sync.immediateReading(nil, game: &game, at: .seconds(101))
        #expect(game.boardLink == .disconnected && game.clock?.paused == true)
        sync.immediateReading(try reading(d5).oriented(facing), game: &game, at: .seconds(150))
        #expect(game.clock?.paused == true)
        let mirrored = try reading(capture).oriented(facing)
        sync.immediateReading(mirrored.oriented(.black), game: &game, at: .seconds(180))
        #expect(game.clock?.paused == true && sync.orientation == facing)
        sync.immediateReading(mirrored, game: &game, at: .seconds(200))
        #expect(game.boardLink == .linked && game.clock?.elapsed(at: .seconds(200)) == .seconds(1))
    }

    @Test func requiresSyncBeforeFirstMoveAndAfterEveryReset() throws {
        var game = try game()
        let start = try reading(game.tree.position)
        let move = try #require(game.tree.position.parse("e4"))
        let e4 = try reading(game.tree.position.playing(move))
        var sync = ChessnutSync()
        let adjust = ChessnutSync.Action.adjust([12, 28], reply: nil)
        #expect(sync.read(e4, game: game) == adjust)
        #expect(sync.read(start, game: game) == .ready)
        #expect(sync.read(e4, game: game) == .play(move))
        game.play(move)
        #expect(sync.read(e4, game: game) == .ready)
        let reply = try #require(game.tree.position.parse("d5"))
        let d5 = try reading(game.tree.position.playing(reply))
        #expect(sync.read(d5, game: game) == .adjust([51, 35], reply: nil))
        game.play(reply, replyTo: game.revision)
        #expect(sync.read(e4, game: game) == .adjust([51, 35], reply: "d5"))
        let capture = try #require(game.tree.position.parse("exd5"))
        let captured = try reading(game.tree.position.playing(capture))
        #expect(sync.read(captured, game: game) == .adjust([28, 35], reply: nil))
        #expect(sync.read(d5, game: game) == .ready)
        var pieces = d5.pieces
        pieces[35] = " "
        let lifted = try #require(ChessnutPlacement(pieces: pieces))
        #expect(sync.read(lifted, game: game) == .adjust([35], reply: nil))
        #expect(sync.read(captured, game: game) == .play(capture))
        // Leaving the board or losing Bluetooth discards the match.
        sync.disarm()
        #expect(sync.read(captured, game: game) == .adjust([28, 35], reply: nil))
        #expect(sync.read(d5, game: game) == .ready)
        game.restart()
        #expect(sync.read(e4, game: game) == adjust)
        #expect(sync.read(start, game: game) == .ready)
        game.newGame()
        #expect(sync.read(e4, game: game) == adjust)
    }

    @Test func sensorOrientationIsIndependentOfSideAndChangingItDisarmsInput() throws {
        var game = try game(side: .black)
        var sync = ChessnutSync()
        let start = try reading(game.tree.position).oriented(.black)
        game.play(try #require(game.tree.position.parse("e4")), replyTo: game.revision)
        #expect(sync.read(start, game: game) == .adjust([51, 35], reply: "e4"))
        let e4 = try reading(game.tree.position)
        #expect(sync.read(e4.oriented(.black), game: game) == .ready)
        let move = try #require(game.tree.position.parse("e5"))
        let e5 = try reading(game.tree.position.playing(move))
        #expect(sync.read(e5.oriented(.black), game: game) == .play(move))
        // A reversed reading must disarm the turn without changing the LED mapping.
        let differences = e4.oriented(.black).differences(from: game.tree.position)
        #expect(sync.read(e4, game: game) == .adjust(Set(differences.map { 63 - $0 }), reply: nil))
        #expect(sync.orientation == .black)
        #expect(sync.read(e5.oriented(.black), game: game) == .adjust([11, 27], reply: nil))
        #expect(sync.read(e4.oriented(.black), game: game) == .ready)
        #expect(sync.read(e5.oriented(.black), game: game) == .play(move))
        #expect(game.side == .black && game.myTurn && game.tree.ply == 1)
    }

    @Test func partialReadingsCannotLockAndOnlyANewGameRedetects() throws {
        var game = try game()
        let start = try reading(game.tree.position)
        let move = try #require(game.tree.position.parse("e4"))
        let e4 = try reading(game.tree.position.playing(move))
        var sync = ChessnutSync()
        var pieces = start.oriented(.black).pieces
        pieces[51] = " "
        let partial = try #require(ChessnutPlacement(pieces: pieces))
        #expect(sync.read(partial, game: game) == .adjust([51], reply: nil))
        #expect(sync.read(e4.oriented(.black), game: game) == .adjust([51, 35], reply: nil))
        #expect(sync.orientation == nil)
        #expect(sync.read(start, game: game) == .ready)
        #expect(sync.orientation == .white)
        game.play(move)
        game.restart(at: 0)
        #expect(sync.read(start.oriented(.black), game: game) != .ready)
        #expect(sync.orientation == .white)
        #expect(sync.read(start, game: game) == .ready)
        game.newGame()
        #expect(sync.read(start.oriented(.black), game: game) == .ready)
        #expect(sync.orientation == .black && game.side == .white)
        #expect(sync.read(e4.oriented(.black), game: game) == .play(move))
    }

    @Test(arguments: BoardPerspective.allCases)
    func eitherColorCanPlayOnTheSamePhysicalSetup(facing: BoardPerspective) throws {
        let start = Position()
        let e4 = try #require(start.parse("e4"))
        let afterWhite = start.playing(e4)
        let e5 = try #require(afterWhite.parse("e5"))
        let initial = try reading(start).oriented(facing)
        let first = try reading(afterWhite).oriented(facing)
        let second = try reading(afterWhite.playing(e5)).oriented(facing)
        var sync = ChessnutSync()

        var white = try game(side: .white)
        #expect(sync.read(initial, game: white) == .ready)
        #expect(sync.orientation == facing && white.myTurn)
        #expect(sync.read(first, game: white) == .play(e4))
        white.play(e4)
        white.play(e5, replyTo: white.revision)
        let e5Lights: Set<Int> = facing == .white ? [52, 36] : [11, 27]
        #expect(sync.read(first, game: white) == .adjust(e5Lights, reply: "e5"))
        #expect(sync.read(second, game: white) == .ready)

        // Turning the whole board around leaves the pieces on the same sensors.
        var black = try game(side: .black)
        #expect(sync.read(initial, game: black) == .ready)
        #expect(sync.orientation == facing && black.needsReply)
        black.play(e4, replyTo: black.revision)
        let e4Lights: Set<Int> = facing == .white ? [12, 28] : [51, 35]
        #expect(sync.read(initial, game: black) == .adjust(e4Lights, reply: "e4"))
        #expect(sync.read(first, game: black) == .ready)
        #expect(sync.read(second, game: black) == .play(e5))
    }

    @Test func waitsForCompleteCastleAndNeverPlaysAfterGameEnds() throws {
        let position = try Position(fen: "4k3/8/8/8/8/8/8/4K2R w K - 0 1")
        var game = try game(position: position)
        var sync = ChessnutSync()
        let initial = try reading(position)
        let rook = try #require(position.parse("Rf1"))
        let castle = try #require(position.parse("O-O"))
        let rookFirst = try reading(position.playing(rook))
        let castled = try reading(position.playing(castle))
        #expect(sync.read(initial, game: game) == .ready)
        #expect(sync.read(rookFirst, game: game) == .rookFirst)
        #expect(sync.read(castled, game: game) == .play(castle))
        game.play(castle)
        let reply = try #require(game.tree.position.parse("Kd7"))
        game.play(reply, replyTo: game.revision)
        game.resign()
        #expect(game.finished)
        let final = try reading(game.tree.position)
        #expect(sync.read(final, game: game) == .ready)
        let another = try #require(game.tree.position.parse("Re1"))
        let extra = try reading(game.tree.position.playing(another))
        #expect(sync.read(extra, game: game) == .adjust([5, 4], reply: nil))
    }
}
