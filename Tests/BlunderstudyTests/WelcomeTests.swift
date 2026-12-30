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
        if dark {
            try key("u", code: 32, flags: .command)
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            #expect(check.choice == nil)
            try key("p", code: 35)
            let deadline = ContinuousClock.now + .seconds(5)
            while !training && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
            }
            #expect(training && library.practice.daily != nil && check.choice == false)
        } else {
            try key("\r", code: 36)
            #expect(pane == .accounts && check.choice == true)
            await check.check(manual: false, locked: false)
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            let skip = try #require(whyNotControl("Skip this version", in: host))
            #expect(skip.accessibilityPerformPress?() == true)
            #expect(check.notice == nil)
        }
        let reopened = updates(defaults)
        #expect(reopened.choice == !dark)
        #expect(!WelcomeView.shouldShow(library: library, updates: reopened, locked: false))
    }
}
