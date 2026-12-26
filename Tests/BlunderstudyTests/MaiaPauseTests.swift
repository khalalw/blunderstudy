import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor
struct MaiaPauseTests {
    @Test func setupAndGamesExcludeBackgroundInference() {
        func allowed(_ page: Page, locked: Bool = false, atRoot: Bool = true) -> Bool {
            CommandAccess(locked: locked, fetching: false, inSettings: false,
                          atRoot: atRoot, canImport: false).allowsIdleAnalysis(on: page)
        }
        #expect(allowed(.today))
        #expect(!allowed(.today, locked: true))
        #expect(!allowed(.play))
        #expect(!allowed(.games, atRoot: false))
        #expect(!allowed(.library, atRoot: false))
        #expect(!allowed(.train, atRoot: false))
    }

    @Test func newCheckpointsCoalesceWithoutCancellingACurrentPosition() async {
        let queue = MaiaRankQueue()
        var passes = 0
        queue.update(1) {
            passes += 1
            if passes == 1 {
                for revision in 2...4 {
                    queue.update(revision) { Issue.record("Unexpected concurrent pass") }
                }
                #expect(!Task.isCancelled)
            }
        }
        await queue.task?.value
        #expect(passes == 2)
        queue.update(4) { Issue.record("Repeated completed revision") }
        #expect(queue.task == nil)
    }

    @Test func pauseAndResumeWaitForTheOldProcessToTearDown() async {
        let queue = MaiaRankQueue()
        var order = [String]()
        queue.update(1) {
            order.append("started")
            queue.update(nil) { Issue.record("Started during a hold") }
            #expect(Task.isCancelled)
            queue.update(1) { order.append("resumed") }
            await Task.yield()
            order.append("closed")
        }
        await queue.task?.value
        await queue.task?.value
        #expect(order == ["started", "closed", "resumed"])
    }
}
