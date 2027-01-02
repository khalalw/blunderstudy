import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct WelcomeTests {
    private func updates(_ defaults: UserDefaults) -> AppUpdates {
        AppUpdates(defaults: defaults, identifier: "io.github.khalalw.blunderstudy", version: "0.1.0") { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(#"{"tag_name":"v0.2.0","draft":false,"prerelease":false}"#.utf8), response)
        }
    }

    @Test func exampleShowsALegalMateAndAnAlternativeWithoutIt() throws {
        let start = WelcomeExample.choice
        #expect(start.arrows.map(\.uci) == ["c4d5", "e4d5"])
        #expect(start.next.board.turn == .black)
        let reply = start.next.next
        #expect(reply.board.inCheck && reply.board.legalMoves.isEmpty)
        #expect(reply.next.board.turn == .black && !reply.next.board.hasMateInOne)
        #expect(reply.next.next == .mistake)
    }

    @Test func nextReviewUsesCalendarDaysAndKeepsTheTime() throws {
        let calendar = Calendar.current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23)))
        let later = now.addingTimeInterval(60)
        let nextDay = now.addingTimeInterval(7200)
        #expect(DailyRecap.nextReview(now, now: now).contains("due again"))
        #expect(DailyRecap.nextReview(later, now: now).contains("today"))
        #expect(DailyRecap.nextReview(nextDay, now: now).contains("tomorrow"))
        let laterWeek = now.addingTimeInterval(3 * 86400)
        #expect(DailyRecap.nextReview(laterWeek, now: now).contains(laterWeek.formatted(date: .abbreviated, time: .omitted)))
    }

    @Test func libraryAndPracticeTakePriority() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: dir)
        }
        let check = updates(defaults)
        let library = Library()
        func welcome(_ locked: Bool = false) -> Bool {
            WelcomeView.shouldShow(library: library, updates: check, locked: locked)
        }
        #expect(!welcome())
        let temporary = Library()
        temporary.useTemporaryLibrary()
        #expect(!WelcomeView.shouldShow(library: temporary, updates: check, locked: false))
        await library.open(file: dir.appendingPathComponent("Library.sqlite"))
        #expect(welcome() && !welcome(true))
        let other = AppUpdates(defaults: defaults, identifier: "test.private")
        #expect(!WelcomeView.shouldShow(library: library, updates: other, locked: false))
        let game = try #require(PGN.parse(Data("[Result \"1-0\"]\n\n1.e4 e5 2.Nf3 Nc6 1-0".utf8)).games.first)
        library.confirmImport([LibraryGame(game: game, side: .white, imported: .distantPast)])
        #expect(!welcome() && check.choice == nil)
        library.remove(try #require(library.games.first))
        let store = ReferencePuzzleStore(file: dir.appendingPathComponent("examples"))
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: true,
                                                        linked: [], range: 1000...1600, store: store))
        try #require(await library.beginToday(plan))
        #expect(library.games.isEmpty && library.hasPausedPractice && !welcome())
    }

    @Test(arguments: [false, true])
    func existingGamesOfferOnlyTheChoice(accept: Bool) throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let check = updates(defaults)
        let row = TodayUpdates(updates: check, hasGames: true).environment(\.accessibilityEnabled, true)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 780, height: 54),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: row)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let button = try #require(whyNotControl(accept ? "Yes" : "No thanks", in: host))
        #expect(button.accessibilityPerformPress?() == true)
        #expect(updates(defaults).choice == accept)
    }

    @Test(arguments: [false, true])
    func installerIsOnlyOpenedByAnExplicitAction(dark: Bool) async throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let check = updates(defaults)
        var opens = 0
        check.installer = { opens += 1 }
        #expect(check.showUpdate == nil)
        check.choose(true)
        await check.check(manual: false, locked: false)
        let view = VStack {
            TodayUpdates(updates: check, hasGames: true)
            UpdateSettings()
        }
        .environment(check)
        .environment(\.accessibilityEnabled, true)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 680, height: 230),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        #expect(opens == 0)
        let update = try #require(whyNotControl("Update Blunderstudy to version 0.2.0", in: host))
        #expect(window.frame.contains(try #require(update.accessibilityFrame?())))
        #expect(update.accessibilityPerformPress?() == true)
        #expect(opens == 1)
        let skip = try #require(whyNotControl("Skip this version", in: host))
        #expect(skip.accessibilityPerformPress?() == true)
        #expect(check.notice == nil && opens == 1)
        check.choose(false)
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        let manual = try #require(whyNotControl("Check for Updates…", in: host))
        #expect(manual.accessibilityPerformPress?() == true)
        #expect(opens == 2 && !check.automatic)
    }

    @Test(arguments: [false, true])
    func busyLibraryDefersRelaunchUntilThePlayerRetries(dark: Bool) async throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let online = OnlinePlay(defaults: defaults)
        let library = Library(preferences: defaults)
        let check = updates(defaults)
        check.choose(false)
        var opens = 0
        check.installer = { opens += 1 }
        library.busy = "Saving games…"
        #expect(!check.shouldRelaunch(online: online, library: library))
        #expect(check.showsInstallOnQuit(online: online))

        let row = InstallOnQuitNotice(updates: check, library: library).environment(\.accessibilityEnabled, true)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 860, height: 48),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: row)
        window.contentView = host
        defer { window.contentView = nil }
        let message = "The update is ready. It will install when you quit Blunderstudy."
        #expect(accessiblePracticeText(host).contains(message))
        let button = try #require(whyNotControl("Check for Updates…", in: host))
        #expect(button.isAccessibilityEnabled?() == false)
        library.busy = nil
        await Task.yield()
        host.refreshHost()
        #expect(check.showsInstallOnQuit(online: online) && opens == 0)
        let retry = try #require(whyNotControl("Check for Updates…", in: host))
        #expect(retry.accessibilityPerformPress?() == true)
        #expect(opens == 1)
        let dismiss = try #require(whyNotControl("Dismiss update notice", in: host))
        #expect(dismiss.accessibilityPerformPress?() == true)
        #expect(!check.showsInstallOnQuit(online: online))
        #expect(check.shouldRelaunch(online: online, library: library))
    }

    @Test(arguments: [false, true])
    func firstLaunchAtMinimumSize(dark: Bool) async throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: dir)
        }
        let library = Library()
        await library.open(file: dir.appendingPathComponent("Library.sqlite"))
        let check = updates(defaults)
        var pane: SettingsPane?
        var training = false
        let root = RootView(library: library, imports: GameImports(), page: .constant(.today),
                            sync: .constant(SyncRequests()), training: Binding(get: { training }, set: { training = $0 }),
                            playDestination: .constant(.sparring), workspace: WorkspaceNavigation(), resourceBoard: .constant(nil), analysis: nil)
            .environment(check).environment(LocalEngine(preferences: defaults))
            .environment(OnlinePlay(defaults: defaults)).environment(ExplorerSession()).environment(PuzzleRefill())
            .environment(\.showSettingsPage, { pane = $0 })
            .environment(\.accessibilityEnabled, true).defaultAppStorage(defaults).tint(Desk.accent)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        defer { window.contentView = nil }
        func key(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            try #require(window.performKeyEquivalent(with: event))
        }
        host.layoutSubtreeIfNeeded()
        for label in ["Add my games", "Try a puzzle first", "Check for new versions once a day"] {
            let control = try #require(whyNotControl(label, in: host), "Missing \(label)")
            let frame = try #require(control.accessibilityFrame?())
            #expect(window.frame.contains(frame))
        }
        func press(_ label: String) async throws {
            let button = try #require(whyNotControl(label, in: host))
            try #require(button.accessibilityPerformPress?() == true)
            await Task.yield()
            host.refreshHost()
        }
        func play(_ from: String, _ to: String) async throws {
            for square in [from, to] {
                let cell = try #require(whyNotControl(square, in: host))
                let actions = try #require(cell.accessibilityCustomActions?())
                let select = try #require(actions.first { $0.name == "Select \(square)" })
                try #require(select.handler?() == true)
                await Task.yield()
                host.refreshHost()
            }
        }

        let initial = accessiblePracticeText(host)
        #expect(!initial.contains("Rxc1") && !initial.contains("c-file") && !initial.contains("blocked"))
        try await play("c4", "c5")
        #expect(accessiblePracticeText(host).contains(WelcomeExample.prompt))
        try await play("c4", "d5")
        try await host.waitForUI { whyNotControl("See the other line", in: host) != nil }
        #expect(accessiblePracticeText(host).contains(WelcomeExample.reply.title))
        try await press("Try again")
        try await play("e4", "d5")
        #expect(accessiblePracticeText(host).contains(WelcomeExample.prevention.title))
        try await press("See the other line")
        try await host.waitForUI { accessiblePracticeText(host).contains(WelcomeExample.reply.title) }
        try await press("Try again")
        try #require(try pressReplayArrow(NSRightArrowFunctionKey, in: window))
        try await host.waitForUI { whyNotControl("See the other line", in: host) != nil }
        try #require(try pressReplayArrow(NSRightArrowFunctionKey, in: window))
        try await host.waitForUI { accessiblePracticeText(host).contains(WelcomeExample.prevention.title) }
        #expect(check.choice == nil && !training && library.practice.attempts.isEmpty)
        #expect(!library.practice.hasSavedSession && library.games.isEmpty)

        try key("\r", code: 36)
        try await host.waitForUI { whyNotControl("Paste PGN", in: host) != nil }
        for label in ["Import PGN…", "Paste PGN", "Chess.com", "Lichess", "Try a puzzle first"] {
            let control = try #require(whyNotControl(label, in: host), "Missing \(label)")
            #expect(window.frame.contains(try #require(control.accessibilityFrame?())))
        }
        #expect(pane == nil && check.choice == nil)
        try await press("Back")
        #expect(pane == nil && check.choice == nil)
        if dark {
            try key("u", code: 32, flags: .command)
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            #expect(check.choice == nil)
        }
        try key("p", code: 35)
        let deadline = ContinuousClock.now + .seconds(5)
        while !training && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
        }
        #expect(training && library.practice.daily != nil && check.choice == !dark)
        let reopened = updates(defaults)
        #expect(reopened.choice == !dark)
        #expect(!WelcomeView.shouldShow(library: library, updates: reopened, locked: false))
    }
}
