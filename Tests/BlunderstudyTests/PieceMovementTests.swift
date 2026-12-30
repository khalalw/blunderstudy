import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor
struct PieceMovementTests {
    @Test(.serialized, arguments: [
        (nil as String?, false, ["e2e4", "e2e3"]),
        ("Click only", false, ["e2e4"]),
        ("Drag only", false, ["e2e3"]),
        ("Click only", true, ["e2e4"])
    ])
    func pointerMoves(mode: String?, showThreats: Bool, expected: [String]) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if let mode { defaults.set(mode, forKey: "pieceMovement") }

        let position = Position()
        let threats = showThreats ? ThreatDisplay(position: position, map: ThreatMap(position), selected: nil) { _ in } : nil
        var played = [String]()
        let board = ChessBoard(position: position, side: .white) { played.append($0.uci) }
        let host = BoardEventHost(rootView: board.defaultAppStorage(defaults)
            .environment(\.threatDisplay, threats).environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 520, height: 520),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        try await host.waitForUI { whyNotControl("e2, White Pawn", in: host) != nil }

        func send(_ type: NSEvent.EventType, _ square: String) async throws {
            let frame = try #require(whyNotControl(square, in: host)?.accessibilityFrame?())
            let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.sendEvent(event)
            try await Task.sleep(for: .milliseconds(20))
            host.refreshHost()
        }

        try await send(.leftMouseDown, "e2")
        try await send(.leftMouseUp, "e2")
        let pawn = try #require(whyNotControl("e2", in: host)?.accessibilityLabel?())
        #expect(pawn.contains(", selected") == (mode != "Drag only"))
        try await send(.leftMouseDown, "e4")
        try await send(.leftMouseUp, "e4")
        if mode == "Drag only" {
            try await send(.leftMouseDown, "e2")
            try await send(.leftMouseDragged, "e5")
            try await send(.leftMouseUp, "e5")
            #expect(whyNotControl("e2", in: host)?.accessibilityLabel?() == "e2, White Pawn")
        }
        try await send(.leftMouseDown, "e2")
        try await send(.leftMouseDragged, "e3")
        try await send(.leftMouseUp, "e3")
        #expect(played == expected)
    }
}
