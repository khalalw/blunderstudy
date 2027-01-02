import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct WorkspaceRestructureTests {
    @Test func sidebarAndMenuUseTheSameShortcuts() {
        #expect(Page.rail == [.today, .play, .games, .library, .progress])
        #expect(Page.train.destination == .today && Page.puzzles.destination == .today)
        #expect(Page.analyze.destination == nil)
        #expect(Page.rail.map { $0.shortcut.commandLabel } == ["⌘1", "⌘2", "⌘3", "⌘4", "⌘5"])
        #expect(Page.allCases == Page.rail + [.analyze, .puzzles, .train])
        #expect(AppCommand.matches("train").contains(.navigate(.train)))
        let locked = CommandAccess(locked: true, fetching: false, inSettings: false, atRoot: true, canImport: false)
        for page in Page.allCases {
            #expect(AppCommand.all.contains(.navigate(page)))
            #expect(!locked.allows(.navigate(page)))
        }
    }

    @Test func pausedRailPreservesReviewCountAndRoutesToPlayAndToday() throws {
        _ = NSApplication.shared
        let route = Route()
        let rail = WorkspaceRail(page: Binding(get: { route.page }, set: { route.page = $0 }), paused: true)
            .environment(\.reviewBadge, ReviewBadge(decisions: 2))
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: rail)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 80, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let play = try #require(whyNotControl("Play", in: host))
        #expect(play.accessibilityPerformPress?() == true)
        #expect(route.page?.destination == .play)
        let today = try #require(whyNotControl("Today, Practice paused, 2 reviews due", in: host))
        #expect(today.accessibilityPerformPress?() == true)
        #expect(route.page == .today)
    }

    @Test func discoverOnlyAnExecutableInsideThePackage() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Fixture.app")
        let helpers = app.appendingPathComponent("Contents/Helpers")
        let helper = helpers.appendingPathComponent("stockfish")
        try files.createDirectory(at: helpers, withIntermediateDirectories: true)
        #expect(IncludedStockfish.locate(in: app) == nil)
        #expect(!AppPaths.includesEngines(in: app))
        try Data().write(to: helper)
        #expect(AppPaths.includesEngines(in: app))
        #expect(IncludedStockfish.locate(in: app) == nil)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        #expect(IncludedStockfish.locate(in: app)?.path == helper.resolvingSymlinksInPath().path)
        let other = dir.appendingPathComponent("elsewhere")
        try files.moveItem(at: helpers, to: other)
        try files.createSymbolicLink(at: helpers, withDestinationURL: other)
        #expect(IncludedStockfish.locate(in: app) == nil)
    }

    @MainActor @Observable final class Route {
        var page: Page? = .today
        var request: WorkspaceTool.Request?

        func open(_ tool: WorkspaceTool) {
            request = WorkspaceTool.Request(tool: tool)
            page = tool.page
        }
    }

    private struct Shell: View {
        let library: Library
        let workspace: WorkspaceNavigation
        @Bindable var route: Route
        @State var training = false
        @AppStorage("play.destination") private var playDestination = PlayDestination.sparring
        @State var sync = SyncRequests()
        @State var imports = GameImports()
        var body: some View {
            RootView(library: library, imports: imports, page: $route.page, sync: $sync, training: $training,
                     playDestination: $playDestination, workspace: workspace, resourceBoard: .constant(nil), analysis: nil,
                     requestedTool: route.request)
        }
    }

    @Test func playRemembersModeAndResumesItsOwnBoardWhileTodayIsPaused() async throws {
        _ = NSApplication.shared
        let id = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let library = Library(preferences: defaults)
        library.useTemporaryLibrary()
        let route = Route()
        route.page = .play
        let online = OnlinePlay(defaults: defaults)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: Shell(library: library, workspace: WorkspaceNavigation(), route: route)
            .defaultAppStorage(defaults).environment(LocalEngine(preferences: defaults))
            .environment(online).environment(ExplorerSession(defaults: defaults)).environment(PuzzleRefill())
            .environment(\.accessibilityEnabled, true))
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil }
        func press(_ label: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            try await host.waitForUI({ whyNotControl(label, in: host) != nil }, sourceLocation: sourceLocation)
            let control = try #require(whyNotControl(label, in: host))
            try #require(control.accessibilityPerformPress?() == true)
            await Task.yield()
            host.refreshHost()
        }
        host.refreshHost()
        let modes = try #require(host.segments(containing: "Sparring"))
        #expect(modes.compactMap { $0.accessibilityLabel?() } == ["Sparring", "Endgame Lab", "Lichess"])
        #expect(modes.first?.isAccessibilitySelected?() == true)
        try host.pressSegment("Lichess")
        try await host.waitForUI { whyNotControl("Sign in with Lichess", in: host) != nil }
        try await press("Today")
        try await press("Play")
        #expect(whyNotControl("Sign in with Lichess", in: host) != nil)
        try await press("Today")
        try await press("Practice something else…")
        try await press("Endgame Lab")
        #expect(route.page == .play)
        try await host.waitForUI { whyNotControl("Start endgame", in: host) != nil }
        let position = try Position(fen: "k7/8/PK6/8/8/8/8/8 b - - 0 1")
        let seed = LabExercise(source: .study("Hidden source"), line: try LabLine(start: position),
                               goal: .draw, evidence: EndgameTables.catalog)
        try #require(library.startLab(seed))
        let saved = try #require(library.standaloneLab)
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: true,
                                                        linked: [], range: 1000...1600))
        try #require(await library.beginToday(plan))
        let daily = try #require(library.practice.daily)
        try await host.waitForUI { whyNotControl("Resume endgame", in: host) != nil }
        #expect(whyNotControl("Today, Practice paused", in: host) != nil)
        #expect(whyNotControl("Play, Endgame paused", in: host) != nil)
        let black = try #require(whyNotControl("a8, Black King", in: host)?.accessibilityFrame?())
        let white = try #require(whyNotControl("b6, White King", in: host)?.accessibilityFrame?())
        #expect(black.midY < white.midY)
        try await press("Resume endgame")
        try await host.waitForUI { library.labOnScreen }
        #expect(library.labBlocksBackgroundWork && library.labBlocksOtherPractice && !library.hasPausedLab)
        try pressPause(in: window)
        try await host.waitForUI { whyNotControl("Resume endgame", in: host) != nil }
        #expect(!library.labOnScreen && library.hasPausedLab && !library.labBlocksBackgroundWork)
        #expect(library.practice.daily == daily)
        #expect(library.standaloneLab?.id == saved.id)
        #expect(library.standaloneLab?.token != saved.token)
        try await press("Today, Practice paused")
        #expect(whyNotControl("Resume practice", in: host) != nil)
        #expect(whyNotControl("Resume endgame", in: host) == nil)
        #expect(!online.locked && online.account == nil && library.practice.attempts.isEmpty)
    }

    @Test(arguments: [false, true])
    func navigateAtMinimumSize(dark: Bool) async throws {
        _ = NSApplication.shared
        let id = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: id))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer {
            store.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: folder)
        }
        let library = Library()
        await library.open(file: folder.appendingPathComponent("test.sqlite"))
        try #require(library.ready)
        let workspace = WorkspaceNavigation()
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let route = Route()
        let host = NSHostingView(rootView: Shell(library: library, workspace: workspace, route: route)
            .defaultAppStorage(store).environment(LocalEngine(preferences: store))
            .environment(OnlinePlay(defaults: store)).environment(ExplorerSession()).environment(PuzzleRefill())
            .environment(\.accessibilityEnabled, true).tint(Desk.accent))
        host.sizingOptions = []
        window.contentView = host
        defer { window.contentView = nil }

        func button(_ title: String, in children: [Any]) -> AnyObject? {
            for child in children {
                let element = child as AnyObject
                if let label = element.accessibilityLabel?(), label.hasPrefix(title),
                   element.accessibilityRole?() != .staticText { return element }
                if let items = element.accessibilityChildren?(), let found = button(title, in: items) { return found }
            }
            return nil
        }
        func button(_ title: String, inView view: NSView) -> AnyObject? {
            if let match = button(title, in: view.accessibilityChildren() ?? []) { return match }
            for child in view.subviews {
                if let match = button(title, inView: child) { return match }
            }
            return nil
        }
        func find(_ title: String, press: Bool = false) async throws {
            for _ in 0..<100 {
                host.layoutSubtreeIfNeeded()
                if let match = button(title, inView: host) ?? whyNotControl(title, in: host) {
                    if press {
                        try #require(match.accessibilityPerformPress?() == true, "Could not press \(title)")
                        await Task.yield()
                    }
                    return
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw MissingButton(title: title)
        }
        route.page = .puzzles
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        let escape = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53))
        try #require(window.performKeyEquivalent(with: escape))
        #expect(route.page == .train)
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        try await find("Library", press: true)
        try await find("Reference games")
        let study = try Study.importing("1.e4 e5 *", metadata: LabMetadata(title: "Quiet example"))
        try #require(library.saveStudy(study))
        try await find("Quiet example", press: true)
        try await find("Back to studies")
        #expect(!workspace.isEmpty)
        try await find("Back to studies", press: true)
        try await find("Reference games", press: true)
        try await find("Puzzles")
        #expect(!workspace.isEmpty)
        try await find("Back", press: true)
        try await find("Today", press: true)
        #expect(route.page == .today)
        route.open(.savedReviews)
        try await find("Back to Practice")
        route.open(.repertoire)
        try await host.waitForUI { host.segments(containing: "Repertoire")?.last?.isAccessibilitySelected?() == true }
        try host.pressSegment("Studies")
        try await host.waitForUI { host.segments(containing: "Studies")?.first?.isAccessibilitySelected?() == true }
        // The same command must work after the player switched tabs.
        route.open(.repertoire)
        try await host.waitForUI { host.segments(containing: "Repertoire")?.last?.isAccessibilitySelected?() == true }
        for (tool, tab) in [(WorkspaceTool.trainingReview, ProgressTab.reports), (.insights, .insights)] {
            route.open(tool)
            try await host.waitForUI { whyNotControl(tab.rawValue, in: host)?.isAccessibilitySelected?() == true }
        }
        #expect(workspace.isEmpty)
        #expect(library.practice.studies.map(\.id) == [study.id])
        #expect(library.practice.attempts.isEmpty)
    }

    @Test(arguments: [0, 1])
    func dashboardKeepsSidebarPixelsInPlace(reviews: Int) async throws {
        _ = NSApplication.shared
        let id = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: id))
        defer { store.removePersistentDomain(forName: id) }
        let library = Library()
        library.useTemporaryLibrary()
        let pgn = "[Result \"0-1\"]\n\n1.f3 e5 2.g4 Qh4# 0-1"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        library.confirmImport([LibraryGame(game: game, side: .white, imported: .now)])
        let route = Route()
        route.page = .library
        let host = NSHostingView(rootView: Shell(library: library, workspace: WorkspaceNavigation(), route: route)
            .defaultAppStorage(store).environment(LocalEngine(preferences: store))
            .environment(OnlinePlay(defaults: store)).environment(ExplorerSession(defaults: store))
            .environment(\.reviewBadge, ReviewBadge(decisions: reviews))
            .environment(\.accessibilityEnabled, true))
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 950, height: 650),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }

        try await host.waitForUI { whyNotControl("Reference games", in: host) != nil }
        // At 950 points the dashboard divides the available width into thirds.
        // The button frames can match while centered glyphs round to different pixels.
        func frame(_ title: String) throws -> CGRect {
            let screen = try #require(whyNotControl(title, in: host)?.accessibilityFrame?())
            return host.convert(window.convertFromScreen(screen), from: nil)
        }
        let rect = try frame("Today").union(frame("Games"))
        func sidebar() throws -> Data {
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: rect))
            host.cacheDisplay(in: rect, to: image)
            return try #require(image.representation(using: .png, properties: [:]))
        }

        let original = try sidebar()
        let progress = try #require(whyNotControl("Progress", in: host))
        try #require(progress.accessibilityPerformPress?() == true)
        try await host.waitForUI { whyNotControl("Both sides", in: host) != nil }
        let dashboard = try sidebar()
        #expect(dashboard.elementsEqual(original))
    }

    private struct MissingButton: Error { let title: String }
}
