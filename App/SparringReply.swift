import Foundation
import TrainerCore

/// A timed search and its wait share the turn start. Pauses retain the sampled
/// move and target. A new game, a flag or a resignation invalidates both.
enum SparringReply {
    @MainActor
    static func wait(for target: Duration, revision: UUID, game: () -> LocalGame,
                     resumes: AsyncStream<Void>? = nil,
                     now: () -> Duration = { SparringClock.now },
                     sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0, clock: .suspending) }) async throws {
        while true {
            try Task.checkCancellation()
            let current = game()
            guard current.revision == revision, current.needsReply, let clock = current.clock else {
                throw CancellationError()
            }
            if clock.paused {
                guard let resumes else { throw CancellationError() }
                var next = resumes.makeAsyncIterator()
                guard await next.next() != nil else { throw CancellationError() }
                continue
            }
            let instant = now()
            let delay = min(target - clock.elapsed(at: instant), clock.remaining(clock.turn, at: instant))
            if delay <= .zero { return }
            try await sleep(delay)
        }
    }
}
