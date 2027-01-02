import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct CoveredPracticeTests {
    private func mounted(_ view: some View, run: @MainActor (NSWindow, @MainActor (Bool) -> Void) async throws -> Void) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let content = view.defaultAppStorage(defaults)
        let host = NSHostingView(rootView: content.workspaceCovered(false))
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await run(window) { covered in
            host.rootView = content.workspaceCovered(covered)
            host.layoutSubtreeIfNeeded()
        }
    }

    @Test func deletionWarningDoesNotIdentifyThePausedGame() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let games = try ["1.e4 e5 2.Nf3 1-0", "1.d4 d5 2.c4 1-0"].map { moves in
            let pgn = "[White \"Alpha\"]\n[Black \"Beta\"]\n\n" + moves
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            return LibraryGame(game: game, side: .white, imported: .distantPast)
        }
        library.confirmImport(games)
        let original = library.deletion(of: games[0]).message(in: library)
        try #require(library.edit { $0.start(items: [.game(games[0].id, 2)], minutes: 0) })
        let linked = library.deletion(of: games[0])
        let unrelated = library.deletion(of: games[1])
        try #require(linked.endsSet && !unrelated.endsSet)
        #expect(linked.message(in: library) == unrelated.message(in: library))
        #expect(linked.message(in: library) != original)
        try #require(library.edit { $0.finish() })
        #expect(library.deletion(of: games[0]).message(in: library) == original)
    }

    @Test func rehearsalResumesThePendingReplyOnce() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let study = try Study.importing("1.e4 e5 *", metadata: LabMetadata(title: "Black replies"))
        let drill = try StudyDrill(study: study, item: nil, side: .black, start: [], lines: [study.mainLine])
        try #require(library.saveStudy(study))
        let initial = library.changeNumber
        try await mounted(RehearsalBoard(library: library, study: study, item: nil, drill: drill)) { window, cover in
            for _ in 0..<100 where library.changeNumber == initial {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(library.changeNumber == initial + 1)
            cover(true)
            try await Task.sleep(for: .milliseconds(650))
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(library.changeNumber == initial + 1)
            cover(false)
            for _ in 0..<100 where library.changeNumber == initial + 1 {
                try await Task.sleep(for: .milliseconds(20))
                window.contentView?.layoutSubtreeIfNeeded()
            }
            let reply = try #require(study.position(in: nil, at: ["e2e4"]))
            #expect(library.practice.measurements?.studyViews?.contains { $0.board == reply.practiceKey } == true)
            #expect(library.changeNumber == initial + 2)
            #expect(library.practice.attempts.isEmpty)
        }
    }

    @Test func coordinatesKeepTheLastAnswerUntilReturn() async throws {
        var round = CoordinateRound(mode: .squares, side: .black)
        for (index, prompt) in round.prompts.enumerated() {
            if index > 0 { round.advance() }
            round.submit(prompt.answer)
        }
        var closed = false
        let view = CoordinateView(round: round) { closed = true }.environment(\.accessibilityEnabled, true)
        try await mounted(view) { window, cover in
            let host = try #require(window.contentView)
            let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            cover(true)
            try await Task.sleep(for: .milliseconds(550))
            cover(false)
            // Only the summary binds Escape to Done. The final feedback is still visible on return.
            #expect(whyNotControl("Done", in: host) == nil)
            #expect(!window.performKeyEquivalent(with: escape))
            #expect(!closed)
            try await host.waitForUI { whyNotControl("Done", in: host) != nil }
            #expect(window.performKeyEquivalent(with: escape))
            #expect(closed)
        }
    }
}
