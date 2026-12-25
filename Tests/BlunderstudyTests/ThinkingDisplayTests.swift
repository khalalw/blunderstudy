import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor @Suite(.serialized)
struct ThinkingDisplayTests {
    @Test func feedbackLabelsIncludeEveryPlyAndDistinguishUnknownPeeks() throws {
        #expect((0..<5).map(ThinkingLabels.move) == ["Move", "Reply", "Follow-up", "Reply 2", "Follow-up 2"])
        #expect(Set((0..<5).map(ThinkingLabels.total)).count == 5)
        let old = Data(#"{"display":"Blindfold","line":[],"candidates":[],"note":"","seconds":0}"#.utf8)
        var draft = try JSONDecoder().decode(ThinkingDraft.self, from: old)
        #expect(ThinkingLabels.conditions(draft) == "Hidden board · 3 half-moves · Peek not recorded")
        draft.display = .visualize
        #expect(ThinkingLabels.conditions(draft) == "Hidden board · 3 half-moves · Peeked")
        let fresh = ThinkingDraft(display: .visualize, lineLimit: 5)
        #expect(ThinkingLabels.conditions(fresh) == "Visualize · 5 half-moves · No peek")
    }

    @Test func aSavedDraftIsUnfinishedUntilTheLineIsCommitted() throws {
        let game = try #require(PGN.parse(Data("1.e4 e6 2.d4 d5 3.e5 c5 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item])
        try #require(library.edit {
            $0.startThinking(mode: .calculation, clock: .untimed, games: [item], analyses: [:])
        })
        let set = try #require(library.practice.active?.thinking)
        let exercise = try #require(library.practice.active?.current)
        let decision = try #require(Decision(exercise, library: [item]))
        var draft = set.draft
        let reply = try #require(decision.position.playing(decision.example).legalMoves.first)
        let entered = draft.enter("\(decision.example.uci) \(reply.uci)", for: decision, mode: .calculation)
        try #require(entered)
        try #require(library.edit { $0.saveThinking(draft, for: exercise, set: set.id, games: [item], commit: false) })
        #expect(!library.practiceSetAnswered)
        try #require(library.edit { $0.saveThinking(draft, for: exercise, set: set.id, games: [item], commit: true) })
        #expect(library.practiceSetAnswered)
        #expect(library.finishPracticeSet())
        #expect(library.practice.thoughts.map(\.draft) == [draft])
    }

    @Test func launchUsesSavedDisplayAndHidingIsASeparateChoice() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(ThinkingMode.recognition.rawValue, forKey: "thinking.mode")
        defaults.set(ThinkingDisplay.visualize.rawValue, forKey: "thinking.display")
        defaults.set(5, forKey: "thinking.lineLimit")
        let game = try #require(PGN.parse(Data("1.e4 e6 2.d4 d5 3.e5 c5 1-0".utf8)).games.first)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([LibraryGame(game: game, side: .white, imported: .distantPast)])
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 360, height: 510),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil }
        func launch() {
            window.contentView = NSHostingView(rootView:
                ThinkingLaunch(library: library, training: .constant(false))
                    .defaultAppStorage(defaults).environment(\.accessibilityEnabled, true))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        func press(_ label: String) async throws {
            let controls = window.contentView?.accessibilityChildren() ?? []
            let button = try #require(controls.first { ($0 as AnyObject).accessibilityLabel?() == label }, "Missing \(label)")
            try #require((button as AnyObject).accessibilityPerformPress?() == true)
            await Task.yield()
            window.contentView?.layoutSubtreeIfNeeded()
        }
        launch()
        try await press("Hide the board")
        #expect(defaults.string(forKey: "thinking.display") == "Blindfold")
        window.contentView = nil
        launch()
        try await press("Start thinking practice")
        let set = try #require(library.practice.active?.thinking)
        #expect(defaults.string(forKey: "thinking.mode") == "Calculation")
        #expect(set.mode == .calculation)
        #expect(set.draft.display == .blind && set.draft.studying == true)
        #expect(set.draft.lineLimit == 5 && set.draft.peeked == false)

        let session = try #require(library.practice.active)
        window.setContentSize(CGSize(width: 860, height: 570))
        window.contentView = NSHostingView(rootView:
            ThinkingSession(library: library, session: session, set: set, close: {})
                .defaultAppStorage(defaults).environment(\.accessibilityEnabled, true))
        window.contentView?.layoutSubtreeIfNeeded()
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        try #require(window.performKeyEquivalent(with: event))
        await Task.yield()
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(library.practice.active?.thinking?.draft.studying == false)
        func displayControl(_ view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl, control.segmentCount == 2,
               control.label(forSegment: 0) == "Board" { return control }
            for child in view.subviews {
                if let control = displayControl(child) { return control }
            }
            return nil
        }
        let host = try #require(window.contentView)
        let picker = try #require(displayControl(host))
        picker.selectedSegment = 0
        try #require(picker.sendAction(picker.action, to: picker.target))
        await Task.yield()
        let peek = try #require(library.practice.active?.thinking?.draft)
        #expect(peek.peeked == true && peek.recordedDisplay == .blind && peek.display == .board)
        #expect(defaults.string(forKey: "thinking.display") == "Board")
    }
}
