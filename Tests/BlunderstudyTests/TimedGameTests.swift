import Testing
import TrainerCore
@testable import Blunderstudy

struct TimedGameTests {
    private let control = SparringTimeControl(base: 30, increment: 2)!
    private let maia = SparringOpponent.maia(elo: 1500)

    @Test func blackRootWithHistoryBlocksAssistanceAndRejectsOldReplies() throws {
        let start = Position()
        let prefix = try LabLine(start: start, moves: [#require(start.parse("e4"))])
        var game = try LocalGame(line: prefix, side: .black, opponent: .stockfish(skill: 5), coaching: true,
                                 control: control, instant: true, now: .zero)
        let c5 = try #require(prefix.board.parse("c5"))
        #expect(game.canStart && !game.myTurn && !game.needsReply && !game.canAnalyze)
        game.startGame(at: .seconds(100))
        #expect(game.myTurn && game.settings.mode == .play && game.clock?.turn == .black)
        game.play(c5, at: .seconds(104))
        let stale = game.revision
        let knight = try #require(game.tree.position.parse("Nf3"))
        game.restart(at: 0)
        #expect(game.revision == stale && game.tree.ply == 1 && game.side == .black)
        #expect(!game.awaitingCoach && game.needsReply && !game.canAnalyze)
        #expect(game.clock?.readings == [2_800])

        game.newGame(at: .seconds(107))
        #expect(game.tree.position == prefix.board && game.canStart && game.instant)
        #expect(game.clock?.control == control && game.clock?.readings.isEmpty == true)
        game.startGame(at: .seconds(110))
        game.play(c5, at: .seconds(111))
        let late = game.play(knight, replyTo: stale, at: .seconds(113))
        #expect(!late && game.needsReply && game.tree.ply == 1)
        #expect(game.clock?.readings == [3_100])

        let current = game.revision
        game.resign(at: .seconds(115))
        let afterResignation = game.play(knight, replyTo: current, at: .seconds(116))
        #expect(!afterResignation && game.canAnalyze && game.finished && game.side == .black)
        #expect(game.clock?.remaining(.white, at: .seconds(500)) == .seconds(26))
        let saved = try game.completedGame()
        #expect(saved.game.san == ["c5"] && saved.game.positions.first == prefix.board)
        #expect(saved.game.tags["SparringCoached"] == "no" && saved.game.tags["SparringAssisted"] == "no")
        #expect(saved.game.tags["Termination"] == "Resignation" && saved.game.replayClocks == ["0:00:31.00"])
    }

    @Test func chessnutCopySleepAndDisconnectOnlyChargeActiveTime() throws {
        var game = try LocalGame(line: LabLine(start: Position()), side: .black, opponent: maia,
                                 control: control, now: .zero)
        game.setBoard(.waiting, at: .zero)
        game.startGame(at: .seconds(5))
        #expect(game.preparing && !game.needsReply)
        game.setBoard(.linked, at: .seconds(6))
        game.startGame(at: .seconds(7))
        game.play(try #require(game.tree.position.parse("e4")), replyTo: game.revision, at: .seconds(10))
        #expect(game.boardLink == .waiting && game.clock?.paused == true && !game.myTurn)
        let e5 = try #require(game.tree.position.parse("e5"))
        let early = game.play(e5, at: .seconds(100))
        #expect(!early && game.tree.ply == 1)
        game.setSleeping(true, at: .seconds(101))
        game.setBoard(.linked, at: .seconds(102))
        #expect(game.clock?.paused == true && !game.myTurn)
        game.setSleeping(false, at: .seconds(500))
        #expect(game.myTurn && game.clock?.remaining(.black, at: .seconds(500)) == .seconds(30))
        game.play(e5, at: .seconds(504))

        let request = game.revision
        let knight = try #require(game.tree.position.parse("Nf3"))
        game.setBoard(.disconnected, at: .seconds(506))
        game.setSleeping(true, at: .seconds(507))
        game.setSleeping(false, at: .seconds(600))
        let blocked = game.play(knight, replyTo: request, at: .seconds(601))
        #expect(!blocked && game.clock?.paused == true && game.clock?.elapsed(at: .seconds(601)) == .seconds(2))
        game.setBoard(.screen, at: .seconds(602))
        let resumed = game.play(knight, replyTo: request, at: .seconds(603))
        #expect(resumed && game.myTurn && game.side == .black)
        #expect(game.clock?.readings == [2_900, 2_800, 2_800])
    }

    @Test func firstMoveFlagAgainstBareKingPreemptsMateInEitherCallbackOrder() throws {
        let root = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 0 1")
        let mate = try #require(root.parse("Rh8#"))
        for timerFirst in [false, true] {
            var game = try LocalGame(line: LabLine(start: root), side: .black, opponent: maia,
                                     control: control, now: .zero)
            game.startGame(at: .zero)
            let request = game.revision
            if timerFirst { game.expire(at: .seconds(30)) }
            let accepted = game.play(mate, replyTo: request, at: .seconds(30))
            #expect(!accepted && game.finished && game.canAnalyze && game.tree.ply == 0)
            #expect(game.clock?.flagged == .white && game.flagExplanation != nil)
            let saved = try game.completedGame()
            let replay = try #require(PGN.parse(saved.game.raw).games.first)
            #expect(replay.positions == [root] && replay.moves.isEmpty && replay.clocks.isEmpty)
            #expect(replay.tags["SparringFlagged"] == "White" && replay.tags["Result"] == "1/2-1/2")
        }
    }

    @Test func wakeAfterFlagAtSleepBoundaryAllowsAnotherGame() throws {
        var game = try LocalGame(line: LabLine(start: Position()), side: .white, opponent: maia,
                                 control: control, now: .zero)
        game.startGame(at: .zero)
        game.setSleeping(true, at: .seconds(30))
        #expect(game.clock?.flagged == .white && game.sleeping)
        game.setSleeping(false, at: .seconds(90))
        game.newGame(at: .seconds(91))
        #expect(game.canStart && !game.sleeping)
    }

    @Test func resignationAtOpponentDeadlineCannotReplaceTimeForfeit() throws {
        var game = try LocalGame(line: LabLine(start: Position()), side: .white, opponent: maia,
                                 control: control, now: .zero)
        game.startGame(at: .zero)
        game.play(try #require(game.tree.position.parse("e4")), at: .seconds(4))
        let request = game.revision
        game.resign(at: .seconds(34))
        let late = game.play(try #require(game.tree.position.parse("e5")), replyTo: request, at: .seconds(35))
        #expect(!late && game.clock?.flagged == .black && game.flagExplanation == nil)
        let result = try game.completedGame()
        #expect(result.game.tags["Result"] == "1-0" && result.game.tags["Termination"] == "Time forfeit")
        #expect(result.game.san == ["e4"] && result.game.replayClocks == ["0:00:28.00"])
    }
}
