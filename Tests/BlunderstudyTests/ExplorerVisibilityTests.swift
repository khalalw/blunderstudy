import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

// Position search records exposure in the shared reference store. Use the
// disposable home from the documented test command to keep that write isolated.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil))
struct ExplorerVisibilityTests {
    private func picker(_ label: String, in view: NSView) -> NSSegmentedControl? {
        if let control = view as? NSSegmentedControl,
           (0..<control.segmentCount).contains(where: { control.label(forSegment: $0) == label }) {
            return control
        }
        for child in view.subviews {
            if let found = picker(label, in: child) { return found }
        }
        return nil
    }

    enum Origin: CaseIterable { case game, localStudy, localGame, localOpening, missingGame }

    @Test(arguments: Origin.allCases)
    func positionSearchRespectsOriginAndPractice(origin: Origin) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(origin == .game, forKey: "play.browserHandoff")
        let play = OnlinePlay(defaults: defaults)
        let session = ExplorerSession(defaults: defaults)
        let library = Library()
        library.useTemporaryLibrary()
        let privateGame = origin == .localGame || origin == .localOpening
        let header = privateGame ? "[BlunderstudyLocalOnly \"yes\"]\n" : ""
        let game = try #require(PGN.parse(Data((header + "1.e4 e5 1-0").utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        let personal = origin == .localOpening ? OpeningExplorer(games: library.games, analyses: [:],
            pool: MaterialPool(item), side: .white, days: nil, path: []) : nil
        let gameID: String? = switch origin {
        case .game, .localGame: item.id
        case .missingGame: "removed"
        case .localStudy, .localOpening: nil
        }
        let browser = try ReferenceBrowser(side: .white, personal: personal, gameID: gameID, tree: AnalysisBoard(),
                                           mode: 1, localOnly: origin == .localStudy)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1140, height: 760),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: browser.workspaceHost(WorkspaceNavigation()).defaultAppStorage(defaults)
            .environment(library).environment(play).environment(session).environment(LocalEngine(preferences: defaults))
            .environment(\.accessibilityEnabled, true))
        window.contentView = host
        defer { window.contentView = nil }
        func refresh() async {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            host.layoutSubtreeIfNeeded()
        }
        func openingHidden() -> Bool {
            (host.accessibilityChildren() ?? []).contains { ($0 as AnyObject).accessibilityLabel?() == "Opening hidden" }
        }
        await refresh()
        #expect(play.locked == (origin == .game))
        #expect(picker("Masters", in: host) == nil)
        #expect(picker("Rated", in: host) == nil)
        #expect(!openingHidden())
        if origin == .game {
            play.confirmPreviousGameEnded()
            await refresh()
            let database = try #require(picker("Masters", in: host))
            #expect((0..<database.segmentCount).compactMap { database.label(forSegment: $0) }
                    == ["Local", "Masters", "Lichess", "Player"])
            #expect(database.selectedSegment == 0)
            database.selectedSegment = 3
            try #require(database.sendAction(database.action, to: database.target))
            await refresh()
            #expect(picker("Rated", in: host) != nil)
            #expect(!session.connected && session.work == nil)
        }

        try #require(library.edit { $0.start(items: [.game(item.id, 0)], minutes: 0) })
        await refresh()
        #expect(!library.showsOpeningNames)
        #expect(openingHidden() == (origin == .game))
        #expect(picker("Masters", in: host) == nil)
        #expect(picker("Rated", in: host) == nil)
        #expect(!session.connected && session.work == nil)

        try #require(library.finishPracticeSet())
        await refresh()
        #expect(!openingHidden())
        #expect(picker("Masters", in: host)?.selectedSegment == (origin == .game ? 0 : nil))
        #expect(picker("Rated", in: host) == nil)
    }
}
