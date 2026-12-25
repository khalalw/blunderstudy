import TrainerCore

/// Each action supplies one monotonic timestamp. UI refreshes never debit time.
/// The caller pauses for sleep and board synchronization. App switches keep time running.
struct SparringClock {
    private static let origin = SuspendingClock.now
    static var now: Duration { origin.duration(to: SuspendingClock.now) }

    let control: SparringTimeControl
    private(set) var turn: BoardPerspective
    /// Post-increment PGN readings, one per committed ply, in centiseconds.
    private(set) var readings: [Int] = []
    /// A pause and resume may both arrive before SwiftUI draws a frame.
    private(set) var resumes = 0

    private enum State { case running, paused, stopped, flagged }
    private var state = State.running
    private var since: Duration
    private var spent: Duration = .zero
    private var white: Duration
    private var black: Duration

    init(control: SparringTimeControl, turn: BoardPerspective, now: Duration) {
        self.control = control
        self.turn = turn
        since = now
        white = .seconds(control.base)
        black = white
    }

    var turnBudget: Duration { turn == .white ? white : black }
    var paused: Bool { state == .paused }
    var flagged: BoardPerspective? { state == .flagged ? turn : nil }

    /// Includes inference and any previous active segments of this turn.
    func elapsed(at now: Duration) -> Duration {
        let current = state == .running ? max(.zero, now - since) : .zero
        return min(turnBudget, spent + current)
    }

    func remaining(_ side: BoardPerspective, at now: Duration) -> Duration {
        let balance = side == .white ? white : black
        return side == turn ? balance - elapsed(at: now) : balance
    }

    /// A flag at the deadline takes precedence even if a move arrives before
    /// the next timer callback. Neither a pause nor a resignation revives it.
    @discardableResult
    mutating func check(at now: Duration) -> BoardPerspective? {
        if state == .running, remaining(turn, at: now) == .zero {
            spent = turnBudget
            state = .flagged
        }
        return flagged
    }

    /// The game validates legality and the reply token before advancing.
    @discardableResult
    mutating func move(at now: Duration) -> Bool {
        guard state == .running, now >= since, check(at: now) == nil else { return false }
        let next = remaining(turn, at: now) + .seconds(control.increment)
        if turn == .white { white = next } else { black = next }
        readings.append(Self.centiseconds(next))
        turn = turn == .white ? .black : .white
        since = now
        spent = .zero
        return true
    }

    /// Freeze only once. Overlapping holds are resolved by the game before resume.
    mutating func pause(at now: Duration) {
        guard state == .running, check(at: now) == nil else { return }
        spent = elapsed(at: now)
        since = max(now, since)
        state = .paused
    }

    mutating func resume(at now: Duration) {
        guard paused, now >= since else { return }
        resumes += 1
        since = now
        state = .running
    }

    /// Freeze the final balances, including when a game ends during a hold.
    mutating func stop(at now: Duration) {
        pause(at: now)
        if paused { state = .stopped }
    }

    /// Round up only at the presentation boundary. Any positive balance is
    /// visible, and repeated sub-centisecond charges still accumulate exactly.
    static func centiseconds(_ value: Duration) -> Int {
        let parts = max(.zero, value).components
        let unit: Int64 = 10_000_000_000_000_000
        return Int(parts.seconds * 100 + (parts.attoseconds + unit - 1) / unit)
    }
}
