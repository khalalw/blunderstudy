import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy

@MainActor
struct CommandPaletteTests {
    private func access(locked: Bool = false, fetching: Bool = false, inSettings: Bool = false,
                        atRoot: Bool = true, canImport: Bool = true) -> CommandAccess {
        CommandAccess(locked: locked, fetching: fetching, inSettings: inSettings, atRoot: atRoot, canImport: canImport)
    }

    @Test func catalogUsesOnlyMenuItemsAndFixedSettingsPanes() {
        let pages = Page.allCases.map(AppCommand.navigate)
        let panes = SettingsPane.allCases.map { AppCommand.settings($0) }
        let tools = WorkspaceTool.allCases.map(AppCommand.tool)
        #expect(AppCommand.matches(" \n") == pages + tools + [.importGames, .settings(nil)] + panes)
        #expect(AppCommand.matches("training rev") == [.tool(.trainingReview)])
        #expect(AppCommand.matches("insights") == [.tool(.insights)])
        #expect(AppCommand.matches("repertoire") == [.tool(.repertoire)])
        #expect(AppCommand.matches("lab") == [.tool(.lab)])
        #expect(AppCommand.matches("saved reviews") == [.tool(.savedReviews)])
        #expect(tools.compactMap(\.key).isEmpty)
        #expect(AppCommand.matches("games") == [.navigate(.games), .importGames])
        #expect(AppCommand.matches("  BOARD \n sett") == [.settings(.board)])
        #expect(AppCommand.matches("Synthetic player").isEmpty)
        #expect(AppCommand.matches("Sicilian").isEmpty)
        let keys = pages.compactMap(\.key)
        #expect(keys.map(\.commandLabel) == ["⌘1", "⌘2", "⌘3", "⌘4", "⌘5", "⌘6", "⌘7", "⌘8"])
        #expect(keys.allSatisfy { KeyboardShortcut($0).modifiers == .command })
        #expect(AppCommand.importGames.key == "o")
        #expect(AppCommand.settings(nil).key == ",")
        #expect(!AppCommand.all.compactMap(\.key).contains("k"))
        for command in AppCommand.all {
            #expect(!command.icon.isEmpty)
            #expect(access().allows(command))
        }
    }

    @Test func livePlayFetchAndCoveredBoardsShareMenuRestrictions() {
        for state in [access(locked: true), access(fetching: true)] {
            #expect(!state.canOpenPalette)
            #expect(AppCommand.all.filter(state.allows).isEmpty)
        }
        let settings = AppCommand.matches("settings")
        let nestedOrTraining = access(atRoot: false)
        #expect(nestedOrTraining.canOpenPalette)
        #expect(AppCommand.all.filter(nestedOrTraining.allows) == settings)
        let inSettings = access(inSettings: true)
        #expect(!inSettings.canOpenPalette)
        #expect(AppCommand.all.filter(inSettings.allows) == settings)
        let busy = access(canImport: false)
        #expect(busy.canOpenPalette)
        #expect(AppCommand.all.filter { !busy.allows($0) } == [.importGames])
        var held = access()
        held.canShowReviews = false
        let tools = WorkspaceTool.allCases.map(AppCommand.tool)
        #expect(tools.filter(held.allows) == [.tool(.lab)])
        held.canUseLibrary = false
        #expect(tools.filter(held.allows).isEmpty)
    }

    @Test func arrowsSkipUnavailableCommandsAndEscapeCancelsOnlyThePalette() async throws {
        _ = NSApplication.shared
        var actions: [AppCommand?] = []
        func palette(_ state: CommandAccess) -> some View {
            CommandPalette(access: state) { actions.append($0) }.environment(\.accessibilityEnabled, true)
        }
        let host = NSHostingView(rootView: palette(access()))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 410),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }

        func refresh() async {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            host.layoutSubtreeIfNeeded()
        }
        func press(_ text: String, _ code: UInt16) async throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            let handled = window.performKeyEquivalent(with: event)
            if code != 36 { #expect(handled) }
            await refresh()
        }
        func input(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for child in view.subviews {
                if let field = input(in: child) { return field }
            }
            return nil
        }
        func search(_ text: String) async throws {
            let field = try #require(input(in: host))
            field.stringValue = text
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            await refresh()
        }

        await refresh()
        try await search("games")
        try await press("\u{f701}", 125)
        try await press("\r", 36)
        #expect(actions == [.importGames])

        // The previously selected command becomes unavailable while the sheet is open.
        host.rootView = palette(access(atRoot: false))
        await refresh()
        try await press("\r", 36)
        #expect(actions == [.importGames])
        try await search("")
        try await press("\u{f700}", 126)
        try await press("\r", 36)
        #expect(actions == [.importGames, .settings(.storage)])
        try await search("board")
        try await press("\r", 36)
        try await search("Synthetic player")
        try await press("\r", 36)
        try await press("\u{1b}", 53)
        #expect(actions == [.importGames, .settings(.storage), .settings(.board), nil])
    }
}
