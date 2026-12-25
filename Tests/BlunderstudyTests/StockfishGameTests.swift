import Foundation
import Testing
import TrainerCore
@testable import Blunderstudy

struct StockfishGameTests {
    @Test func engineCanStartAndOldRepliesCannotCrossRestarts() throws {
        var game = try LocalGame(position: Position(), side: .black, settings: LabSettings())
        let move = try #require(game.tree.position.parse("e4"))
        let old = game.revision
        #expect(game.needsReply && game.previousDecision == nil)
        let playedEarly = game.play(move)
        #expect(!playedEarly)
        game.restart()
        let stale = game.play(move, replyTo: old)
        #expect(!stale && game.tree.ply == 0)
        let reply = game.play(move, replyTo: game.revision)
        #expect(reply && game.myTurn && game.side == .black)
        let answer = try #require(game.tree.position.parse("e5"))
        game.play(answer)
        let ply = try #require(game.previousDecision)
        game.restart(at: ply)
        #expect(game.myTurn && game.tree.ply == 1)
    }

    @Test func playThroughMateAndRestart() throws {
        let board = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 0 1")
        var game = try LocalGame(position: board, side: .white, settings: LabSettings())
        game.play(try #require(board.parse("Rh8#")))
        #expect(game.finished && !game.needsReply)
        let mate = game.tree.position
        #expect(throws: LabError.self) { try LocalGame(position: mate, side: .black, settings: LabSettings()) }
        game.restart()
        #expect(game.tree.position == board && game.myTurn)
    }

    @Test func claimDrawWithoutChangingTheStartingClock() throws {
        let board = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 100 88")
        var game = try LocalGame(position: board, side: .white, settings: LabSettings())
        game.claimDraw()
        #expect(game.finished && game.claimed)
        game.restart()
        #expect(game.myTurn && game.tree.position == board)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1")) @MainActor
    func missedWinKeepsCaptureVisibleAndTakeBackRestoresPawn() async throws {
        let board = try Position(fen: "4k3/R3p3/8/3K4/8/8/8/8 w - - 0 1")
        var game = try LocalGame(position: board, side: .white, settings: LabSettings())
        let engine = LocalEngine()
        let capture = try #require(board.parse("Rxe7+"))
        game.play(capture)
        let revision = game.revision
        let graded = try await engine.customEndgameDecision(in: game.tree.history, mode: .play)
        let miss = try #require(graded)
        #expect(miss.before == .win && miss.after == .draw && miss.exact)
        game.discuss(miss, revision: revision)
        #expect(game.finished && !game.needsReply && game.tree.position == board.playing(capture))
        #expect(game.tree.lastMove == capture)
        game.restart(at: try #require(game.previousDecision))
        #expect(game.tree.position == board && game.myTurn)
        game.play(try #require(board.parse("Ke6")))
        game.discuss(miss, revision: revision)
        #expect(game.miss == nil && game.needsReply)
        let result = try await engine.customEndgameDecision(in: game.tree.history, mode: .play)
        let kept = try #require(result)
        game.discuss(kept, revision: game.revision)
        #expect(game.needsReply && game.lesson == nil)
        var coach = try LocalGame(position: board, side: .white, settings: LabSettings(mode: .coach))
        coach.play(try #require(board.parse("Ke6")))
        let checked = try await engine.customEndgameDecision(in: coach.tree.history, mode: .coach)
        let lesson = try #require(checked)
        coach.discuss(lesson, revision: coach.revision)
        #expect(coach.lesson?.played.outcome == .win && !coach.needsReply && !coach.myTurn)
        #expect(coach.lesson?.alternative != nil)
        coach.resume()
        #expect(coach.checked && coach.needsReply && coach.lesson == nil)
        coach.restart()
        #expect(!coach.checked && coach.myTurn)

        let promotion = try Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1")
        var ended = try LocalGame(position: promotion, side: .white, settings: LabSettings(mode: .coach))
        ended.play(try #require(promotion.parse("c8=Q")))
        #expect(ended.terminalLesson && ended.finished && !ended.needsReply)
        let final = try await engine.customEndgameDecision(in: ended.tree.history, mode: .coach)
        ended.discuss(try #require(final), revision: ended.revision)
        #expect(ended.finished && !ended.teaching && ended.miss == nil)
        #expect(ended.lesson?.played.title == "Stalemate" && ended.lesson?.alternative?.outcome == .win)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil)) @MainActor func customOpponentAndCancellation() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = LocalEngine(preferences: defaults)
        try await engine.connect(URL(fileURLWithPath: path))
        let board = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 0 1")
        let line = try LabLine(start: board)
        for difficulty in LabDifficulty.allCases {
            let reply = try await engine.opponentMove(in: line, settings: LabSettings(difficulty: difficulty))
            #expect(board.legalMoves.contains(reply))
        }
        let pending = Task {
            try await engine.opponentMove(in: LabLine(start: Position()), settings: LabSettings(difficulty: .maximum))
        }
        pending.cancel()
        await #expect(throws: CancellationError.self) { try await pending.value }
        engine.disconnect()
    }
}
