import AppKit
import SwiftUI
import Testing
@testable import TrainerCore
@testable import Blunderstudy

// Position search records exposure in the shared reference store. Use the
// disposable home from the documented test command to keep that write isolated.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil))
struct ExplorerVisibilityTests {
    enum Origin: CaseIterable { case game, localStudy, localGame, localOpening, missingGame }

    @Test(arguments: Origin.allCases)
    func positionSearchRespectsOriginAndPractice(origin: Origin) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(origin == .game, forKey: "play.browserHandoff")
        defaults.set(ReplaySpeed.slow.rawValue, forKey: "replaySpeed")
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
        let tree = try AnalysisBoard(game: game, ply: 0, continuation: origin == .localStudy ? ["e2e4"] : [])
        let browser = ReferenceBrowser(side: .white, personal: personal, gameID: gameID, tree: tree,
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
        if origin == .localStudy {
            for (arrow, square) in [(NSLeftArrowFunctionKey, "e2"), (NSRightArrowFunctionKey, "e4")] {
                let old = host.replaySurface
                try #require(try pressReplayArrow(arrow, in: window))
                host.refreshHost()
                try host.expectSlide(replacing: old, speed: .slow)
                #expect(whyNotControl("\(square), White Pawn", in: host) != nil)
            }
        }
        #expect(play.locked == (origin == .game))
        #expect(host.segments(containing: "Masters") == nil)
        #expect(host.segments(containing: "Rated") == nil)
        #expect(!openingHidden())
        if origin == .game {
            play.confirmPreviousGameEnded()
            await refresh()
            let database = try #require(host.segments(containing: "Masters"))
            #expect(database.compactMap { $0.accessibilityLabel?() } == ["Local", "Masters", "Lichess", "Player"])
            #expect(database.first?.isAccessibilitySelected?() == true)
            try host.pressSegment("Player")
            await refresh()
            #expect(host.segments(containing: "Rated") != nil)
            #expect(!session.connected && session.work == nil)
        }

        try #require(library.edit { $0.start(items: [.game(item.id, 0)], minutes: 0) })
        await refresh()
        #expect(!library.showsOpeningNames)
        #expect(openingHidden() == (origin == .game))
        #expect(host.segments(containing: "Masters") == nil)
        #expect(host.segments(containing: "Rated") == nil)
        #expect(!session.connected && session.work == nil)

        try #require(library.finishPracticeSet())
        await refresh()
        #expect(!openingHidden())
        let restored = host.segments(containing: "Masters")
        #expect(restored?.first?.isAccessibilitySelected?() == (origin == .game ? true : nil))
        #expect(host.segments(containing: "Rated") == nil)
    }
}
