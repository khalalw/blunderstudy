import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct SettingsPageTests {
    @Test(arguments: [false, true]) func keyboardAndOfflineAccounts(dark: Bool) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let library = Library()
        await library.open(file: dir.appendingPathComponent("Library.sqlite"))
        try #require(library.ready)
        let connection = EngineConnection(preferences: defaults)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        var closed = false
        func settings(_ pane: SettingsPane) -> some View {
            EngineSettings(connection: connection, library: library, sync: .constant(SyncRequests()),
                           pane: .constant(pane), back: { closed = true },
                           canOpenResources: false, openResource: { _ in Issue.record("Unexpected resource") })
                .environment(\.accessibilityEnabled, true).environment(\.colorScheme, dark ? .dark : .light)
                .defaultAppStorage(defaults)
        }
        let host = NSHostingView(rootView: settings(.accounts))
        window.contentView = host
        defer { window.contentView = nil }
        func refresh() async {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            host.layoutSubtreeIfNeeded()
        }
        await refresh()
        func escape() throws -> Bool {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            return window.performKeyEquivalent(with: event)
        }
        try #require(button("Back to app", in: host) != nil)
        try #require(button("Find a setting", in: host) != nil)
        let search = try #require(input(NSTextField.self, in: host))
        set("bluetooth", in: search)
        await refresh()
        try #require(button("Clear search", in: host) != nil)
        try #require(try escape())
        await refresh()
        #expect(!closed && search.stringValue.isEmpty)
        try #require(try escape())
        #expect(closed)
        closed = false

        host.rootView = settings(.board)
        await refresh()
        let options = try #require(host.segments(containing: "Click only"))
        #expect(options.map { $0.accessibilityLabel?() } == ["Click only", "Drag only", "Both"])
        #expect(options.last?.isAccessibilitySelected?() == true)
        for label in ["Drag only", "Click only", "Both"] {
            let option = try #require(options.first { $0.accessibilityLabel?() == label })
            try #require(option.accessibilityPerformPress?() == true, "Could not select \(label)")
            await refresh()
            #expect(defaults.string(forKey: "pieceMovement") == label)
        }
        let hardware = try #require(input(NSSwitch.self, in: host))
        hardware.state = .on
        try #require(hardware.sendAction(hardware.action, to: hardware.target))
        await refresh()
        #expect(defaults.bool(forKey: ChessnutPreference.key))
        for pane in [SettingsPane.analysis, .training, .storage] {
            host.rootView = settings(pane)
            await refresh()
            #expect(button("Back to app", in: host) != nil)
        }
        let back = try #require(button("Back to app", in: host))
        try #require(back.accessibilityPerformPress?() == true)
        #expect(closed)

        // Inspect the same form outside its native scroll view to access every button.
        let accounts = NSHostingView(rootView: SyncView(library: library, requests: .constant(SyncRequests()),
            canDeleteGames: false).environment(\.accessibilityEnabled, true).defaultAppStorage(defaults))
        window.contentView = accounts
        accounts.layoutSubtreeIfNeeded()
        for site in ["Chess.com", "Lichess"] {
            let add = try #require(button("Add \(site) username", in: accounts))
            try #require(add.accessibilityPerformPress?() == true)
            accounts.layoutSubtreeIfNeeded()
            let name = try #require(input(NSTextField.self, in: accounts))
            set("Example_1", in: name)
            accounts.refreshHost()
            let label = "This is my \(site) account. Sync my public games automatically while Blunderstudy is open."
            let optIn = try #require(button(label, in: accounts))
            func canConnect() -> Bool? {
                button("Connect and sync", in: accounts)?.isAccessibilityEnabled?()
            }
            #expect(canConnect() == false)
            try #require(optIn.accessibilityPerformPress?() == true)
            try await accounts.waitForUI { canConnect() == true }
            set("Example_2", in: name)
            accounts.refreshHost()
            #expect(canConnect() == false)
            let save = try #require(button("Save offline", in: accounts))
            try #require(save.accessibilityPerformPress?() == true)
            accounts.layoutSubtreeIfNeeded()
        }
        #expect(library.chessAccounts.first?.offlineOnly == true)
        #expect(library.lichessAccounts.first?.offlineOnly == true)
    }

    @Test(arguments: [563, 740]) func trainingRowsFitSettingsColumn(width: Int) async throws {
        _ = NSApplication.shared
        let id = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 700),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 12) {
            ReserveSettings()
            ConfidenceSettings()
        }.environment(\.accessibilityEnabled, true).defaultAppStorage(defaults))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let edit = try #require(button("Edit rates", in: host))
        try #require(edit.accessibilityPerformPress?() == true)
        await Task.yield()
        host.layoutSubtreeIfNeeded()

        let pickers = host.segmentedGroups
        #expect(pickers.count == 1 + TrainingMode.allCases.count)
        for picker in pickers {
            let screen = try #require(picker.accessibilityFrame?())
            let frame = host.convert(window.convertFromScreen(screen), from: nil)
            #expect(abs(frame.maxX - CGFloat(width)) <= 2)
            #expect(frame.minX >= 150)
            let options = (picker.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            #expect(options.filter { $0.isAccessibilitySelected?() == true }.count == 1)
            // A proxy picker can report the full row but pack every option into its left edge.
            let last = try #require(options.last?.accessibilityFrame?())
            #expect(abs(last.maxX - screen.maxX) <= 3)
        }
    }

    private func input<T: NSControl>(_ type: T.Type, in view: NSView) -> T? {
        if let control = view as? T, (control as? NSTextField)?.isEditable != false { return control }
        for child in view.subviews {
            if let control = input(type, in: child) { return control }
        }
        return nil
    }

    private func button(_ title: String, in view: NSView) -> AnyObject? {
        (view.accessibilityChildren() ?? []).first { ($0 as AnyObject).accessibilityLabel?() == title } as AnyObject?
    }

    private func set(_ value: String, in text: NSTextField) {
        text.stringValue = value
        text.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: text))
    }
}
