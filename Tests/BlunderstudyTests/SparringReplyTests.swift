import Foundation
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor struct SparringReplyTests {
    private func opponentTurn() throws -> LocalGame {
        var game = try LocalGame(line: LabLine(start: Position()), side: .black, opponent: .maia(elo: 1500),
                                 control: SparringTimeControl(base: 10, increment: 0), now: .zero)
        game.startGame(at: .zero)
        return game
    }

    @Test func inferenceCountsAndTheOpponentCanFlag() async throws {
        var game = try opponentTurn()
        let ticket = game.revision
        var time = Duration.seconds(3)
        try await SparringReply.wait(for: .seconds(5), revision: ticket, game: { game },
                                     now: { time }, sleep: { time += $0 })
        #expect(time == .seconds(5))
        try await SparringReply.wait(for: .zero, revision: ticket, game: { game },
                                     now: { time }, sleep: { _ in Issue.record("Instant must not wait") })
        try await SparringReply.wait(for: .seconds(11), revision: ticket, game: { game },
                                     now: { time }, sleep: { time += $0 })
        #expect(time == .seconds(10))
        let played = game.play(try #require(Position().parse("d4")), replyTo: ticket, at: time)
        #expect(!played && game.clock?.flagged == .white && game.tree.ply == 0)
    }

    @Test func waitPreservesTargetThroughPauseAndRejectsRestart() async throws {
        var game = try opponentTurn()
        let ticket = game.revision
        game.setBoard(.disconnected, at: .seconds(2))
        var time = Duration.seconds(8)
        let (events, signal) = AsyncStream<Void>.makeStream()
        Task {
            game.setBoard(.screen, at: time)
            signal.yield()
        }
        try await SparringReply.wait(for: .seconds(4), revision: ticket, game: { game }, resumes: events,
                                     now: { time }, sleep: { time += $0 })
        #expect(time == .seconds(10))
        do {
            try await SparringReply.wait(for: .seconds(8), revision: ticket, game: { game }, now: { time }) { _ in
                game.newGame(at: time)
            }
            Issue.record("Stale turn")
        } catch is CancellationError {}
        #expect(game.preparing && game.tree.ply == 0)
    }

    @Test func readyReplyResumesWithoutPollingAwayItsLastMilliseconds() async throws {
        var game = try opponentTurn()
        let ticket = game.revision
        game.setBoard(.disconnected, at: .milliseconds(9_960))
        let (events, signal) = AsyncStream<Void>.makeStream()
        Task {
            game.setBoard(.linked, at: .seconds(20))
            signal.yield()
        }
        try await SparringReply.wait(for: .zero, revision: ticket, game: { game }, resumes: events,
                                     now: { .seconds(20) }, sleep: { _ in Issue.record("Unexpected delay") })
        let move = try #require(Position().parse("e4"))
        let accepted = game.play(move, replyTo: ticket, at: .seconds(20))
        #expect(accepted && game.clock?.readings == [4])
    }

    @Test func cancellationWhileDisconnectedDoesNotRequireReconnect() async throws {
        var game = try opponentTurn()
        game.setBoard(.disconnected, at: .seconds(1))
        let (events, signal) = AsyncStream<Void>.makeStream()
        defer { signal.finish() }
        let (started, entered) = AsyncStream<Void>.makeStream()
        let task = Task {
            try await SparringReply.wait(for: .zero, revision: game.revision, game: {
                entered.yield()
                return game
            }, resumes: events)
        }
        for await _ in started { break }
        task.cancel()
        do { try await task.value; Issue.record("Wait ignored cancellation") }
        catch is CancellationError {}
    }

    @Test func cancellationDuringWaitDoesNotPublish() async throws {
        let game = try opponentTurn()
        let (events, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            try await SparringReply.wait(for: .seconds(5), revision: game.revision, game: { game }, now: { .zero }) { _ in
                signal.yield()
                try await Task.sleep(for: .seconds(30))
            }
        }
        for await _ in events { break }
        task.cancel()
        do { try await task.value; Issue.record("Wait ignored cancellation") }
        catch is CancellationError {}
    }

    @Test func presetsAndEditingAnInvalidCustomTime() {
        var timing = SparringTimeChoice()
        #expect(timing.valid && !timing.timed && timing.control == nil)
        timing.preset = .ten
        #expect(timing.control == SparringTimeControl(base: 600, increment: 0))
        timing.preset = .fifteen
        #expect(timing.control == SparringTimeControl(base: 900, increment: 10))
        timing.preset = .custom
        timing.minutes = "180"
        timing.seconds = "1"
        #expect(!timing.valid)
        timing.minutes = "0"
        #expect(timing.valid)
        timing.increment = "61"
        #expect(!timing.valid)
        timing.seconds = "0"
        timing.increment = "0"
        #expect(!timing.valid)
    }
}
