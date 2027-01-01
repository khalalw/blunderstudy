import AppKit
import CSQLite
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct UnfamiliarFollowUpTests {
    @Test(arguments: [false, true])
    func unrelatedSavesKeepTheReservedPuzzleUnlessCancelled(cancel: Bool) async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("puzzles.sqlite")
        let store = ReferencePuzzleStore(file: file, includeStarters: true)
        _ = try await store.exampleResults() // Create the isolated database.
        // Hold a read transaction so invite can reserve a puzzle but cannot
        // commit until the test has saved the analysis and optionally cancelled.
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        try #require(sqlite3_open(file.path, &handle) == SQLITE_OK)
        let reader = Connection(handle: try #require(handle))
        try reader.run("BEGIN")
        let count = "SELECT COUNT(*) FROM invitations"
        try #require(try reader.number(count) == 0)
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let library = Library(preferences: defaults)
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item], analyze: false)
        let navigation = WorkspaceNavigation()
        let view = UnfamiliarFollowUp(skill: .mate, store: store)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .workspaceHost(navigation).environment(library).environment(LocalEngine(preferences: defaults))
            .defaultAppStorage(defaults).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1070, height: 790),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let label = "Try an unfamiliar position"
        try await host.waitForUI { whyNotControl(label, in: host) != nil }
        // On macOS 15 the button can be accessible before its initial task has run.
        // Let the host finish mounting before starting the reservation.
        await Task.yield()
        host.refreshHost()
        try #require(whyNotControl(label, in: host)?.accessibilityPerformPress?() == true)

        // SQLite blocks new readers when the write is ready to commit.
        try await host.waitForUI { (try? store.readExamples { try $0?.number(count) }) == nil }
        let stop = try #require(whyNotControl("Cancel", in: host))
        var job = GameAnalysis(item)
        for ply in item.playerPlies {
            let move = game.moves[ply].uci
            let result = Assessment(best: move, bestLine: [move], playedLine: [move], verdict: "", detail: "",
                                    stable: true, grade: .sound)
            try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: ply, in: item)
            library.checkpoint([job])
        }
        if cancel { try #require(stop.accessibilityPerformPress?() == true) }
        try reader.run("COMMIT")
        if cancel {
            _ = try await store.exampleResults() // Let the store finish responding to the request.
            try await host.waitForUI { whyNotControl(label, in: host) != nil }
            #expect(navigation.isEmpty)
        } else {
            // A practice edit after reservation must not discard the invitation either.
            try #require(library.edit { $0.explain(.game(item.id, 0), reason: .other, note: "Opening") })
            try await host.waitForUI { !navigation.isEmpty && whyNotControl("Hint · counts as a miss", in: host) != nil }
            #expect(whyNotControl("Back to practice", in: host) != nil)
        }
        #expect(try reader.number(count) == 1)
    }
}
