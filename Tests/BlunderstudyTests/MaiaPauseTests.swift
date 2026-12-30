import Foundation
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
        #expect(allowed(.games))
        #expect(!allowed(.today, locked: true))
        #expect(!allowed(.play))
        #expect(!allowed(.games, atRoot: false))
        #expect(!allowed(.library, atRoot: false))
        #expect(!allowed(.train, atRoot: false))
    }

    @Test(arguments: [false, true])
    func murphyRequiresOptInIdlePowerAndAConnectedStockfish19(optIn: Bool) async throws {
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        if optIn { preferences.set(true, forKey: "murphy.watch") }
        let library = Library(preferences: preferences)
        let session = UUID()
        func pending(_ hold: AnalysisHold? = nil, enabled: Bool = true, reportPractice: Bool = false,
                     name: String = "Stockfish 19", connected: Bool = true) -> BackgroundAnalysis.MurphyPass? {
            BackgroundAnalysis.pendingMurphy(library, enabled: enabled, reportPractice: reportPractice, hold: hold,
                                             engine: name, session: connected ? session : nil)
        }
        #expect(pending() == nil)
        await library.open(file: folder.appendingPathComponent("test.sqlite"))
        #expect(pending() == nil)
        let game = try #require(PGN.parse(Data("1.e4 e5 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        library.confirmImport([item])
        if !optIn {
            #expect(pending() == nil)
            return
        }
        let pass = try #require(pending())
        #expect(pass.session == session)
        #expect(pending(connected: false) == nil)
        #expect(pending(enabled: false) == nil)
        #expect(pending(reportPractice: true) == nil)
        #expect(pending(name: "Stockfish 19.1") == nil)
        for hold in [AnalysisHold.lowPower, .hot, .sleeping, .unknown] {
            #expect(pending(hold) == nil)
        }
        library.setAnalysis(.queued, for: [item])
        #expect(library.hasQueuedAnalysis)
        #expect(pending() == pass)
        library.setAnalysis(.idle, for: [item])
        #expect(pending() == pass)
        library.remove(item)
        #expect(pending() == nil)
        library.confirmImport([item])
        let reimport = try #require(pending())
        #expect(reimport.revision != pass.revision)

        let temporary = Library(preferences: preferences)
        temporary.useTemporaryLibrary()
        temporary.confirmImport([item])
        #expect(BackgroundAnalysis.pendingMurphy(temporary, enabled: true, reportPractice: false, hold: nil,
                                                 engine: "Stockfish 19", session: session) == nil)
    }

    @Test func changedGameSnapshotCancelsTheCurrentMurphyPass() async {
        let murphy = IdleAnalysisQueue(priority: .background)
        let session = UUID()
        var order = [String]()
        murphy.update(1, session: session) {
            murphy.update(2, session: session) { order.append("resumed") }
            #expect(Task.isCancelled)
            await Task.yield()
            order.append("closed")
        }
        await murphy.task?.value
        await murphy.task?.value
        #expect(order == ["closed", "resumed"])
    }

    @Test func engineReplacementDrainsMurphyButDoesNotDelayMaiaRanking() async {
        let murphy = IdleAnalysisQueue(priority: .background)
        let ranks = IdleAnalysisQueue()
        let replacement = UUID()
        var order = [String]()
        murphy.update(1, session: UUID()) {
            order.append("started")
            ranks.update(1) { order.append("ranked") }
            await ranks.task?.value
            murphy.update(1, session: replacement) { order.append("replaced") }
            #expect(Task.isCancelled)
            await Task.yield()
            order.append("closed")
        }
        await murphy.task?.value
        await murphy.task?.value
        murphy.update(1, session: replacement) { Issue.record("Repeated completed revision") }
        murphy.update(1, session: UUID()) { order.append("reconnected") }
        await murphy.task?.value
        #expect(order == ["started", "ranked", "closed", "replaced", "reconnected"])
    }

    @Test func unrelatedSavesDoNotScheduleAnotherPass() async {
        let library = Library()
        library.useTemporaryLibrary()
        let queue = IdleAnalysisQueue()
        var passes = 0
        queue.update(library.maiaRevision) { passes += 1 }
        await queue.task?.value
        let before = library.changeNumber
        #expect(library.edit { _ in })
        #expect(library.changeNumber > before)
        queue.update(library.maiaRevision) { passes += 1 }
        await queue.task?.value
        #expect(passes == 1)
    }

    @Test func debouncesCheckpointsAndCancelsAPendingPass() async {
        let queue = IdleAnalysisQueue()
        var passes = 0
        queue.update(1, debounce: .seconds(5)) { Issue.record("Started during debounce") }
        await Task.yield()
        queue.stop()
        await queue.task?.value
        // Submit both checkpoints in one actor turn. Even a short sleep can
        // resume after the entire debounce window on a busy runner.
        let delay = Duration.milliseconds(60)
        let earliest = ContinuousClock.now + delay
        let run: @MainActor () async -> Void = {
            #expect(ContinuousClock.now >= earliest)
            passes += 1
        }
        queue.update(1, run: run)
        queue.update(2, debounce: delay, run: run)
        await queue.task?.value
        #expect(passes == 1)
        queue.update(2) { Issue.record("Did not consume latest revision") }
        #expect(queue.task == nil)
    }

    @Test func newCheckpointsCoalesceWithoutCancellingACurrentPosition() async {
        let queue = IdleAnalysisQueue()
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

    @Test func workerBurstFinishesSelectionButAChangeOfPolicyCancelsIt() async {
        let queue = IdleAnalysisQueue()
        var order = [String]()
        queue.refill(restart: false) {
            if order.isEmpty {
                order.append("selecting")
                for _ in 0..<24 {
                    queue.refill(restart: false) { Issue.record("Concurrent selection") }
                }
                await Task.yield()
                #expect(!Task.isCancelled)
                order.append("assigned")
            } else {
                order.append("refilling")
                queue.refill(restart: true) { order.append("paused") }
                #expect(Task.isCancelled)
            }
        }
        await queue.task?.value
        await queue.task?.value
        #expect(order == ["selecting", "assigned", "refilling", "paused"])
    }

    @Test func pauseAndResumeWaitForTheOldProcessToTearDown() async {
        let queue = IdleAnalysisQueue()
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
