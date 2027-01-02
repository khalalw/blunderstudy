import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct ReflectionTests {
    @Test func reflectionUsesExistingAnswerAndLeavesScheduleAlone() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let exercise = Exercise.sample(Sample.all[0].id)
        try #require(library.edit {
            $0.start(items: [exercise], minutes: 0)
            _ = $0.requestHint(for: exercise, expectedPly: 0, library: [], analyses: [:])
        })
        let answer = try #require(library.practice.answer)
        let due = try #require(library.practice.dueDate(exercise))
        let view = PracticeMore(reflection: PracticeReflection(library: library, answer: answer)) { EmptyView() }
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 288, height: 160),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil }

        func press(_ key: Int) throws -> Bool {
            window.contentView?.layoutSubtreeIfNeeded()
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: String(key),
                charactersIgnoringModifiers: String(key), isARepeat: false, keyCode: UInt16(17 + key)))
            return window.performKeyEquivalent(with: event)
        }

        func render(keys: Bool) throws -> Data {
            let host = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true)
                .environment(\.practiceKeys, keys))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            return try #require(image.representation(using: .png, properties: [:]))
        }

        // Holding a piece suspends shortcuts without moving the reflection button.
        let holding = try render(keys: false)
        let handled = try press(1)
        #expect(!handled)
        #expect(library.practice.answer?.reflection == nil)
        let idle = try render(keys: true)
        #expect(holding.elementsEqual(idle))
        for (i, value) in ["Didn't see it", "Misjudged it", "Rushed", "No plan"].enumerated() {
            try #require(try press(i + 1))
            #expect(library.practice.answer?.reflection == value)
        }
        #expect(try !press(5))
        await Task.yield()
        window.contentView?.layoutSubtreeIfNeeded()
        let host = try #require(window.contentView)
        #expect(whyNotControl("Misjudged it", in: host) == nil)
        #expect(try await host.moreMenuTitles().contains("Edit note…"))
        #expect(library.practice.answer?.reflection == "No plan")
        #expect(library.practice.attempts.count == 1)
        #expect(library.practice.dueDate(exercise) == due)
    }

    @Test func reflectionChoicesFitThePanelAndCanBeCleared() throws {
        _ = NSApplication.shared
        var selection: PracticeReason? = .plan
        let view = ReflectionChoices(selected: selection?.rawValue) { selection = $0 }
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 288, height: 160),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view.environment(\.accessibilityEnabled, true))
        defer { window.contentView = nil }
        window.contentView?.layoutSubtreeIfNeeded()
        let reflection = try #require(window.contentView?.accessibilityChildren()?.first { child in
            (child as AnyObject).accessibilityLabel?() == "Reflection"
        } as AnyObject?)
        // The entire text choice remains clickable, including the space beyond the keycap.
        let choice = try #require(reflection.accessibilityChildren?()?.first { child in
            (child as AnyObject).accessibilityLabel?() == "Misjudged it"
        } as AnyObject?)
        let frame = try #require(choice.accessibilityFrame?())
        #expect(frame.width >= 140 && frame.height >= 30)
        try #require(choice.accessibilityPerformPress?() == true)
        #expect(selection == .misjudged)
        let clear = try #require(reflection.accessibilityChildren?()?.first { child in
            (child as AnyObject).accessibilityLabel?() == "Clear reflection"
        } as AnyObject?)
        try #require(clear.accessibilityPerformPress?() == true)
        #expect(selection == nil)
    }
}
