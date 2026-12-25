import Foundation
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor
struct TrainingBoardTests {
    private let owner = UUID()
    private let start = Position()
    private let defaults = UserDefaults(suiteName: "TrainingBoardTests-" + UUID().uuidString)!

    private func newBoard(now: @escaping () -> Double = { 0 }) -> TrainingBoard {
        let board = TrainingBoard(defaults: defaults, delay: .zero, connect: { _ in }, now: now)
        board.select(true)
        return board
    }

    private func reading(_ position: Position, _ orientation: BoardPerspective = .white) throws -> ChessnutPlacement {
        try #require(ChessnutPlacement(pieces: Array(position.pieces))).oriented(orientation)
    }

    @Test(arguments: BoardPerspective.allCases)
    func copyAndCaptureInOneBatch(_ orientation: BoardPerspective) async throws {
        let board = newBoard()
        let before = start.playing(try #require(start.parse("e4")))
        let move = try #require(before.parse("d5"))
        let next = before.playing(move)
        let capture = try #require(next.parse("exd5"))
        let solved = try reading(next.playing(capture), orientation)
        var answers = [Move]()
        board.mount(TrainingTurn(id: "second", position: next, phase: .answer, previous: before,
                                 lastMove: move, play: { answers.append($0) }), owner: owner)
        board.receive(try reading(before, orientation))
        #expect(board.status == .copying("d5"))
        // Arranging a board directly to a solution cannot count as solving.
        board.receive(solved)
        await board.waitForSettlement()
        #expect(answers.isEmpty && board.awaitingSync)
        board.receive(try reading(next, orientation))
        #expect(board.orientation == orientation && !board.awaitingSync)
        board.receive(solved)
        board.receive(solved)
        await board.waitForSettlement()
        board.receive(solved)
        await board.waitForSettlement()
        #expect(answers == [capture])
    }

    @Test func rearrangementCannotBecomeAnAnswer() async throws {
        let board = newBoard()
        var count = 0
        let root = try reading(start)
        let after = try reading(start.playing(#require(start.parse("e4"))))
        board.mount(TrainingTurn(id: "exercise", position: start, phase: .answer,
                                 play: { _ in count += 1 }), owner: owner)
        for removed in [Array(0..<64), [4, 60], [10, 12]] {
            board.receive(root)
            var pieces = root.pieces
            for index in removed { pieces[index] = " " }
            board.receive(ChessnutPlacement(pieces: pieces))
            board.receive(after)
            await board.waitForSettlement()
            #expect(board.awaitingSync && count == 0)
        }
        board.receive(root)
        board.receive(after)
        await board.waitForSettlement()
        #expect(count == 1)
    }

    @Test func unfinishedOrCancelledMovesCannotSubmit() async throws {
        let board = newBoard()
        let root = try reading(start)
        let after = try reading(start.playing(#require(start.parse("e4"))))
        var lifted = Array(start.pieces)
        lifted[12] = " "
        let partial = try #require(ChessnutPlacement(pieces: lifted))
        let turn = TrainingTurn(id: "exercise", position: start, phase: .answer,
                                play: { _ in Issue.record("Stale move accepted") })
        for phase in [TrainingTurn.Phase.leadIn, .reply, .checking, .feedback] {
            board.mount(turn, owner: owner)
            board.receive(root)
            board.receive(partial)
            await board.waitForSettlement()
            board.receive(root)
            board.receive(after)
            let covered = TrainingTurn(id: turn.id, position: start, phase: phase, play: turn.play)
            board.mount(covered, owner: owner)
            board.receive(root)
            board.receive(after)
            await board.waitForSettlement()
            #expect(board.status == .idle)
        }
        for stop in [{ board.receive(nil) }, { board.sleep() }, { board.leave(owner) },
                     { board.manual = .black }, { board.select(false) }] {
            board.manual = nil
            board.mount(turn, owner: owner)
            board.receive(root)
            board.receive(after)
            stop()
            board.receive(after)
            await board.waitForSettlement()
        }
    }

    @Test func sensorLayoutOverrideAndHintOnlyExposeTheCurrentBoard() throws {
        let board = newBoard()
        board.focus(true)
        board.manual = .black
        var turn = TrainingTurn(id: "drill", position: start, phase: .answer, play: { _ in })
        board.mount(turn, owner: owner)
        board.receive(try reading(start))
        guard case .setup(let text) = board.status else { Issue.record("Wrong layout armed"); return }
        #expect(text.contains("reversed") && !board.focused)
        board.manual = nil
        board.receive(try reading(start))
        #expect(board.focused)
        turn.showingHint = true
        board.mount(turn, owner: owner)
        board.receive(try reading(start))
        #expect(!board.focused && !board.awaitingSync)
        board.leave(UUID())
        #expect(board.owner == owner)
    }

    @Test func inputAndThinkingAreSeparateFromPlacementAndRecovery() async throws {
        var time = 0.0
        let board = newBoard { time }
        board.focus(true)
        var context: TrainingContext?
        let turn = TrainingTurn(id: "first", position: start, phase: .answer, play: { _ in context = board.interaction })
        board.mount(turn, owner: owner)
        time = 9
        board.receive(try reading(start))
        time = 12
        board.receive(nil)
        time = 16
        board.receive(try reading(start))
        time = 18
        board.leave(owner)
        time = 70
        board.mount(turn, owner: owner)
        board.receive(try reading(start))
        time = 71
        var pieces = Array(start.pieces)
        pieces[12] = " "
        let partial = try #require(ChessnutPlacement(pieces: pieces))
        board.receive(partial)
        time = 73
        board.receive(try reading(start.playing(#require(start.parse("e4")))))
        await board.waitForSettlement()
        #expect(context == TrainingContext(presentation: .physical, input: .chessnut, checkAlerts: false,
                                           setupSeconds: 9, decisionSeconds: 6, handlingSeconds: 2,
                                           interruptionSeconds: 4))
        board.select(false)
        time = 75
        #expect(board.interaction?.presentation == .mixed && board.interaction?.input == .screen)
        #expect(board.decisionSeconds(fallback: 75) == 8)
        board.leave(owner)
    }

    @Test(arguments: [
        ("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1", "O-O"),
        ("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 2", "exd6"),
        ("8/k1P5/2K5/8/8/8/8/8 w - - 0 1", "c8=N")
    ])
    func specialMoves(_ fixture: (String, String)) async throws {
        let position = try Position(fen: fixture.0)
        let move = try #require(position.parse(fixture.1))
        let board = newBoard()
        var answers = [Move]()
        board.mount(TrainingTurn(id: "exercise", position: position, phase: .answer,
                                 play: { answers.append($0) }), owner: owner)
        board.receive(try reading(position))
        if fixture.1 == "O-O" {
            board.receive(try reading(position.playing(#require(position.parse("Rf1")))))
            await board.waitForSettlement()
            #expect(answers.isEmpty)
        }
        board.receive(try reading(position.playing(move)))
        await board.waitForSettlement()
        #expect(answers == [move])
    }
}
