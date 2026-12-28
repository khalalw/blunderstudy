import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

/// CI test processes have no active app window. Deliver the initial drag
/// to the SwiftUI gesture instead of spending it on activating the window.
final class BoardEventHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct BoardAnnotationPathTests {
    @MainActor @Test(.serialized, arguments: [ColorScheme.light, .dark], [PracticeMark.correct, .miss, nil])
    func squareHighlightsLeaveMoveBadgesUntinted(scheme: ColorScheme, mark: PracticeMark?) throws {
        _ = NSApplication.shared
        let start = Position()
        let move = try #require(start.parse("b3"))
        let board = ChessBoard(position: start.playing(move), side: .white, highlight: move,
                               quality: mark == nil ? .brilliant : nil, coordinateInset: 0)
            .environment(\.practiceMark, mark)
            .environment(\.colorScheme, scheme)
        let host = BoardEventHost(rootView: board)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 560, height: 560),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        host.refreshHost()

        func colors() throws -> (square: NSColor, badge: NSColor) {
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            // Sample the two upper corners of b3. Only the right one has a badge.
            let unit = CGFloat(image.pixelsWide) / 8
            let y = Int(5.1 * unit)
            return (try #require(image.colorAt(x: Int(1.1 * unit), y: y)),
                    try #require(image.colorAt(x: Int(1.9 * unit), y: y)))
        }
        let before = try colors()
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: 105, y: 175), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.sendEvent(event)
        }
        let after = try colors()
        #expect(before.square != after.square)
        #expect(before.badge == after.badge)
    }

    @MainActor @Test(.serialized, arguments: [true, false])
    func secondaryClickCancelsThePieceWithoutDrawing(releaseLeftFirst: Bool) async throws {
        _ = NSApplication.shared
        var played = [Move]()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(BoardAnnotations.Ink.seafoam.rawValue, forKey: "boardArrowColor")
        let board = ChessBoard(position: Position(), side: .white) { played.append($0) }
        let host = BoardEventHost(rootView: board.defaultAppStorage(defaults))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 520),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0.01
        window.setFrameOrigin(NSPoint(x: -3900, y: -3900))
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        func surface(_ view: NSView) -> BoardAnnotationLayer.Surface? {
            if let layer = view as? BoardAnnotationLayer.Surface { return layer }
            for child in view.subviews {
                if let found = surface(child) { return found }
            }
            return nil
        }
        let layer = try #require(surface(host))
        func send(_ type: NSEvent.EventType, _ point: NSPoint, modifiers: NSEvent.ModifierFlags = []) async throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.sendEvent(event)
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
        }
        // Render the annotation surface alone so an unrelated redraw mid-drag
        // cannot leak a preview or dim a mark that's about to be toggled.
        func pixels() throws -> Data { try self.pixels(of: layer) }
        let source = NSPoint(x: 290, y: 110), destination = NSPoint(x: 290, y: 230)
        try await send(.leftMouseDown, source)
        try await send(.leftMouseDragged, destination)
        try await send(.rightMouseDown, destination)
        #expect(!layer.annotations.drawing)
        if releaseLeftFirst { try await send(.leftMouseUp, destination) }
        try await send(.rightMouseDragged, source)
        try await send(.rightMouseUp, source)
        if !releaseLeftFirst { try await send(.leftMouseUp, destination) }
        #expect(played.isEmpty && layer.annotations.marks.isEmpty)
        let clear = try pixels()
        // Highlight the occupied e2 square. The red corners should remain
        // visible without tinting the center of the pawn.
        try await send(.rightMouseDown, source)
        try await send(.rightMouseUp, source)
        let marked = try pixels()
        let width = Int(layer.bounds.width), unit = width / 8
        let corner = ((6 * unit + 3) * width + 4 * unit + 3) * 4
        let center = ((6 * unit + unit / 2) * width + 4 * unit + unit / 2) * 4
        #expect(marked[corner] > marked[corner + 1] && marked[corner + 3] > 0)
        // The resampled WebP alpha can leave one level of rounding in an 8-bit mask.
        #expect(marked[center + 3] <= 1)
        try await send(.rightMouseDown, source)
        try await send(.rightMouseUp, source)
        #expect(try pixels() == clear)
        try await send(.rightMouseDown, source)
        #expect(try pixels() == clear)
        try await send(.rightMouseDragged, destination)
        #expect(try pixels() == clear)
        try await send(.rightMouseUp, destination)
        #expect(layer.annotations.marks.count == 1)
        let arrow = try pixels()
        #expect(arrow != clear)
        try await send(.rightMouseDown, source)
        try await send(.rightMouseDragged, destination)
        #expect(try pixels() == arrow)
        try await send(.rightMouseUp, NSPoint(x: 5, y: 5))
        #expect(try pixels() == arrow)
        try await send(.rightMouseDown, source)
        try await send(.rightMouseDragged, destination)
        try await send(.rightMouseUp, destination)
        #expect(try pixels() == clear)
        try await send(.rightMouseDown, destination)
        #expect(try pixels() == clear)
        try await send(.rightMouseUp, destination)
        #expect(try pixels() != clear)
        #expect(layer.annotations.marks.map(\.ink) == [.red])
        try await send(.rightMouseDown, destination)
        try await send(.rightMouseUp, destination)
        #expect(layer.annotations.marks.isEmpty)
        #expect(try pixels() == clear)
        try await send(.rightMouseDown, destination, modifiers: .shift)
        try await send(.rightMouseUp, destination, modifiers: .shift)
        #expect(layer.annotations.marks.map(\.ink) == [.blue])
        try await send(.leftMouseDown, source)
        try await send(.leftMouseDragged, destination)
        try await send(.leftMouseUp, destination)
        #expect(played.map(\.uci) == ["e2e4"])
        #expect(layer.annotations.marks.isEmpty)

        try #require(layer.ink == .seafoam)
        try await send(.rightMouseDown, source)
        try await send(.rightMouseDragged, destination)
        #expect(layer.annotations.preview?.ink == .seafoam)
        // Change the preference mid-drag. SwiftUI owns the surface ink on every redraw.
        defaults.set(BoardAnnotations.Ink.lilac.rawValue, forKey: "boardArrowColor")
        let deadline = ContinuousClock.now + .seconds(3)
        while layer.ink != .lilac && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
        }
        try #require(layer.ink == .lilac)
        try await send(.rightMouseUp, destination)
        try await send(.rightMouseDown, destination)
        try await send(.rightMouseDragged, source)
        try await send(.rightMouseUp, source)
        #expect(layer.annotations.marks.map(\.ink) == [.seafoam, .lilac])
        try await send(.rightMouseDown, destination)
        try await send(.rightMouseUp, destination)
        #expect(layer.annotations.marks.map(\.ink) == [.seafoam, .lilac, .red])
    }

    @MainActor private func pixels(of layer: BoardAnnotationLayer.Surface) throws -> Data {
        let width = Int(layer.bounds.width)
        let bitmap = try #require(CGContext(data: nil, width: width, height: width,
                                            bitsPerComponent: 8, bytesPerRow: width * 4,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.clear(layer.bounds)
        // Match the flipped annotation view so row 0 in the buffer is rank 8.
        bitmap.translateBy(x: 0, y: layer.bounds.height)
        bitmap.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
        layer.draw(layer.bounds)
        return Data(bytes: try #require(bitmap.data), count: width * width * 4)
    }

    @MainActor @Test(arguments: BoardPerspective.allCases)
    func diagonalThreatClearsTheRingAndTheRingCoversOtherArrows(side: BoardPerspective) throws {
        _ = NSApplication.shared
        let start = try Position(fen: "k3r3/8/8/3p4/8/2R5/4N3/4K3 b - - 0 1")
        let end = start.playing(try #require(start.parse("d4")))
        let layer = BoardAnnotationLayer.Surface(frame: CGRect(x: 0, y: 0, width: 800, height: 800))
        layer.configure(side: side, position: end, feedback: nil)
        for previous in [nil, start] {
            let map = ThreatMap(end, previous: previous)
            let threat = try #require(map.threats.first { $0.move.uci == "d4c3" })
            layer.arrows = .threats([threat][...])
            layer.targets = [threat]
            let image = try pixels(of: layer)
            let cell = side.cell(for: threat.target)
            // Sample toward d4 from the center of c3, with 100 pixels per square.
            func pixel(_ dx: Int, _ dy: Int) -> Int {
                let x = cell % 8 * 100 + 50 + (side == .white ? dx : -dx - 1)
                let y = cell / 8 * 100 + 50 + (side == .white ? -dy - 1 : dy)
                return (y * 800 + x) * 4
            }
            #expect(image[pixel(43, 43) + 3] > 200) // arrow tip
            #expect(image[pixel(38, 38) + 3] == 0) // gap, even beside the New dot
            #expect(image[pixel(18, 18) + 3] == 0) // leave the piece visible
            let ring = pixel(31, 31)
            #expect(image[ring] > 200 && image[ring + 3] > 240)
            // A lesson can cross the ring even when automatic arrows are suppressed.
            layer.arrows = .lesson([threat.move], .blue)
            let lesson = try pixels(of: layer)
            #expect(lesson[ring] > 200 && lesson[ring + 3] > 240)
            #expect(lesson[pixel(38, 38) + 2] > 100)
        }
    }

    @Test func secondaryPressColors() {
        typealias Ink = BoardAnnotations.Ink
        #expect(Ink(modifiers: []) == .amber)
        #expect(Ink(modifiers: .shift) == .blue)
        #expect(Ink(modifiers: .command) == .red)
        #expect(Ink(modifiers: [.shift, .command]) == .amber)
        #expect(Ink(modifiers: [.option, .capsLock]) == .amber)
        for ink in Ink.allCases {
            #expect(Ink(modifiers: [], preferred: ink) == ink)
            #expect(Ink(modifiers: .option, preferred: ink) == ink)
            #expect(Ink(modifiers: .shift, preferred: ink) == .blue)
            #expect(Ink(modifiers: .command, preferred: ink) == .red)
            #expect(Ink(modifiers: [.shift, .command], preferred: ink) == .amber)
        }
    }

    @Test(arguments: BoardPerspective.allCases)
    func opaqueHighlightsKeepInsideCoordinatesVisible(side: BoardPerspective) throws {
        var annotations = BoardAnnotations()
        annotations.begin(at: side.square(at: 56))
        let mark = try #require(annotations.preview)
        let area = mark.path(side: side, unit: 100, protectLabels: true)
        #expect(!area.contains(CGPoint(x: 10, y: 715), using: .evenOdd))
        #expect(!area.contains(CGPoint(x: 90, y: 785), using: .evenOdd))
        #expect(area.contains(CGPoint(x: 10, y: 785), using: .evenOdd))
        #expect(area.contains(CGPoint(x: 50, y: 750), using: .evenOdd))
    }

    @Test(arguments: BoardPerspective.allCases)
    func forkArrowsBendWithoutRetracingTheFirstJump(side: BoardPerspective) throws {
        func center(_ square: Int) -> CGPoint {
            let cell = side.cell(for: square)
            return CGPoint(x: (cell % 8) * 100 + 50, y: (cell / 8) * 100 + 50)
        }
        let d5 = 35, e6 = 44, c7 = 50, d7 = 51, e7 = 52, c8 = 58, e8 = 60
        var arrows = BoardAnnotations()
        arrows.begin(at: d5)
        arrows.finish(at: e7)
        arrows.begin(at: e7)
        arrows.finish(at: c8)
        let first = try #require(arrows.marks.first)
        let capture = try #require(arrows.marks.last)
        let jump = first.path(side: side, unit: 100)
        #expect(jump.contains(center(d7)))
        #expect(!jump.contains(center(e6)))
        let second = capture.path(side: side, unit: 100, after: first)
        #expect(second.contains(center(e8)))
        #expect(!second.contains(center(d7)))
        #expect(!second.contains(center(c7)))
        // The same capture drawn on its own still goes two squares first.
        #expect(capture.path(side: side, unit: 100).contains(center(c7)))
    }

    @Test(arguments: BoardPerspective.allCases)
    func fullSquareHighlightsAndFlatEndedArrows(side: BoardPerspective) throws {
        let unit: CGFloat = 61.5
        func center(_ square: Int) -> CGPoint {
            let cell = side.cell(for: square)
            return CGPoint(x: (CGFloat(cell % 8) + 0.5) * unit, y: (CGFloat(cell / 8) + 0.5) * unit)
        }
        func point(from origin: CGPoint, toward end: CGPoint, along: CGFloat, across: CGFloat = 0) -> CGPoint {
            let dx = end.x - origin.x, dy = end.y - origin.y
            let scale = unit / hypot(dx, dy)
            return CGPoint(x: origin.x + scale * (dx * along - dy * across),
                           y: origin.y + scale * (dy * along + dx * across))
        }
        for from in 0..<64 {
            for to in 0..<64 {
                var annotations = BoardAnnotations()
                annotations.begin(at: from)
                annotations.drag(to: to)
                let mark = try #require(annotations.preview)
                let path = mark.path(side: side, unit: unit)
                let start = center(from), tip = center(to)
                if from == to {
                    let rect = CGRect(x: start.x - unit / 2, y: start.y - unit / 2, width: unit, height: unit)
                    #expect(path.boundingBoxOfPath == rect)
                    #expect(path.contains(start))
                    #expect(path.contains(CGPoint(x: rect.minX + 1, y: rect.minY + 1)))
                    #expect(path.contains(CGPoint(x: rect.maxX - 1, y: rect.maxY - 1)))
                    continue
                }

                let corner = mark.bend.map(center)
                let first = corner ?? tip, last = corner ?? start
                #expect(!path.contains(start))
                #expect(!path.contains(point(from: start, toward: first, along: 0.35)))
                #expect(path.contains(point(from: start, toward: first, along: 0.37, across: 0.105)))
                #expect(!path.contains(point(from: start, toward: first, along: 0.5, across: 0.115)))
                if let corner {
                    // The outer corner must be square, not rounded or beveled.
                    let outside = point(from: corner, toward: start, along: -0.10)
                    #expect(path.contains(CGPoint(x: outside.x + (corner.x - tip.x) * 0.10,
                                                  y: outside.y + (corner.y - tip.y) * 0.10)))
                }
                #expect(path.contains(point(from: tip, toward: last, along: 0.02)))
                #expect(!path.contains(point(from: tip, toward: last, along: -0.02)))
                #expect(path.contains(point(from: tip, toward: last, along: 0.35, across: 0.25)))
                #expect(path.contains(point(from: tip, toward: last, along: 0.35, across: -0.25)))
                #expect(!path.contains(point(from: tip, toward: last, along: 0.35, across: 0.27)))
                #expect(!path.contains(point(from: tip, toward: last, along: 0.37, across: 0.20)))
                #expect(path.contains(point(from: tip, toward: last, along: 0.48)))
            }
        }
    }
}
