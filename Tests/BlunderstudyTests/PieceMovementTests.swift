import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor @Suite(.serialized)
struct PieceMovementTests {
    @Test(arguments: [
        (nil as PieceMovement?, false, ["e2e4", "e2e3"]),
        (.clickOnly, false, ["e2e4"]),
        (.dragOnly, false, ["e2e3"]),
        (.clickOnly, true, ["e2e4"]),
        (.dragOnly, true, ["e2e3"])
    ])
    func pointerMoves(mode: PieceMovement?, showThreats: Bool, expected: [String]) async throws {
        let position = Position()
        var inspected: Int?
        let threats = showThreats ? ThreatDisplay(position: position, map: ThreatMap(position), selected: nil) { inspected = $0 } : nil
        var played = [String]()
        let board = ChessBoard(position: position, side: .white) { played.append($0.uci) }
        try await withBoard(board, mode: mode, threats: threats) { host in
            try await host.pressSquare("e2")
            let pawn = try #require(whyNotControl("e2", in: host)?.accessibilityLabel?())
            #expect(pawn.contains(", selected") == (mode != .dragOnly))
            #expect(inspected == (showThreats && mode == .dragOnly ? 12 : nil)) // e2
            #expect(played.isEmpty)
            try await host.pressSquare("e4")
            if mode == .dragOnly {
                try await host.pressSquare("e2", dragTo: "e5")
                #expect(whyNotControl("e2", in: host)?.accessibilityLabel?() == "e2, White Pawn")
            }
            try await host.pressSquare("e2", dragTo: "e3")
            #expect(played == expected)
        }
    }

    // Exercise both sides of the four-point drag threshold without leaving either square.
    @Test(arguments: [CGFloat(2), 8], [false, true])
    func clickOnlyAcceptsDriftWithinEachSquare(drift: CGFloat, showThreats: Bool) async throws {
        let position = Position()
        let threats = showThreats ? ThreatDisplay(position: position, map: ThreatMap(position), selected: nil) { _ in } : nil
        var played = [String]()
        let board = ChessBoard(position: position, side: .white) { played.append($0.uci) }
        try await withBoard(board, mode: .clickOnly, threats: threats) { host in
            try await host.pressSquare("e2", drift: drift)
            #expect(whyNotControl("e2, White Pawn, selected", in: host) != nil)
            #expect(played.isEmpty)
            try await host.pressSquare("e4", drift: -drift)
            #expect(played == ["e2e4"])
        }
    }

    @Test(arguments: [
        (PieceMovement.clickOnly, true, true), (.clickOnly, false, true),
        (.both, true, false), (.both, false, true),
        (.dragOnly, true, false), (.dragOnly, false, false)
    ])
    func cancelPromotion(mode: PieceMovement, showThreats: Bool, keepsPawn: Bool) async throws {
        let position = try Position(fen: "7k/P7/8/8/8/8/8/4K3 w - - 0 1")
        let threats = showThreats ? ThreatDisplay(position: position, map: ThreatMap(position), selected: nil) { _ in } : nil
        var played = [String]()
        let board = ChessBoard(position: position, side: .white) { played.append($0.uci) }
        try await withBoard(board, mode: mode, threats: threats) { host in
            if mode == .clickOnly {
                try await host.pressSquare("a7")
                try await host.pressSquare("a8")
            } else {
                try await host.pressSquare("a7", dragTo: "a8")
            }
            let cancel = try #require(whyNotControl("Cancel promotion", in: host))
            try #require(cancel.accessibilityPerformPress?() == true)
            try await host.waitForUI { whyNotControl("a7", in: host) != nil }
            let pawn = try #require(whyNotControl("a7", in: host)?.accessibilityLabel?())
            #expect(pawn.contains(", selected") == keepsPawn)
            #expect(played.isEmpty)
            if keepsPawn {
                try await host.pressSquare("a8")
                let knight = try #require(whyNotControl("Promote on a8 to Knight", in: host))
                try #require(knight.accessibilityPerformPress?() == true)
                #expect(played == ["a7a8n"])
            }
        }
    }

    @Test func openingLookupKeepsTheBoardMountedThroughDragBackAndClick() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.e4 d5 2.exd5 Qxd5 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        library.confirmImport([item])
        let openings = OpeningsView(library: library, scope: ReportScope(pool: MaterialPool(item), days: 0))
        try await withBoard(openings.environment(library), mode: .both, threats: nil,
                            size: CGSize(width: 1140, height: 760)) { host in
            try await host.pressSquare("e2", dragTo: "e4") {
                // Inspect the drop before yielding the main actor to the lookup result.
                #expect(whyNotControl("e4, White Pawn", in: host) != nil)
                #expect(whyNotControl("Show games (1)", in: host)?.isAccessibilityEnabled?() == false)
                #expect(host.replaySurface == nil)
            }
            try await host.waitForUI { whyNotControl("Show games (1)", in: host)?.isAccessibilityEnabled?() == true }
            #expect(whyNotControl("e4, White Pawn", in: host) != nil)
            #expect(host.replaySurface == nil)
            let back = try #require(whyNotControl("Back", in: host))
            try #require(back.accessibilityPerformPress?() == true)
            try await host.waitForUI { whyNotControl("e2, White Pawn", in: host) != nil }
            try host.expectSlide(speed: .slow)

            let previous = host.replaySurface
            try await host.pressSquare("e2")
            try await host.pressSquare("e4")
            try await host.waitForUI { whyNotControl("e4, White Pawn", in: host) != nil }
            try host.expectSlide(replacing: previous, speed: .slow)
        }
    }

    private func withBoard(_ board: some View, mode: PieceMovement?, threats: ThreatDisplay?,
                           size: CGSize = CGSize(width: 520, height: 520),
                           test: (NSView) async throws -> Void) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if let mode { defaults.set(mode.rawValue, forKey: PieceMovement.key) }
        defaults.set(ReplaySpeed.slow.rawValue, forKey: "replaySpeed")
        let host = BoardEventHost(rootView: board.defaultAppStorage(defaults)
            .environment(\.threatDisplay, threats).environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -3900, y: -3900), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        try await host.waitForUI { whyNotControl("a1", in: host) != nil }
        try await test(host)
    }
}

extension NSView {
    func pressSquare(_ square: String, dragTo destination: String? = nil, drift: CGFloat = 0,
                     onRelease: (() -> Void)? = nil) async throws {
        try await clickControl(square, dragTo: destination, drift: drift, onRelease: onRelease)
    }

    func clickControl(_ label: String, dragTo destination: String? = nil, drift: CGFloat = 0,
                      onRelease: (() -> Void)? = nil) async throws {
        let window = try #require(window)
        func send(_ type: NSEvent.EventType, _ target: String) async throws {
            let frame = try #require(whyNotControl(target, in: self)?.accessibilityFrame?())
            let x = frame.midX + (type == .leftMouseDown ? 0 : drift)
            let point = window.convertPoint(fromScreen: CGPoint(x: x, y: frame.midY))
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.sendEvent(event)
            if type == .leftMouseUp, let onRelease {
                refreshHost()
                onRelease()
            }
            try await Task.sleep(for: .milliseconds(20))
            refreshHost()
        }
        try await send(.leftMouseDown, label)
        let end = destination ?? label
        if destination != nil || drift != 0 { try await send(.leftMouseDragged, end) }
        try await send(.leftMouseUp, end)
    }
}
