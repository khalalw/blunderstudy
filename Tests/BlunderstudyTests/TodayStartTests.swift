import AppKit
import SwiftUI
import Testing
@testable import TrainerCore
@testable import Blunderstudy

@MainActor
struct TodayStartTests {
    private func confirmSecondMove(_ item: LibraryGame, in library: Library) throws {
        let move = item.game.moves[2].uci
        let result = Assessment(best: move, bestLine: [move], playedLine: [move], verdict: "", detail: "",
                                stable: true, grade: .sound,
                                witness: SearchWitness(discovery: move, best: [move], played: [move]),
                                scores: MatchedScores(earlyBest: 1100, earlyPlayed: 1100, best: 1100,
                                                      played: 1100, agreed: true))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 2, in: item)
        library.checkpoint([job])
    }

    /// Dispatch Return through the real SwiftUI shortcut before yielding to its preview task.
    private func pressReturn(_ view: some View) throws -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: view)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try #require(try sendReturn(window))
        return window
    }

    private func sendReturn(_ window: NSWindow) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        return window.performKeyEquivalent(with: event)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    @Test(arguments: [false, true])
    func earlyReturnKeepsPreviewUntilNavigation(leave: Bool) async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ReferencePuzzleStore(file: file)
        var gate: CheckedContinuation<Void, Never>?
        var calls = 0, starts = 0
        var cancelled: Bool?
        let options = TodayOptions(minutes: 10, unlimited: false, samples: true)
        let view = TodayStart(library: library, sync: .constant(SyncRequests()), options: options, now: .now,
                              training: Binding(get: { false }, set: { if $0 { starts += 1 } }), store: store) {
            calls += 1
            if calls == 1 {
                await withCheckedContinuation { gate = $0 }
                cancelled = Task.isCancelled
            }
            return []
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { gate?.resume(); window.contentView = nil }
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitFor { gate != nil }
        try #require(try sendReturn(window))
        _ = try sendReturn(window)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(starts == 0 && calls == 1)
        if leave {
            window.contentView = nil
            // A second visit may finish before the cancelled read returns.
            window.contentView = NSHostingView(rootView: view)
            window.contentView?.layoutSubtreeIfNeeded()
            try await waitFor { calls >= 2 }
        }
        gate?.resume()
        gate = nil
        try await waitFor { cancelled != nil && (leave || starts > 0) }
        #expect(cancelled == leave)
        #expect(starts == (leave ? 0 : 1))
        #expect((library.practice.daily == nil) == leave)
        #expect(calls == 2)
    }

    @Test(arguments: [false, true])
    func queuedReturnSurvivesSuccessiveImportsAndStartsFromCurrentGames(unlimited: Bool) async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var gate: CheckedContinuation<Void, Never>?
        var calls = 0, starts = 0
        var cancelled = false
        let view = TodayStart(library: library, sync: .constant(SyncRequests()),
                              options: TodayOptions(minutes: 10, unlimited: unlimited, samples: false), now: .now,
                              training: Binding(get: { false }, set: { if $0 { starts += 1 } }),
                              store: ReferencePuzzleStore(file: file)) {
            calls += 1
            if calls == 1 {
                await withCheckedContinuation { gate = $0 }
                cancelled = Task.isCancelled
            } else if calls == 2 {
                await withCheckedContinuation { gate = $0 }
            }
            return []
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { gate?.resume(); window.contentView = nil }
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitFor { gate != nil }
        try #require(try sendReturn(window))
        for moves in ["1.e4 e5 2.Nf3 Nc6", "1.d4 d5 2.c4 e6", "1.c4 e5 2.Nc3 Nf6"] {
            let game = try #require(PGN.parse(Data("[Result \"1-0\"]\n\n\(moves) 1-0".utf8)).games.first)
            library.confirmImport([LibraryGame(game: game, side: .white, imported: .distantPast)])
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            #expect(calls == 1 && starts == 0)
        }
        try #require(library.games.count == 3)
        gate?.resume()
        gate = nil
        try await waitFor { calls == 2 && gate != nil }
        let due = Exercise.game(library.games[1].id, 2)
        for game in library.games { try confirmSecondMove(game, in: library) }
        try #require(library.edit { $0.scheduleReview(due, days: 1, now: .distantPast) })
        gate?.resume()
        gate = nil
        try await waitFor { starts == 1 }
        #expect(!cancelled && calls == 2)
        #expect(library.practice.active?.current == due)
        #expect(library.practice.daily?.slot?.due == true)
        #expect(library.practice.daily?.count == (unlimited ? 1 : 3))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func connectingDuringFirstPreviewLeavesTheDailyRequestAlone() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let engine = LocalEngine()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let options = TodayOptions(minutes: 10, unlimited: false, samples: false)
        var gate: CheckedContinuation<Void, Never>?
        var requests = [Bool]()
        var returned = false
        var cancelled = false
        let view = TodayStart(library: library, sync: .constant(SyncRequests()), options: options, now: .now,
                              training: .constant(false), store: ReferencePuzzleStore(file: file)) {
            defer { returned = true }
            requests.append(engine.url != nil)
            if requests.count == 1 {
                await withCheckedContinuation { gate = $0 }
                cancelled = Task.isCancelled
            }
            return []
        }
        .environment(engine)
        .environment(\.reviewBadge, ReviewBadge(studies: 1).replacing(nil))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { gate?.resume(); window.contentView = nil; engine.disconnect() }
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitFor { gate != nil }
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: path))
        window.contentView?.layoutSubtreeIfNeeded()
        gate?.resume()
        gate = nil
        try await waitFor { returned }
        #expect(!cancelled && requests == [false])
        #expect(library.practice.daily == nil)
    }

    @Test(arguments: [false, true])
    func todayWithoutGamesOffersNewStudiesOrOneAddGamesMenu(hasNew: Bool) async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library()
        await library.open(file: folder.appendingPathComponent("Library.sqlite"))
        try #require(library.ready && !library.temporary)
        let view = TodayStart(library: library, sync: .constant(SyncRequests()),
                              options: TodayOptions(minutes: 10, unlimited: false, samples: false), now: .now,
                              training: .constant(false),
                              store: ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles")))
            .environment(\.accessibilityEnabled, true)
            .environment(\.reviewBadge, ReviewBadge(newStudies: hasNew ? 2 : 0))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 292, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let menus = (host.accessibilityChildren() ?? []).filter { ($0 as AnyObject).accessibilityRole?() == .menuButton }
        if hasNew {
            #expect(menus.isEmpty)
            let toggle = try #require(whyNotControl("2 new study positions", in: host))
            try #require(toggle.accessibilityPerformPress?() == true)
            try await host.waitForUI { whyNotControl("New study positions, 2", in: host) != nil }
            #expect(whyNotControl("Study reviews", in: host) == nil)
            return
        }
        try #require(menus.count == 1)
        let menu = try #require(menus.first as? NSObject)
        // A styled native menu can expose an attributed title on macOS 26.
        let title = menu.responds(to: NSSelectorFromString("accessibilityTitle")) ? menu.value(forKey: "accessibilityTitle") : nil
        let name = (title as? NSAttributedString)?.string ?? title as? String ?? (menu as AnyObject).accessibilityLabel?()
        #expect(name == "Add games")
        #expect(whyNotControl("Add username", in: host) == nil)
        #expect(whyNotControl("Import games…", in: host) == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func quickStartsSurviveAPlanRefreshButCancelWhenCovered(catchUp: Bool, covered: Bool) async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let past = Date.now.addingTimeInterval(-86400 * 7)
        let reviews = Sample.all.prefix(4).map { Exercise.sample($0.id) }
        try #require(library.edit { practice in
            for (index, item) in reviews.enumerated() { practice.scheduleReview(item, days: index + 1, now: past) }
        })
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var started = false
        var gate: CheckedContinuation<Void, Never>?
        var calls = 0
        var cancelled: Bool?
        let options = TodayOptions(minutes: 10, unlimited: true, samples: false, emphasis: .variety)
        let view = TodayStart(library: library, sync: .constant(SyncRequests()), options: options, now: .now,
                              training: Binding(get: { started }, set: { started = $0 }),
                              store: ReferencePuzzleStore(file: file)) {
            calls += 1
            if calls == 2 {
                await withCheckedContinuation { gate = $0 }
                cancelled = Task.isCancelled
            }
            return []
        }
            .environment(\.accessibilityEnabled, true)
            .environment(\.reviewBadge, ReviewBadge(decisions: reviews.count))
        let host = NSHostingView(rootView: view.disabled(false))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 300, height: 440),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { gate?.resume(); window.contentView = nil }
        try await host.waitForUI { calls == 1 }
        let button = try #require(whyNotControl(catchUp ? "Review up to three" : "5 minutes today", in: host))
        try #require(button.accessibilityPerformPress?() == true)
        try await host.waitForUI { gate != nil }
        // Simulate the host disabling Today during a redraw or while another
        // workspace is on top. Both leave the view and its task mounted.
        if !covered { library.busy = "Choosing positions…" }
        host.rootView = view.disabled(true)
        host.refreshHost()
        await Task.yield()
        if covered { try await host.waitForUI { calls == 3 } }
        library.busy = nil
        host.rootView = view.disabled(false)
        host.refreshHost()
        gate?.resume()
        gate = nil
        try await host.waitForUI { cancelled != nil }
        #expect(cancelled == covered)
        if covered {
            #expect(!started && library.practice.daily == nil)
            return
        }
        try await host.waitForUI { started }
        let daily = try #require(library.practice.daily)
        #expect(daily.minutes == (catchUp ? 0 : 5))
        #expect(daily.emphasis == (catchUp ? DailyEmphasis.catchUp : .variety))
        #expect(library.practice.active?.current == reviews.first)
        #expect(library.practice.reviewList == reviews && library.practice.attempts.isEmpty)
    }

    @Test func queueStatusExplainsPausesAndPowerHolds() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        var queue = QueueSummary()
        #expect(queue.status(library: library, engineAvailable: true, hold: nil) == nil)
        queue.paused = [item]
        #expect(queue.status(library: library, engineAvailable: true, hold: nil) == "Analysis paused")
        queue.paused = []
        queue.queued = [item]
        queue.phase = .players
        #expect(queue.status(library: library, engineAvailable: true, hold: .hot) == AnalysisHold.hot.rawValue)
        #expect(queue.status(library: library, engineAvailable: true, hold: .lowPower) == AnalysisHold.lowPower.rawValue)
        #expect(queue.status(library: library, engineAvailable: false, hold: nil) == "Analysis queued")
        #expect(queue.status(library: library, engineAvailable: true, hold: nil) == "Checking your moves")
    }

    @Test(arguments: [false, true])
    func studyChoicesStartOnlyTheSelectedGroup(selectNew: Bool) async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library()
        await library.open(file: folder.appendingPathComponent("Library.sqlite"))
        let study = try Study.importing("1. e4 e5 2. Nf3 Nc6 *", metadata: .init(title: "Opening"))
        let drill = try StudyDrill(study: study, item: nil, side: .black, start: [], lines: [study.mainLine])
        let past = Date.now.addingTimeInterval(-172800)
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill, now: past))
        try #require(library.beginStudyReviews(minutes: 5, group: .new, now: past))
        let initial = try #require(library.practice.daily)
        let first = try #require(library.studyPrompt)
        try #require(library.answerStudy(first, move: nil, session: initial, now: past))
        try #require(library.advanceToday(initial, seconds: 1, finish: true, now: past))
        let finished = try #require(library.practice.daily)
        try #require(library.endToday(finished))

        var started = false
        let view = TodayStart(library: library, sync: .constant(SyncRequests()),
                              options: TodayOptions(minutes: 5, unlimited: false, samples: false), now: .now,
                              training: Binding(get: { started }, set: { started = $0 }),
                              store: ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"))) { [] }
            .environment(\.accessibilityEnabled, true)
            .environment(\.reviewBadge, ReviewBadge(studies: 1, newStudies: 1))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 300, height: 440),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let toggle = try #require(whyNotControl("1 review due, 1 new study position", in: host))
        try #require(toggle.accessibilityPerformPress?() == true)
        let title = selectNew ? "New study positions, 1" : "Study reviews, 1 due"
        try await host.waitForUI { whyNotControl(title, in: host) != nil }
        let row = try #require(whyNotControl(title, in: host))
        try #require(row.accessibilityPerformPress?() == true)
        try await host.waitForUI { started }
        let prompt = try #require(library.studyPrompt)
        #expect((prompt.id != first.id) == selectNew)
        #expect(library.practice.daily?.isScheduledReview == !selectNew)
    }

    @Test func immediateReturnResolvesEligibilityAndHonorsPreferences() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"))
        let game = try #require(PGN.parse(Data("[Result \"1-0\"]\n\n1.e4 e5 2.Nf3 Nc6 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        for samples in [false, true] {
            let library = Library()
            library.useTemporaryLibrary()
            library.confirmImport([item])
            try confirmSecondMove(item, in: library)
            var started = false
            let options = TodayOptions(minutes: 7, unlimited: samples, samples: samples)
            let session = TodayStart(library: library, sync: .constant(SyncRequests()), options: options, now: .now,
                                     training: Binding(get: { started }, set: { started = $0 }),
                                     store: store)
                .environment(\.reviewBadge, ReviewBadge(decisions: 1, puzzles: 1, studies: 1))
            let window = try pressReturn(session)
            defer { window.contentView = nil }
            // The queued start needs another layout after the preview finishes.
            let host = try #require(window.contentView)
            try await host.waitForUI { started }
            let current = try #require(library.practice.active)
            let daily = try #require(library.practice.daily)
            #expect(daily.unlimited == samples)
            #expect(daily.minutes == (samples ? 0 : 7))
            #expect(current.minutes == 0)
            #expect(current.current?.gameID == (samples ? nil : item.id))
            #expect(library.practice.attempts.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func finishPausedTodayPreservesSubmittedAnswers(answered: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"))
        let library = Library()
        library.useTemporaryLibrary()
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: true,
                                                        linked: [], range: 1000...1600,
                                                        store: store))
        try #require(await library.beginToday(plan))
        let daily = try #require(library.practice.daily)
        #expect(!library.showsOpeningNames)
        #expect(library.hasPausedPractice)
        #expect(!library.finishPracticeSet())
        let current = try #require(library.practice.active?.current)
        if answered {
            let decision = try #require(Decision(current, library: library.gamesByID))
            try #require(library.edit { _ = $0.submit(decision.example, library: library.gamesByID, analyses: library.analyses) })
        }
        let attempts = library.practice.attempts.map(\.id)
        #expect(attempts.count == (answered ? 1 : 0))
        try #require(await library.finishPausedToday(daily, store: store))
        let recap = try #require(library.practice.daily)
        #expect(recap.finished && recap.completed == attempts.count)
        #expect(!library.hasPausedPractice)
        #expect(library.practice.active == nil && library.showsOpeningNames)
        #expect(library.practice.attempts.map(\.id) == attempts)
        #expect(await !library.finishPausedToday(daily, store: store))
        #expect(library.endToday(recap))
    }

    @Test func finishPausedPuzzleCountsTheFirstMissOnlyOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library()
        library.useTemporaryLibrary()
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"), includeStarters: true)
        var daily = DailySession(minutes: 10, count: 1, samples: false, seed: 1)
        let id = daily.nextID
        daily.slot = DailySlot(kind: .reference, due: false, reason: "")
        daily.current = .reference(id)
        try #require(library.edit { $0.daily = daily })
        // An unavailable cursor cannot be silently counted or discarded.
        #expect(await !library.finishPausedToday(daily, store: store))
        #expect(library.practice.daily?.current == .reference(id))
        let history = try ReferenceExposure(games: [], practice: Practice())
        let invitation = try #require(try await store.invite(nil, focus: nil, excluding: history,
            source: .lichess, range: 1...5000, combinationsOnly: true, turnID: id))
        try await store.displayDailyReference(id)
        try #require(try await store.playExample(invitation, at: 0, move: nil) == .missed)
        try #require(try await store.dailyReference(id)?.cursor.retry == true)
        try #require(await library.finishPausedToday(daily, store: store))
        #expect(library.practice.daily?.completed == 1)
        #expect(try await store.difficulty().graded == 1)
    }

    @Test(arguments: [false, true])
    func pausedSetKeepsTheLastAnswerAndOffersDoneOnlyWhenComplete(complete: Bool) throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let exercise = Exercise.sample(Sample.all[0].id)
        let decision = try #require(Decision(exercise, library: library.gamesByID))
        try #require(library.edit {
            $0.start(items: complete ? [exercise] : [exercise, .sample(Sample.all[1].id)], minutes: 5)
            $0.addTime(4)
            $0.submit(decision.example, library: [])
        })
        let answer = try #require(library.practice.answer)
        var resumed = false
        let view = PausedPractice(library: library, training: Binding(get: { resumed }, set: { resumed = $0 }))
            .environment(\.accessibilityEnabled, true)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 288, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: view)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        #expect(!library.showsOpeningNames)
        #expect(library.hasPausedPractice == !complete)
        #expect(whyNotControl(complete ? "Done" : "End session", in: host) != nil)
        #expect(whyNotControl(complete ? "End session" : "Done", in: host) == nil)
        let resume = try #require(whyNotControl(complete ? "View feedback" : "Resume practice", in: host))
        #expect(resume.accessibilityPerformPress?() == true)
        #expect(resumed && library.practice.answer?.id == answer.id)
        #expect(library.finishPracticeSet(seconds: 7))
        #expect(library.showsOpeningNames && library.practice.active == nil)
        #expect(library.practice.attempts.map(\.id) == [answer.id])
        #expect(library.practice.attempts.last?.activeSeconds == 11)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func endgamePreviewFollowsAvailabilityAndLaunchesTheDisplayedBoard() async throws {
        _ = NSApplication.shared
        let id = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let library = Library(preferences: defaults)
        library.useTemporaryLibrary()
        let engine = LocalEngine(preferences: defaults)
        defer { engine.disconnect() }
        let engineURL = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"]))
        let line = try LabLine(start: Position(fen: "8/5pk1/1r4p1/3p4/3P4/2R3P1/5PK1/8 b - - 0 1"))
        var seed = LabExercise(source: .study("Private title"), line: line, goal: .draw, evidence: "Fixture")
        seed.savedByPlayer = true
        try #require(library.edit { $0.editLab { $0.insert(seed) } })
        let revision = library.changeNumber
        let view = PlayView(library: library, page: .constant(.play), destination: .constant(.lab))
            .environment(OnlinePlay(defaults: defaults)).environment(engine)
            .environment(\.accessibilityEnabled, true).defaultAppStorage(defaults)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil }
        func visible(_ label: String) -> Bool { whyNotControl(label, in: host) != nil }
        try await host.waitForUI { visible("b5, Black Pawn") && !visible("d5, Black Pawn") }
        try await engine.connect(engineURL)
        try await host.waitForUI { visible("d5, Black Pawn") }
        let king = try #require(whyNotControl("g7, Black King", in: host)?.accessibilityFrame?())
        let other = try #require(whyNotControl("g2, White King", in: host)?.accessibilityFrame?())
        #expect(king.midY < other.midY)
        #expect(!visible("Private title") && !visible("Defend a draw") && !visible("Best move"))
        engine.disconnect()
        try await host.waitForUI { visible("b5, Black Pawn") && !visible("d5, Black Pawn") }
        try await engine.connect(engineURL)
        try await host.waitForUI { visible("d5, Black Pawn") }
        #expect(library.changeNumber == revision && library.lab.current == nil)
        try #require(try sendReturn(window))
        try await waitFor { library.lab.current != nil }
        #expect(library.lab.current?.seed == seed && library.lab.current?.side == .black)
        #expect(library.practice.attempts.isEmpty && library.lab.cards.isEmpty)
    }

    @Test func dueEndingLaunchChecksEligibilityAndPreservesTheCard() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let date = Date.now.addingTimeInterval(-172800)
        let pgn = """
        [SetUp "1"]
        [FEN "4k3/pp6/8/8/4P3/8/P6P/4K3 w - - 0 1"]
        [Result "1/2-1/2"]

        1. e5 Ke7 1/2-1/2
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: date)
        library.confirmImport([item])
        let decision = Exercise.game(item.id, 0)
        let seed = LabExercise(source: .study("Fixture"), line: try LabLine(start: game.positions[0]),
                               goal: .draw, evidence: "Fixture")
        try #require(library.edit { practice in
            practice.scheduleReview(decision, days: 7, now: date)
            practice.start(items: [decision], minutes: 5, games: [item])
            practice.editLab {
                $0.schedule(seed, success: false, at: date, in: LabRun(seed: seed, selection: .fresh, now: date))
            }
        })
        try #require(library.practice.active?.current == decision)
        #expect(try await library.dueLabReview(linked: [], engineAvailable: true) == nil)
        try #require(library.finishPracticeSet())
        #expect(library.practice.dueDate(decision) == date.addingTimeInterval(7 * 86400))
        #expect(try await library.dueLabReview(linked: [], engineAvailable: false) == nil)
        #expect(library.lab.current == nil)
        let due = try #require(try await library.dueLabReview(linked: [], engineAvailable: true))
        try #require(library.startLab(due.exercise, selection: due.selection))
        let run = try #require(library.lab.current)
        #expect(run.seed.key == seed.key && run.selection == .due)
        #expect(library.lab.cards[seed.key]?.card.due == date.addingTimeInterval(86400))
        #expect(library.practice.attempts.isEmpty)
    }

    @Test func returnOnTodayStartsOrResumesPracticeWithoutReplacingAnEnding() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let seed = LabExercise(source: .study("Fixture"), line: try LabLine(start:
            Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1")), goal: .win, evidence: EndgameTables.catalog)
        try #require(library.startLab(seed))
        let id = try #require(library.lab.current?.id)
        for both in [true, false] {
            library.edit {
                if both { $0.start(items: [.sample("sample-01")], minutes: 5) }
                else { $0.finish() }
            }
            #expect(library.hasPausedLab && library.hasPausedPractice == both)
            var session = false
            var ending = false
            let view = StartView(library: library, sync: .constant(SyncRequests()), manual: false,
                                 training: Binding(get: { session }, set: { session = $0 }),
                                 page: .constant(.today), focus: .constant(.games), startCoordinates: { _ in })
                .environment(\.openLab, { ending = true })
            let window = try pressReturn(view)
            defer { window.contentView = nil }
            let host = try #require(window.contentView)
            try await host.waitForUI { session }
            #expect(!ending && (library.practice.daily == nil) == both)
            #expect(library.lab.current?.id == id && library.hasPausedLab)
        }
    }

    @Test func pauseShortcutAfterAHintSavesTheCurrentAttempt() throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let position = try Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1")
        let seed = LabExercise(source: .study("Fixture"), line: try LabLine(start: position),
                               goal: .win, evidence: EndgameTables.catalog)
        try #require(library.startLab(seed))
        let original = try #require(library.lab.current)
        var closed = false
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        // Exercise the shortcut registered before the hint changed the run token.
        let view = LabSession(library: library, run: original) { closed = true }.environment(LocalEngine())
        window.contentView = NSHostingView(rootView: view)
        defer { window.contentView = nil }
        window.contentView?.layoutSubtreeIfNeeded()
        let promotion = try #require(position.parse("c7c8r"))
        try #require(library.revealLabHint(promotion, token: original.token))
        let hinted = try #require(library.lab.current)
        try pressPause(in: window)
        let paused = try #require(library.lab.current)
        #expect(closed && paused.id == original.id && paused.assisted)
        #expect(original.token != hinted.token && hinted.token != paused.token)
        #expect(library.lab.history.isEmpty)
    }
}
