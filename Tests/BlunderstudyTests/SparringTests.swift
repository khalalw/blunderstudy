import Foundation
import Testing
import TrainerCore
@testable import Blunderstudy

struct SparringTests {
    private let maia = SparringOpponent.maia(elo: 1500)

    enum Interruption: CaseIterable { case restart, takeback, resign, flag, quit }

    @Test(arguments: Interruption.allCases)
    func lateMaiaPredictionCannotChangeTheGame(_ interruption: Interruption) throws {
        let timed = interruption == .flag || interruption == .quit
        let control = timed ? SparringTimeControl(base: 10, increment: 0) : nil
        var game = try LocalGame(line: LabLine(start: Position()), side: .white, opponent: maia,
                                 control: control, now: .zero)
        if timed { game.startGame(at: .zero) }
        let opening = try #require(Position().parse("e4"))
        game.play(opening, at: .seconds(1))
        let request = game.revision
        let reply = try #require(game.tree.position.parse("e5"))
        switch interruption {
        case .restart, .takeback:
            if interruption == .restart { game.newGame() }
            else { game.restart(at: try #require(game.previousDecision)) }
            // Repeat the same opening. Legality alone cannot detect the stale result.
            game.play(opening)
            #expect(game.needsReply && game.tree.position.legalMoves.contains(reply))
        case .resign: game.resign()
        case .flag: game.expire(at: .seconds(11))
        case .quit:
            game.discard()
            let flagged = game.expire(at: .seconds(11))
            #expect(!flagged && !game.needsReply)
        }
        let current = game.revision
        let accepted = game.play(reply, replyTo: request, at: .seconds(12))
        #expect(!accepted && current != request && game.revision == current)
        #expect(game.tree.history.moves == [opening])
        #expect(game.hasRecord == (interruption == .resign || interruption == .flag))
    }

    @Test func playableOnlyWithValidSettings() throws {
        let line = try LabLine(start: Position())
        for invalid in [SparringOpponent.maia(elo: 599), .maia(elo: 2401), .stockfish(skill: -1), .stockfish(skill: 21)] {
            #expect(throws: LabError.self) { try LocalGame(line: line, side: .white, opponent: invalid) }
        }
        let max = try LocalGame(line: line, side: .white, opponent: .stockfish(skill: 20))
        #expect(max.settings.mode == .play && max.settings.difficulty == .maximum)
        let low = try LocalGame(line: line, side: .white, opponent: .stockfish(skill: 0))
        #expect(low.settings.difficulty == .practice && low.settings.skill == 0)
        let mate = try LabLine(start: Position(fen: "k6R/8/1K6/8/8/8/8/8 b - - 1 1"))
        #expect(throws: LabError.self) { try LocalGame(line: mate, side: .white, opponent: maia) }
    }

    @Test func startsFromBlackTurnWithoutCopyingEarlierDecisions() throws {
        let start = Position()
        let prefix = try LabLine(start: start, moves: [#require(start.parse("e4"))])
        var game = try LocalGame(line: prefix, side: .black, opponent: maia, coaching: true)
        #expect(game.side == .black && game.myTurn && !game.awaitingCoach && !game.canResign)
        game.resign()
        #expect(!game.hasRecord && !game.finished)
        game.play(try #require(game.tree.position.parse("e5")))
        let feedback = game.revision
        #expect(game.awaitingCoach && !game.needsReply && game.lesson == nil)
        let knight = try #require(game.tree.position.parse("Nf3"))
        let early = game.play(knight, replyTo: feedback)
        #expect(!early)
        game.resume()
        let before = game.revision
        #expect(before != feedback && !game.awaitingCoach && game.needsReply)
        game.play(knight, replyTo: before)
        #expect(game.tree.ply == 2 && game.myTurn && game.previousDecision == 0)
        game.restart(at: try #require(game.previousDecision))
        #expect(game.tree.position == prefix.board && game.tree.history.moves == prefix.moves && game.myTurn)
        game.play(try #require(game.tree.position.parse("c5")))
        game.resume()
        let stale = game.play(knight, replyTo: before)
        #expect(!stale && game.needsReply && !game.hasRecord)
        let pending = game.revision
        game.resign()
        let late = game.play(knight, replyTo: pending)
        #expect(!late && game.hasRecord && !game.needsReply && game.finished)
        let saved = try game.completedGame()
        #expect(saved.side == .black && saved.opponent == "Maia" && saved.game.positions.first == prefix.board)
        #expect(saved.game.san == ["c5"] && saved.game.tags["Result"] == "1-0")
        #expect(saved.game.tags["SparringCoached"] == "yes" && saved.game.tags["SparringAssisted"] == "yes")
        let replay = try game.completedGame()
        #expect(saved.id == replay.id)
        game.newGame()
        #expect(!game.hasRecord && game.myTurn && game.tree.continuations.isEmpty && game.tree.position == prefix.board)
    }

    @Test func opponentStartsAndRestartCancelsPendingMove() throws {
        let line = try LabLine(start: Position())
        var game = try LocalGame(line: line, side: .black, opponent: maia, coaching: true)
        #expect(!game.awaitingCoach && game.needsReply && game.previousDecision == nil)
        let e4 = try #require(line.board.parse("e4"))
        let old = game.revision
        game.newGame()
        let stale = game.play(e4, replyTo: old)
        #expect(!stale && game.tree.ply == 0)
        game.play(e4, replyTo: game.revision)
        #expect(game.myTurn && !game.canResign && game.previousDecision == nil)
        var copy = game.analyze()
        copy.goBack(to: 0)
        #expect(copy.position == line.board && copy.continuations == [e4] && game.tree.ply == 1)
        game.play(try #require(game.tree.position.parse("e5")))
        #expect(game.awaitingCoach && game.previousDecision == 1)
        #expect(throws: LabError.self) { try game.completedGame() }
    }

    @Test @MainActor func matingGameIsSavedOnceAndRematchIsSeparate() throws {
        let start = try Position(fen: "k7/8/1K6/8/8/8/8/7R w - - 0 1")
        let mate = try #require(start.parse("Rh8#"))
        var game = try LocalGame(line: LabLine(start: start), side: .white, opponent: maia, coaching: true)
        let library = Library()
        library.useTemporaryLibrary()
        for count in 1...2 {
            game.play(mate)
            #expect(game.finished && !game.terminalLesson && !game.awaitingCoach && !game.needsReply)
            #expect(game.status == "Checkmate · You win")
            game.restart()
            #expect(game.hasRecord)
            let saved = try game.completedGame()
            try library.saveSparring(saved)
            try library.saveSparring(game.completedGame())
            #expect(library.games.count == count && library.analyses[saved.id]?.state == .queued)
            #expect(saved.game.tags["Result"] == "1-0" && saved.game.san == ["Rh8#"])
            game.newGame()
        }
        var black = try LocalGame(line: LabLine(start: start), side: .black, opponent: maia)
        black.play(mate, replyTo: black.revision)
        #expect(black.status == "Checkmate · Maia wins")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1")) @MainActor
    func sparringPlaysThroughMissedWins() async throws {
        let board = try Position(fen: "4k3/R3p3/8/3K4/8/8/8/8 w - - 0 1")
        var game = try LocalGame(line: LabLine(start: board), side: .white, opponent: .stockfish(skill: 5))
        game.play(try #require(board.parse("Rxe7+")))
        let miss = try await LocalEngine().customEndgameDecision(in: game.tree.history, mode: .play)
        game.discuss(try #require(miss), revision: game.revision)
        #expect(!game.finished && game.miss == nil && game.needsReply)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_MAIA"] == "1" &&
                    ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil)) @MainActor
    func localOpponentsPlayWithFeedbackAndHistory() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = LocalEngine(preferences: defaults)
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: path))
        defer { engine.disconnect() }
        let player = MaiaOpponent()
        var game = try LocalGame(line: LabLine(start: Position()), side: .white, opponent: maia, coaching: true)
        for _ in 0..<12 where !game.finished {
            let history = game.tree.history
            if game.myTurn {
                let move = try await engine.opponentMove(in: history, settings: LabSettings(difficulty: .practice))
                game.play(move)
                if game.awaitingCoach {
                    if game.tree.ply == 1 {
                        let check = try await engine.evaluate(position: history.board, initial: history.board.fen,
                                                              prefix: [], move: move)
                        #expect(history.board.parse(check.best) != nil)
                    }
                    game.resume()
                }
            } else {
                let reply = try await player.reply(in: history, elo: 1500)
                game.play(reply, replyTo: game.revision)
            }
            #expect(game.tree.history.moves.count == history.moves.count + 1)
        }
        await player.stop()
        #expect(game.tree.ply == 12 || game.finished)
        #expect(!engine.remoteScreening && engine.workerRunning == 0)
    }
}
