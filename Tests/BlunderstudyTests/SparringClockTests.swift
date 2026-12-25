import Testing
import TrainerCore
@testable import Blunderstudy

struct SparringClockTests {
    private let rapid = SparringTimeControl(base: 600, increment: 0)!
    private let increment = SparringTimeControl(base: 900, increment: 10)!

    @Test func blackCanStartAndEachMoverGetsExactlyOneIncrement() {
        let start = Duration.seconds(42_000)
        var clock = SparringClock(control: increment, turn: .black, now: start)
        let first = start + .milliseconds(3_764)
        #expect(clock.remaining(.white, at: first) == .seconds(900))
        #expect(clock.remaining(.black, at: first) == .milliseconds(896_236))
        let played = clock.move(at: first)
        #expect(played)
        #expect(clock.turn == .white && clock.elapsed(at: first) == .zero)
        let second = first + .milliseconds(11_739)
        #expect(clock.remaining(.black, at: second) == .milliseconds(906_236))
        let replied = clock.move(at: second)
        let continued = clock.move(at: second + .milliseconds(6))
        #expect(replied && continued)
        #expect(clock.readings == [90_624, 89_827, 91_623])
    }

    @Test func simultaneousMoveAndFlagAlwaysFlagInEitherCallbackOrder() {
        for pollFirst in [true, false] {
            var clock = SparringClock(control: increment, turn: .black, now: .seconds(10))
            let deadline = Duration.seconds(910)
            #expect(clock.check(at: deadline - .nanoseconds(1)) == nil)
            if pollFirst { #expect(clock.check(at: deadline) == .black) }
            let played = clock.move(at: deadline)
            #expect(!played)
            #expect(clock.check(at: deadline) == .black)
            clock.pause(at: deadline)
            clock.resume(at: deadline + .seconds(1))
            clock.stop(at: deadline + .seconds(2))
            #expect(clock.flagged == .black && !clock.paused)
            #expect(clock.remaining(.black, at: deadline) == .zero)
            #expect(clock.remaining(.white, at: deadline) == .seconds(900))
            #expect(clock.readings.isEmpty)
        }
    }

    @Test func roundingThePGNDoesNotGiveExtraPlayingTime() {
        var clock = SparringClock(control: rapid, turn: .white, now: .zero)
        let justInTime = Duration.seconds(600) - .nanoseconds(1)
        let played = clock.move(at: justInTime)
        let replied = clock.move(at: justInTime)
        #expect(played && replied)
        #expect(clock.readings == [1, 60_000])
        #expect(clock.remaining(.white, at: justInTime) == .nanoseconds(1))
        let late = clock.move(at: .seconds(600))
        #expect(!late)
        #expect(clock.flagged == .white)
    }

    @Test func sleepAndBoardHoldsPreserveElapsedThinkTime() {
        var clock = SparringClock(control: rapid, turn: .white, now: .seconds(1))
        clock.pause(at: .seconds(6))
        clock.pause(at: .seconds(9))
        let duringPause = clock.move(at: .seconds(60))
        #expect(clock.paused && !duringPause)
        #expect(clock.check(at: .seconds(86_400)) == nil)
        #expect(clock.elapsed(at: .seconds(86_400)) == .seconds(5))
        clock.resume(at: .seconds(86_400))
        clock.resume(at: .seconds(86_402))
        clock.pause(at: .seconds(86_403))
        clock.resume(at: .seconds(90_000))
        #expect(clock.elapsed(at: .seconds(90_001)) == .seconds(9))
        let played = clock.move(at: .seconds(90_001))
        #expect(played)
        #expect(clock.readings == [59_100])
        #expect(clock.elapsed(at: .seconds(90_001)) == .zero)
        // Switching applications leaves the clock running even without UI ticks.
        #expect(clock.check(at: .seconds(91_000)) == .black)
        #expect(clock.remaining(.white, at: .seconds(91_000)) == .seconds(591))
    }

    @Test func stoppingDuringAThinkOrHoldIsTerminal() {
        for wasPaused in [true, false] {
            var clock = SparringClock(control: rapid, turn: .white, now: .zero)
            let played = clock.move(at: .seconds(1))
            #expect(played)
            if wasPaused { clock.pause(at: .seconds(12)) }
            clock.stop(at: .seconds(15))
            clock.resume(at: .seconds(16))
            let late = clock.move(at: .seconds(17))
            #expect(!late)
            #expect(clock.check(at: .seconds(20_000)) == nil)
            #expect(clock.remaining(.black, at: .seconds(20_000)) == .seconds(wasPaused ? 589 : 586))
            #expect(clock.readings == [59_900])
        }
    }

    @Test func sleepOrResignationAtTheDeadlineCannotEraseAFlag() {
        var clock = SparringClock(control: rapid, turn: .white, now: .seconds(2))
        let stale = clock.move(at: .seconds(1))
        #expect(!stale)
        clock.pause(at: .seconds(602))
        #expect(!clock.paused && clock.flagged == .white)
        clock = SparringClock(control: rapid, turn: .black, now: .seconds(700))
        #expect(clock.flagged == nil && clock.readings.isEmpty)
        clock.stop(at: .seconds(1_301))
        #expect(clock.flagged == .black)
    }
}
