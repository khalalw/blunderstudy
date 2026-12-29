import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor
struct PuzzleLeadInTests {
    @Test func dailyClockExcludesBoardSetupHandlingAndRecoveryAcrossCheckpoints() {
        var now = 0.0
        let clock = DecisionClock { now }
        clock.checkpoint(active: true)
        clock.setAwaitingSync(true)
        clock.setReady(true)
        now = 20
        #expect(clock.delta == 0)
        clock.setAwaitingSync(false)
        now = 25
        clock.setAwaitingSync(true)
        now = 40
        clock.setAwaitingSync(true)
        #expect(clock.delta == 5)
        clock.checkpoint(active: true)
        now = 50
        #expect(clock.delta == 0)
        clock.setAwaitingSync(false)
        now = 52
        clock.setAwaitingSync(true)
        now = 55
        clock.setAwaitingSync(false)
        now = 57
        #expect(clock.delta == 4)

        // The move consumes the saved five seconds plus this four-second delta.
        // No time carries into the next decision, including the opponent reply.
        clock.setReady(false)
        clock.setAwaitingSync(true)
        now = 62
        clock.setReady(true)
        now = 75
        clock.setAwaitingSync(false)
        now = 78
        #expect(clock.delta == 3)
    }

    @Test func steppingBeforeCommitIsReadOnlyAndCancellationUnlocks() async throws {
        let rewind = PuzzleRewind()
        for _ in 0..<2 {
            rewind.back()
            #expect(rewind.previous && rewind.locked)
            rewind.play()
            let id = try #require(rewind.playback)
            await rewind.animate(id: id, speed: .slow, reduceMotion: true)
            #expect(!rewind.locked)
        }
        rewind.play()
        let id = try #require(rewind.playback)
        let task = Task { await rewind.animate(id: id, speed: .normal, reduceMotion: false) }
        await Task.yield()
        #expect(rewind.locked)
        task.cancel()
        await task.value
        #expect(!rewind.locked)
    }

    @Test func rewindReachesSetupAndRetracesEveryVisibleMove() throws {
        let start = try Position(fen: "5r1k/4bNpp/4Q3/8/q7/8/5PPP/6K1 b - - 0 1")
        let setup = try #require(start.parse("Kg8"))
        let root = start.playing(setup)
        let moves = ["f7h6", "g8h8", "e6g8", "f8g8"]
        let history = PuzzleHistory(root: root, previous: start, setup: setup, moves: moves)
        let frames = (0...history.count).reversed().map { history.frame(stepsBack: $0) }
        #expect(frames.map(\.ply) == [-1, 0, 1, 2, 3, 4])
        #expect(frames.compactMap { $0.lastMove?.uci } == [setup.uci] + moves)
        #expect(history.frame(stepsBack: 100).position == start)
        #expect(history.frame(stepsBack: -1) == history.frame())
        #expect(history.prior == frames[4].position)
        #expect(history.frame().position.parse("Nf7#") != nil)
        for (a, b) in zip(frames, frames.dropFirst()) {
            #expect(a.transition(to: b)?.backwards == false)
            #expect(b.transition(to: a)?.backwards == true)
        }
    }

    @Test func diagramOrInvalidSetupStopsAtFirstDecision() throws {
        let start = Position()
        let root = start.playing(try #require(start.parse("e4")))
        let wrong = try #require(start.parse("d4"))
        for setup in [nil, wrong] {
            let history = PuzzleHistory(root: root, previous: setup == nil ? nil : start, setup: setup,
                                        moves: ["e7e5", "g1f3"])
            #expect(history.count == 2)
            #expect(history.frame(stepsBack: 3) == ReplayFrame(position: root, ply: 0, lastMove: nil))
            #expect(history.frame().position.turn == .black)
        }
        let empty = PuzzleHistory(root: root, previous: nil, setup: nil, moves: [])
        #expect(empty.count == 0 && empty.prior == nil)
    }

    @Test func replayCanPauseAndAStaleTaskCannotUnlockTheNextReplay() async throws {
        let rewind = PuzzleRewind()
        rewind.start(limit: 3)
        rewind.play()
        let first = try #require(rewind.playback)
        let task = Task { await rewind.animate(id: first, speed: .fast, reduceMotion: false) }
        let deadline = ContinuousClock.now + .seconds(3)
        while rewind.distance == 3 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(rewind.distance == 2 && rewind.locked)
        rewind.pause()
        rewind.play()
        let replacement = try #require(rewind.playback)
        task.cancel()
        await task.value
        #expect(rewind.distance == 2 && rewind.playback == replacement)
        await rewind.animate(id: replacement, speed: .off, reduceMotion: false)
        #expect(!rewind.locked && rewind.distance == 0)
    }

    @Test func setupSlidesToDecisionBeforeEnablingInput() async throws {
        let board = Position()
        let move = try #require(board.parse("e4"))
        let decision = board.playing(move)
        let from = ReplayFrame(position: board, ply: -1, lastMove: nil)
        let to = ReplayFrame(position: decision, ply: 0, lastMove: move)
        let transition = try #require(from.transition(to: to))
        #expect(!transition.backwards && transition.slides.first?.to == move.to)

        let intro = PuzzleLeadIn()
        #expect(intro.active && intro.showsPrevious(enabled: true, speed: .slow, reduceMotion: false))
        let task = Task {
            await intro.start(from: board, move: move, to: decision, enabled: true, speed: .slow, reduceMotion: false)
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while intro.before && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!intro.before && intro.active)
        await task.value
        #expect(!intro.before && !intro.active)
    }

    @Test func leadInFollowsReplaySpeed() {
        #expect(ReplaySpeed.off.setupDelay == .zero)
        #expect(ReplaySpeed.fast.setupDelay == .milliseconds(80))
        #expect(ReplaySpeed.normal.setupDelay == .milliseconds(140))
        #expect(ReplaySpeed.slow.setupDelay == .milliseconds(400))
    }

    @Test func missingInconsistentAndDisabledMovesSkipSetup() async throws {
        let board = Position()
        let move = try #require(board.parse("d4"))
        let decision = board.playing(move)
        let illegal = try #require(decision.parse("e5"))
        for (enabled, speed, reduced) in [(false, ReplaySpeed.fast, false), (true, .off, false), (true, .slow, true)] {
            let intro = PuzzleLeadIn()
            #expect(!intro.showsPrevious(enabled: enabled, speed: speed, reduceMotion: reduced))
            await intro.start(from: board, move: move, to: decision, enabled: enabled, speed: speed, reduceMotion: reduced)
            #expect(!intro.active && !intro.before)
        }
        let mismatched = try #require(board.parse("e4"))
        let inputs: [(Position?, Move?)] = [(nil, move), (board, nil), (board, illegal), (board, mismatched)]
        for (previous, candidate) in inputs {
            let intro = PuzzleLeadIn()
            await intro.start(from: previous, move: candidate, to: decision, enabled: true, speed: .normal, reduceMotion: false)
            #expect(!intro.active && !intro.before)
        }
    }

    @Test func cancelledSetupCannotUnlockAReplacement() async throws {
        let board = Position()
        let move = try #require(board.parse("e4"))
        let intro = PuzzleLeadIn()
        func begin() async -> Task<Void, Never> {
            let (started, signal) = AsyncStream<Void>.makeStream()
            let task = Task { @MainActor in
                // The test can't resume on this actor until start suspends.
                signal.yield()
                await intro.start(from: board, move: move, to: board.playing(move),
                                  enabled: true, speed: .normal, reduceMotion: false)
            }
            for await _ in started { break }
            return task
        }
        let first = await begin()
        let replacement = await begin()
        first.cancel()
        await first.value
        // Input stays locked during both the setup delay and the slide.
        #expect(intro.active)
        replacement.cancel()
        await replacement.value
        #expect(!intro.active && !intro.before)
    }
}
