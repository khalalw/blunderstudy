@preconcurrency import AppKit
import SwiftUI
import TrainerCore

extension EnvironmentValues {
    var boardMarkOpacity: CGFloat {
        accessibilityReduceTransparency ? 1 : colorSchemeContrast == .increased ? 0.92 : 0.68
    }
}

/// A transparent layer over the grid. Only a secondary press that began here owns a drag.
struct BoardAnnotationLayer: NSViewRepresentable {
    enum Arrows: Equatable {
        case lesson([Move], BoardAnnotations.Ink)
        case threats(ArraySlice<ThreatMap.Threat>)
    }

    let side: BoardPerspective
    let position: Position?
    let feedback: CoordinateFeedback?
    let pieces: PieceSet
    let protectLabels: Bool
    let ink: BoardAnnotations.Ink
    let arrows: Arrows?
    let targets: [ThreatMap.Threat]
    let cancelPiecePress: (Int) -> Bool

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }

    func updateNSView(_ view: Surface, context: Context) {
        view.cancelPiecePress = cancelPiecePress
        view.acceptsEvents = context.environment.isEnabled
        view.ink = ink
        view.arrows = arrows
        view.targets = targets
        view.pieces = pieces
        view.protectLabels = protectLabels
        view.configure(side: side, position: position, feedback: feedback)
        view.markOpacity = context.environment.boardMarkOpacity
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        view.stopTracking()
    }

    final class Surface: NSView {
        private var side = BoardPerspective.white
        private var position: Position?
        private var feedback: CoordinateFeedback?
        private(set) var annotations = BoardAnnotations()
        var arrows: Arrows? {
            didSet { if arrows != oldValue { needsDisplay = true } }
        }
        var targets = [ThreatMap.Threat]() {
            didSet { if targets != oldValue { needsDisplay = true } }
        }
        // Decide here so drawing or clearing an arrow takes effect in the
        // same redraw. A single-square highlight leaves threat arrows alone.
        var visibleArrows: Arrows? {
            if case .threats = arrows, annotations.marks.contains(where: { $0.from != $0.to }) { return nil }
            return arrows
        }
        var ink: BoardAnnotations.Ink = .defaultArrow
        var pieces = PieceSet.defaultSet {
            didSet { if pieces != oldValue { needsDisplay = true } }
        }
        var protectLabels = false {
            didSet { if protectLabels != oldValue { needsDisplay = true } }
        }
        private var monitor: Any?
        var cancelPiecePress: (Int) -> Bool = { _ in false }
        private var primarySquare: Int?
        private var cancellingPiece = false
        // In-window review can cover an earlier board without dismantling it.
        // A local AppKit event monitor bypasses SwiftUI hit testing.
        var acceptsEvents = true {
            didSet { if oldValue && !acceptsEvents { cancelDrawing() } }
        }
        var markOpacity = EnvironmentValues().boardMarkOpacity {
            didSet { if markOpacity != oldValue { needsDisplay = true } }
        }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(side: BoardPerspective, position: Position?, feedback: CoordinateFeedback?) {
            guard self.side != side || self.position != position || self.feedback != feedback else { return }
            self.side = side
            self.position = position
            self.feedback = feedback
            annotations.clear()
            needsDisplay = true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopTracking()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowResigned(_:)),
                                                  name: NSWindow.didResignKeyNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.rightMouseDown, .rightMouseDragged, .rightMouseUp, .leftMouseDown, .leftMouseUp]
            ) { [weak self] event in
                let handled = MainActor.assumeIsolated { self?.handle(event) ?? false }
                return handled ? nil : event
            }
        }

        func stopTracking() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            cancelDrawing()
        }

        @objc private func windowResigned(_ notification: Notification) {
            cancelDrawing()
        }

        private func cancelDrawing() {
            primarySquare = nil
            cancellingPiece = false
            annotations.cancel()
            needsDisplay = true
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard acceptsEvents, let window, event.window === window, window.attachedSheet == nil,
                  !isHiddenOrHasHiddenAncestor else { return false }
            let point = convert(event.locationInWindow, from: nil)
            let square = visibleRect.contains(point) ? side.square(at: point, cellSize: bounds.width / 8) : nil
            switch event.type {
            case .leftMouseDown:
                primarySquare = square
                if square != nil {
                    annotations.clear()
                    needsDisplay = true
                }
                return false // Always let the board's press, click and drag gestures run.
            case .leftMouseUp:
                primarySquare = nil
                return false
            case .rightMouseDown:
                // Claim the entire secondary gesture even if the primary
                // button is released first or the piece left the board.
                cancellingPiece = primarySquare.map(cancelPiecePress) ?? false
                if cancellingPiece {
                    annotations.cancel()
                    needsDisplay = true
                    return true
                }
                guard let square else { return false }
                annotations.begin(at: square, ink: .init(modifiers: event.modifierFlags, preferred: ink),
                                  highlight: .init(modifiers: event.modifierFlags, preferred: .red))
            case .rightMouseDragged where cancellingPiece:
                return true
            case .rightMouseUp where cancellingPiece:
                cancellingPiece = false
                return true
            case .rightMouseDragged where annotations.drawing:
                annotations.drag(to: square)
            case .rightMouseUp where annotations.drawing:
                annotations.finish(at: square)
                needsDisplay = true
            default:
                return false
            }
            return true
        }

        override func draw(_ dirtyRect: NSRect) {
            let unit = bounds.width / 8
            guard unit > 0, let context = NSGraphicsContext.current?.cgContext else { return }
            func arrow(_ move: Move, ink: BoardAnnotations.Ink) -> BoardAnnotations.Mark? {
                var arrow = BoardAnnotations()
                arrow.begin(at: move.from, ink: ink)
                arrow.drag(to: move.to)
                return arrow.preview
            }
            switch visibleArrows {
            case let .lesson(moves, ink):
                var previous: BoardAnnotations.Mark?
                for move in moves {
                    let mark = arrow(move, ink: ink)
                    mark?.draw(in: context, side: side, unit: unit, opacity: markOpacity, after: previous)
                    previous = mark
                }
            case .threats(let threats):
                for threat in threats.reversed() {
                    guard let mark = arrow(threat.move, ink: threat.ink) else { continue }
                    let path = mark.threatPath(side: side, unit: unit, target: threat.target,
                                               fromRing: targets.contains { $0.target == mark.from })
                    let color = mark.ink.color.withAlphaComponent(max(0.88, markOpacity))
                    stroke(path, in: context, color: color, width: unit * 0.07, unit: unit)
                }
            case nil: break
            }
            // Cut the piece silhouette out of the tint, then draw all arrows
            // above it, even when the destination was highlighted last.
            for mark in annotations.marks where mark.from == mark.to {
                let area = mark.path(side: side, unit: unit, protectLabels: protectLabels)
                let rect = area.boundingBox
                let figure = position.flatMap { pieces.figureImage($0.pieces[mark.from]) }
                if figure != nil { context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil) }
                context.setFillColor(mark.ink.color.withAlphaComponent(markOpacity).cgColor)
                context.addPath(area)
                context.fillPath(using: .evenOdd)
                if let figure {
                    figure.draw(in: rect, from: .zero, operation: .destinationOut, fraction: 1,
                                respectFlipped: true, hints: nil)
                    context.endTransparencyLayer()
                }
            }
            for mark in annotations.marks where mark.from != mark.to {
                mark.draw(in: context, side: side, unit: unit, opacity: markOpacity)
            }
            // Outline every victim once, even when other arrows take priority.
            // Mate and en passant target a different square from the arrow tip.
            var marked = Set<Int>()
            for threat in targets where marked.insert(threat.target).inserted {
                let cell = side.cell(for: threat.target)
                let rect = CGRect(x: (CGFloat(cell % 8) + 0.05) * unit, y: (CGFloat(cell / 8) + 0.05) * unit,
                                  width: unit * 0.9, height: unit * 0.9)
                let color = threat.ink.color
                let width = max(1.5, unit * (threat.isNew ? 0.039 : 0.027))
                stroke(CGPath(ellipseIn: rect, transform: nil), in: context, color: color, width: width, unit: unit)
                if threat.isNew {
                    // The dot also distinguishes new threats without relying on color.
                    let dot = CGRect(x: rect.midX + 0.25 * unit, y: rect.midY - 0.39 * unit,
                                     width: 0.14 * unit, height: 0.14 * unit)
                    context.setStrokeColor(NSColor.black.withAlphaComponent(0.58).cgColor)
                    context.setLineWidth(max(1.5, unit * 0.022))
                    context.strokeEllipse(in: dot)
                    context.setFillColor(color.cgColor)
                    context.fillEllipse(in: dot)
                }
            }
        }

        // A fine dark edge separates the ink from pale squares and other arrows.
        private func stroke(_ path: CGPath, in context: CGContext, color: NSColor, width: CGFloat, unit: CGFloat) {
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineWidth(width + max(1.5, unit * 0.022))
            context.setStrokeColor(NSColor.black.withAlphaComponent(0.58).cgColor)
            context.addPath(path)
            context.strokePath()
            context.setLineWidth(width)
            context.setStrokeColor(color.cgColor)
            context.addPath(path)
            context.strokePath()
        }
    }
}

private extension ThreatMap.Threat {
    var ink: BoardAnnotations.Ink { isNew ? .rose : .honey }
}

extension BoardAnnotations.Ink {
    // Leave Option free for the coordinate drill's peek gesture.
    init(modifiers: NSEvent.ModifierFlags, preferred: Self = .defaultArrow) {
        switch (modifiers.contains(.shift), modifiers.contains(.command)) {
        case (false, false): self = preferred
        case (true, false): self = .blue
        case (false, true): self = .red
        case (true, true): self = .amber
        }
    }

    fileprivate var needsEdge: Bool {
        switch self {
        case .lilac, .periwinkle, .seafoam, .rose, .honey: true
        case .green, .blue, .red, .amber: false
        }
    }

    var color: NSColor {
        switch self {
        case .lilac: NSColor(srgbRed: 212/255, green: 166/255, blue: 1, alpha: 1)
        case .periwinkle: NSColor(srgbRed: 146/255, green: 156/255, blue: 1, alpha: 1)
        case .seafoam: NSColor(srgbRed: 141/255, green: 232/255, blue: 190/255, alpha: 1)
        case .rose: NSColor(srgbRed: 249/255, green: 158/255, blue: 190/255, alpha: 1)
        case .honey: NSColor(srgbRed: 1, green: 209/255, blue: 127/255, alpha: 1)
        case .green: NSColor(srgbRed: 0.08, green: 0.76, blue: 0.36, alpha: 1)
        case .blue: NSColor(srgbRed: 0.03, green: 0.59, blue: 1.00, alpha: 1)
        case .red: NSColor(srgbRed: 0.98, green: 0.34, blue: 0.22, alpha: 1)
        case .amber: NSColor(srgbRed: 1.00, green: 0.68, blue: 0.00, alpha: 1)
        }
    }
}

private extension BoardPerspective {
    func center(of square: Int, unit: CGFloat) -> CGPoint {
        let cell = cell(for: square)
        return CGPoint(x: (CGFloat(cell % 8) + 0.5) * unit, y: (CGFloat(cell / 8) + 0.5) * unit)
    }
}

extension BoardAnnotations.Mark {
    /// Short arrows between orthogonally adjacent pieces need the space inside
    /// the ring. Mate and en passant point to the actual landing square.
    func threatPath(side: BoardPerspective, unit: CGFloat, target: Int, fromRing: Bool) -> CGPath {
        let start = side.center(of: from, unit: unit), end = side.center(of: to, unit: unit)
        let corner = bend.map { side.center(of: $0, unit: unit) }
        let first = corner ?? end, last = corner ?? start
        let adjacent = abs(from % 8 - to % 8) + abs(from / 8 - to / 8) == 1
        let inset: CGFloat = target != to ? 0 : adjacent ? 0.12 : 0.61
        let tail = (fromRing && !adjacent ? 0.61 : 0.4) * unit / hypot(first.x - start.x, first.y - start.y)
        let scale = unit / hypot(end.x - last.x, end.y - last.y)
        let dx = (end.x - last.x) * scale, dy = (end.y - last.y) * scale
        let tip = CGPoint(x: end.x - dx * inset, y: end.y - dy * inset)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: start.x + (first.x - start.x) * tail, y: start.y + (first.y - start.y) * tail))
        if let corner { path.addArc(tangent1End: corner, tangent2End: tip, radius: unit * 0.17) }
        path.addLine(to: tip)
        let base = CGPoint(x: tip.x - dx * 0.135, y: tip.y - dy * 0.135)
        path.move(to: CGPoint(x: base.x + dy * 0.135, y: base.y - dx * 0.135))
        path.addLine(to: tip)
        path.addLine(to: CGPoint(x: base.x - dy * 0.135, y: base.y + dx * 0.135))
        return path
    }

    func draw(in context: CGContext, side: BoardPerspective, unit: CGFloat, opacity: CGFloat, after previous: Self? = nil) {
        let path = path(side: side, unit: unit, after: previous)
        if ink.needsEdge && from != to {
            context.setStrokeColor(NSColor.black.withAlphaComponent(opacity * 0.58).cgColor)
            context.setLineWidth(max(1, unit * 0.025))
            context.setLineJoin(.round)
            context.addPath(path)
            context.strokePath()
        }
        context.setFillColor(ink.color.withAlphaComponent(opacity).cgColor)
        context.addPath(path)
        context.fillPath()
    }

    func path(side: BoardPerspective, unit: CGFloat, after previous: Self? = nil, protectLabels: Bool = false) -> CGPath {
        func center(_ square: Int) -> CGPoint { side.center(of: square, unit: unit) }
        let start = center(from), tip = center(to)
        if from == to {
            let rect = CGRect(x: start.x - unit / 2, y: start.y - unit / 2, width: unit, height: unit)
            let area = CGMutablePath()
            area.addRect(rect)
            // With opaque marks, leave both coordinate corners readable on the edge.
            if protectLabels {
                let cell = side.cell(for: from)
                let corner = min(unit / 2, max(14, unit * 0.30))
                if cell % 8 == 0 {
                    area.addRect(CGRect(x: rect.minX, y: rect.minY, width: corner, height: corner))
                }
                if cell >= 56 {
                    area.addRect(CGRect(x: rect.maxX - corner, y: rect.maxY - corner, width: corner, height: corner))
                }
            }
            return area
        }

        // Leave the source piece visible. A knight's first leg sets the flat
        // tail's direction and its second leg points into the target square.
        var corner = bend.map(center)
        // When the long leg would retrace the previous jump's last square,
        // take the other corner of the same rectangle (short leg first).
        if let bend, previous?.to == from, previous?.bend == (from + bend) / 2 {
            corner = center(from + to - bend)
        }
        let first = corner ?? tip
        let inset = 0.36 * unit / hypot(first.x - start.x, first.y - start.y)
        let tail = corner ?? start
        let dx = tip.x - tail.x, dy = tip.y - tail.y
        let scale = unit / hypot(dx, dy)
        let ux = dx * scale, uy = dy * scale
        let base = CGPoint(x: tip.x - ux * 0.36, y: tip.y - uy * 0.36)
        let shaft = CGMutablePath()
        shaft.move(to: CGPoint(x: start.x + (first.x - start.x) * inset,
                               y: start.y + (first.y - start.y) * inset))
        if let corner { shaft.addLine(to: corner) }
        shaft.addLine(to: CGPoint(x: base.x + ux * 0.02, y: base.y + uy * 0.02))

        let head = CGMutablePath()
        head.move(to: tip)
        head.addLine(to: CGPoint(x: base.x + uy * 0.26, y: base.y - ux * 0.26))
        head.addLine(to: CGPoint(x: base.x - uy * 0.26, y: base.y + ux * 0.26))
        head.closeSubpath()

        // One fill keeps the translucent ink even at the neck and the bend.
        return shaft.copy(strokingWithWidth: unit * 0.22, lineCap: .butt, lineJoin: .miter, miterLimit: 2)
            .union(head)
    }
}
