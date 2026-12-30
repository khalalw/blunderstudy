import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct LibraryBackupSettingsTests {
    @Test(arguments: [false, true])
    func credentialsAndPreview(dark: Bool) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let library = Library()
        await library.open(file: directory.appendingPathComponent("Source/Library.sqlite"))
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        library.confirmImport([LibraryGame(game: game, side: .white, imported: .distantPast)], analyze: false)
        try #require(library.canCompactHistory && library.games.count == 1)

        let connection = EngineConnection(preferences: preferences)
        let window = NSWindow(contentRect: CGRect(x: -3000, y: -3000, width: 560, height: 520),
                              styleMask: .borderless, backing: .buffered, defer: false)
        // The offscreen host is also the sheet's dismissal target. Reuse it for preview.
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil }
        let url = directory.appendingPathComponent("Test.blunderstudy")
        var completed = false
        var saved: URL?
        func display(restoring: Bool, allowed: Bool = true) -> NSView {
            let file = BackupFile(url: url, restoring: restoring)
            let host = NSHostingView(rootView: LibraryBackupSheet(library: library, file: file, canManage: allowed) { result in
                saved = result
                completed = true
            }.environment(connection).environment(\.accessibilityEnabled, true)
                .environment(\.colorScheme, dark ? .dark : .light))
            window.contentView = host
            host.refreshHost()
            return host
        }
        func fields(_ view: NSView) -> [NSSecureTextField] {
            if let field = view as? NSSecureTextField { return [field] }
            return view.subviews.flatMap(fields)
        }
        func type(_ value: String, into field: NSSecureTextField) {
            field.stringValue = value
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            window.contentView?.refreshHost()
        }

        let password = UUID().uuidString
        for allowed in [false, true] {
            let host = display(restoring: false, allowed: allowed)
            try #require(whyNotControl("Include reference collections", in: host) != nil)
            let inputs = fields(host)
            try #require(inputs.count == 2)
            func enabled() -> Bool? { whyNotControl("Create backup", in: host)?.isAccessibilityEnabled?() }
            for text in ["too short", String(repeating: " ", count: 12), String(repeating: "é", count: 2049)] {
                for field in inputs { type(text, into: field) }
                #expect(enabled() == false)
            }
            type(password, into: inputs[0])
            #expect(enabled() == false)
            type(password, into: inputs[1])
            try await host.waitForUI { enabled() == allowed }
        }

        // The default must try linked collections. Only an explicit retry may omit them.
        let references = directory.appendingPathComponent("Source/References")
        let input = directory.appendingPathComponent("Missing.pgn")
        try Data("1.e4 e5 1-0".utf8).write(to: input)
        let reference = try await ReferenceSource.importPGN(input, directory: references.appendingPathComponent("Collections"))
        try JSONEncoder().encode([reference]).write(to: references.appendingPathComponent(CollectionBackup.catalog))
        try FileManager.default.removeItem(at: reference.file)
        let form = try #require(window.contentView)
        try #require(whyNotControl("Create backup", in: form)?.accessibilityPerformPress?() == true)
        let retry = "Back up without collections"
        try await form.waitForUI { whyNotControl(retry, in: form)?.isAccessibilityEnabled?() == true }
        #expect(accessiblePracticeText(form).contains("Missing"))
        #expect(!completed && !FileManager.default.fileExists(atPath: url.path))
        try #require(whyNotControl(retry, in: form)?.accessibilityPerformPress?() == true)
        try await form.waitForUI { completed }
        #expect(saved == url)
        let checked = try await library.previewBackup(from: url, password: password)
        #expect(checked.games == 1 && !checked.includesReferenceCollections)
        completed = false
        let host = display(restoring: true)
        #expect(whyNotControl("Include reference collections", in: host) == nil)
        let inputs = fields(host)
        try #require(inputs.count == 1)
        #expect(whyNotControl("Replace library…", in: host) == nil)
        type(password, into: inputs[0])
        try await host.waitForUI { whyNotControl("Preview", in: host)?.isAccessibilityEnabled?() == true }
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        try #require(window.performKeyEquivalent(with: enter))
        try await host.waitForUI { whyNotControl("Replace library…", in: host) != nil }
        #expect(fields(host).isEmpty)
        #expect(accessiblePracticeText(host).contains("Reference collections were left out"))
        _ = window.performKeyEquivalent(with: enter)
        await Task.yield()
        #expect(!completed && library.games.count == 1)
        #expect(SettingsTopic.matches("encrypted backup") == [.storage])
        #expect(SettingsTopic.matches("move new mac") == [.storage])
    }
}
