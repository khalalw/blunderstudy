import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct WhyNotReportTests {
    @Test func reportRewindsOnlyTheQuestionAndKeepsBlindRetriesHidden() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let pgn = """
        [White "Alpha"]
        [Black "Beta"]
        [Result "0-1"]

        1.f3 e5 2.g4 Qh4# 0-1
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        let assessment = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4", "d8h4"],
                                    verdict: "Miss", detail: "", stable: true, grade: .miss,
                                    witness: SearchWitness(discovery: "e2e4", best: ["e2e4"], played: ["g2g4", "d8h4"]),
                                    scores: MatchedScores(earlyBest: 1100, earlyPlayed: 800, best: 1100, played: 800, agreed: true))
        var analysis = GameAnalysis(item)
        try analysis.record(.init(assessment: assessment, engine: "Fixture", checked: .now), at: 2, in: item)
        library.checkpoint([analysis])
        let exercise = Exercise.game(item.id, 2)
        try #require(library.edit { $0.scheduleReview(exercise, days: 7) })
        let due = try #require(library.practice.dueDate(exercise))

        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1140, height: 820),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = BoardEventHost(rootView: GameReview(item: item, library: library, startPly: 3, back: {})
            .defaultAppStorage(defaults).environment(\.accessibilityEnabled, true)
            .environment(LocalEngine(preferences: defaults)).environment(library))
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil }

        func control(_ label: String) -> AnyObject? {
            whyNotControl(label, in: host)
        }
        func press(_ label: String) async throws {
            let element = try #require(control(label), "Missing \(label)")
            try #require(element.accessibilityPerformPress?() == true)
            host.layoutSubtreeIfNeeded()
            await Task.yield()
        }
        func drag(_ from: String, to: String) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                let square = type == .leftMouseDown ? from : to
                let frame = try #require(control(square)?.accessibilityFrame?(), "Missing \(square)")
                let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                NSApp.sendEvent(event)
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        try await press("Game report")
        #expect(control("g4, White Pawn") != nil)
        #expect(control("Show threats") != nil)
        let explanation = try #require(game.reviewExplanation(at: 2, analysis: analysis))
        try await checkExplanationOrder(explanation, in: host)
        try await press("Try another move")
        #expect(control("g2, White Pawn") != nil)
        #expect(control("f3, White Pawn") != nil)
        try await press("Show threats")
        try await press("Back to feedback")
        #expect(control("g4, White Pawn") != nil)
        #expect(defaults.bool(forKey: "showThreats"))
        try await press("Learn from mistakes (1)")
        #expect(control("e2, White Pawn") != nil)
        #expect(control("Try another move") == nil)
        #expect(control("Show threats") == nil)
        #expect(!accessiblePracticeText(host).contains("Qh4#"))

        window.alphaValue = 0.01
        window.orderFrontRegardless()
        try await drag("g2", to: "g4")
        try #require(control("g4, White Pawn") != nil)
        #expect(control("Show threats") == nil)
        #expect(control("Inspect a piece") == nil)
        #expect(control("Replay line") == nil)
        #expect(!accessiblePracticeText(host).contains("Qh4#"))
        try await press("Show solution")
        #expect(control("Show threats") != nil)
        for _ in 0..<20 {
            if accessiblePracticeText(host).contains("In your game") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let solution = accessiblePracticeText(host)
        #expect(solution.contains("In your game") && solution.contains("Qh4#"))
        try await press("Your line")
        #expect(control("Show threats") != nil)
        try await press("Try again")
        #expect(control("Show threats") == nil)
        #expect(control("Inspect a piece") == nil)
        #expect(!accessiblePracticeText(host).contains("Qh4#"))
        try await drag("e2", to: "e4")
        try #require(control("e4, White Pawn") != nil)
        #expect(control("Show threats") != nil)
        try await host.waitForUI { control("Inspect a piece") != nil }
        #expect(defaults.bool(forKey: "showThreats"))
        #expect(library.practice.attempts.isEmpty)
        #expect(library.practice.dueDate(exercise) == due)
        #expect(library.analyses[item.id]?.generation == analysis.generation)
    }
}

@MainActor
func whyNotControl(_ label: String, in host: NSView) -> AnyObject? {
    guard let window = host.window else { return nil }
    host.layoutSubtreeIfNeeded()
    // The report's scroll area and the board have separate native hosts.
    func find(_ label: String, in view: NSView) -> AnyObject? {
        for child in view.accessibilityChildren() ?? [] {
            let element = child as AnyObject
            if let name = element.accessibilityLabel?(), name == label || name.hasPrefix(label + ",") {
                return element
            }
        }
        // SwiftUI can omit scroll contents from accessibilityChildren
        // while still exposing the controls through native hit-testing.
        if view.enclosingScrollView != nil {
            let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
            let point = window.convertPoint(toScreen: view.convert(center, to: nil))
            if let hit = host.accessibilityHitTest(point), (hit as AnyObject).accessibilityLabel?() == label {
                return hit as AnyObject
            }
        }
        for child in view.subviews {
            if let match = find(label, in: child) { return match }
        }
        return nil
    }
    return find(label, in: host) ?? host.visibleControls(named: label).first
}

// The scroll area's accessibility children omit SwiftUI text. Ask AppKit
// for the accessible text above the threat controls, in the inspector's reading order.
@MainActor
func checkExplanationOrder(_ text: String, in host: NSView, above control: String = "Show threats") async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    repeat {
        host.layoutSubtreeIfNeeded()
        let anchor = try #require(whyNotControl(control, in: host))
        let frame = try #require(anchor.accessibilityFrame?())
        let window = try #require(host.window)
        let top = window.convertToScreen(host.convert(host.bounds, to: nil)).maxY
        for y in stride(from: top - 1, through: frame.maxY, by: -6) {
            let point = CGPoint(x: frame.minX + 20, y: y)
            guard let hit = host.accessibilityHitTest(point) as AnyObject?,
                  hit.accessibilityRole?() == .staticText else { continue }
            let value: String? = hit.accessibilityValue?()
            if value == text || hit.accessibilityLabel?() == text {
                let explanation = try #require(hit.accessibilityFrame?())
                #expect(explanation.minY >= frame.maxY)
                return
            }
        }
        try await Task.sleep(for: .milliseconds(20))
    } while ContinuousClock.now < deadline
    Issue.record("Missing accessible explanation above \(control): \(text)")
}
