import Testing
@testable import Blunderstudy

struct PuzzleWaitTests {
    @Test func drawsAtMostOncePerSupplyRevisionAndOnceAtBatchEnd() {
        var wait = PuzzleWait.waiting(2)
        #expect(wait.update(revision: 2, requested: true) == .none)
        #expect(wait.update(revision: 3, requested: true) == .draw)
        #expect(wait.update(revision: 3, requested: true) == .none)
        #expect(wait.update(revision: 4, requested: false) == .draw)
        #expect(wait.update(revision: 5, requested: false) == .exhausted)
        #expect(wait.update(revision: 6, requested: false) == .none)
    }

    @Test func cancellingOrPausingDoesNotDrawAnotherPuzzle() {
        var wait = PuzzleWait.waiting(1)
        #expect(wait.update(revision: 1, requested: false) == .exhausted)
        #expect(wait == .idle)
        #expect(wait.update(revision: 2, requested: true) == .none)
    }
}
