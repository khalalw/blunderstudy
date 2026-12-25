import Testing
import TrainerCore
@testable import Blunderstudy

struct ChessnutSparringTests {
    private let maia = SparringOpponent.maia(elo: 1500)
    private let control = SparringTimeControl(base: 10, increment: 0)!

    @Test func switchingBeforeAndAfterSyncLeavesTheSamePositionReadyToPlay() throws {
        let start = Position()
        var game = try LocalGame(line: LabLine(start: start), side: .black, opponent: maia, chessnut: true)
        let session = game.sessionID
        #expect(game.side == .black && game.canSwitchSides && game.boardLink == .waiting)
        game.switchSides()
        #expect(game.side == .white && !game.canStart && !game.myTurn)
        game.startGame()
        game.play(try #require(start.parse("e4")))
        #expect(game.preparing && game.tree.ply == 0)
        game.setBoard(.linked)
        game.switchSides()
        #expect(game.side == .black && game.canStart && !game.needsReply)
        #expect(game.sessionID == session && game.tree.position == start && game.boardLink == .linked)
        game.setBoard(.disconnected)
        game.startGame()
        #expect(game.preparing && !game.canStart && !game.needsReply)
        game.setBoard(.linked)
        game.startGame()
        #expect(!game.canSwitchSides && game.side == .black && game.needsReply)
    }

    @Test func untimedGameWaitsForStartAndRecordsTheChosenColor() throws {
        let start = Position()
        let e4 = try #require(start.parse("e4"))
        var game = try LocalGame(line: LabLine(start: start), side: .white, opponent: maia,
                                 coaching: true, chessnut: true)
        game.setBoard(.linked)
        game.switchSides()
        let setup = game.revision
        #expect(game.canStart && !game.myTurn && !game.needsReply)
        #expect(!game.canAnalyze && !game.awaitingCoach && !game.canResign)
        game.play(e4, replyTo: setup)
        game.restart()
        #expect(game.tree.ply == 0 && game.revision == setup)

        game.startGame()
        let opening = game.revision
        #expect(game.needsReply && opening != setup)
        game.switchSides()
        #expect(game.side == .black && game.revision == opening)
        game.play(e4, replyTo: setup)
        #expect(game.tree.ply == 0)
        game.play(e4, replyTo: opening)
        #expect(game.myTurn && !game.awaitingCoach)
        game.play(try #require(game.tree.position.parse("c5")))
        #expect(game.awaitingCoach)
        game.resign()
        let record = try game.completedGame()
        #expect(record.side == .black && record.game.tags["Black"] == "You")
        #expect(record.game.tags["White"] == "Maia" && record.game.tags["Result"] == "1-0")
    }

    @Test func takebackKeepsThePlayerAndRestartRequiresFreshSync() throws {
        var game = try LocalGame(line: LabLine(start: Position()), side: .white, opponent: maia, chessnut: true)
        let session = game.sessionID
        game.setBoard(.linked)
        game.startGame()
        #expect(game.myTurn && game.canAnalyze)
        game.play(try #require(game.tree.position.parse("d4")))
        game.restart(at: 0)
        game.switchSides()
        #expect(game.side == .white && game.myTurn && game.sessionID == session)
        game.newGame()
        #expect(game.side == .white && !game.myTurn && game.sessionID != session)
        #expect(game.preparing && !game.canStart && game.boardLink == .waiting)
    }

    @Test func timedRematchRequiresSyncAndRejectsThePreviousReply() throws {
        var game = try LocalGame(line: LabLine(start: Position()), side: .white, opponent: maia,
                                 control: control, chessnut: true, now: .zero)
        let session = game.sessionID
        game.setBoard(.linked, at: .zero)
        game.startGame(at: .zero)
        let e4 = try #require(game.tree.position.parse("e4"))
        game.play(e4, at: .seconds(1))
        let oldReply = game.revision
        game.newGame(switchSides: true, at: .seconds(2))
        #expect(game.side == .white && game.revision == oldReply && game.needsReply)
        game.resign(at: .seconds(3))
        game.switchSides()
        #expect(game.side == .white && game.sessionID == session && game.hasRecord)

        game.newGame(switchSides: true, at: .seconds(5))
        #expect(game.side == .black && game.sessionID != session)
        #expect(game.tree.ply == 0 && !game.hasRecord && game.clock?.readings.isEmpty == true)
        #expect(game.boardLink == .waiting && game.preparing && !game.canStart && !game.needsReply)
        game.setBoard(.linked, at: .seconds(30))
        #expect(game.canStart && !game.needsReply && game.clock?.paused == true)
        game.startGame(at: .seconds(40))
        game.play(e4, replyTo: oldReply, at: .seconds(41))
        #expect(game.tree.ply == 0 && game.needsReply)
        #expect(game.clock?.remaining(.white, at: .seconds(41)) == .seconds(9))
    }

    @Test func switchingToBlackKeepsWhiteOnMoveAndChargesOnlyActiveTime() throws {
        var game = try LocalGame(line: LabLine(start: Position()), side: .white, opponent: maia,
                                 control: control, chessnut: true, now: .zero)
        game.startGame(at: .seconds(1))
        game.setBoard(.linked, at: .seconds(2))
        game.switchSides()
        game.expire(at: .seconds(100))
        #expect(game.side == .black && game.canStart && game.clock?.paused == true)
        #expect(!game.needsReply && !game.canAnalyze)
        game.startGame(at: .seconds(200))
        #expect(game.needsReply && game.clock?.remaining(.white, at: .seconds(201)) == .seconds(9))
        game.setBoard(.disconnected, at: .seconds(201))
        game.switchSides()
        game.setBoard(.linked, at: .seconds(210))
        #expect(game.side == .black && game.needsReply)
        game.expire(at: .seconds(219))
        #expect(game.status == "You won on time")
        let record = try game.completedGame()
        #expect(record.side == .black && record.game.tags["SparringFlagged"] == "White")
        #expect(record.game.tags["Result"] == "0-1")
        game.newGame(at: .seconds(220))
        #expect(game.side == .black && !game.canStart && game.clock?.paused == true)
    }

    @Test func screenPlayKeepsTheChosenColorAndCustomPosition() throws {
        let start = Position()
        let line = try LabLine(start: start, moves: [#require(start.parse("e4"))])
        var game = try LocalGame(line: line, side: .black, opponent: maia)
        game.switchSides()
        game.newGame()
        #expect(game.side == .black && game.myTurn && game.tree.position == line.board)
        game.play(try #require(line.board.parse("c5")))
        game.resign()
        game.newGame(switchSides: true)
        #expect(game.side == .black && game.hasRecord)

        var timed = try LocalGame(line: line, side: .black, opponent: maia, control: control, now: .zero)
        timed.switchSides()
        #expect(timed.side == .black && timed.canStart && !timed.canSwitchSides)
    }
}
