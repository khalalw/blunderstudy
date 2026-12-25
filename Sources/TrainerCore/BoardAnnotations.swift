import Foundation

extension BoardPerspective {
    /// The playable grid starts at the top left, inside the coordinate labels.
    public func square(at point: CGPoint, cellSize: CGFloat) -> Int? {
        guard cellSize > 0, point.x >= 0, point.y >= 0,
              point.x < cellSize * 8, point.y < cellSize * 8 else { return nil }
        return square(at: Int(point.y / cellSize) * 8 + Int(point.x / cellSize))
    }
}

/// Local analysis marks use canonical squares and never touch a position or move list.
public struct BoardAnnotations: Sendable {
    public enum Ink: String, CaseIterable, Sendable {
        case lilac, periwinkle, seafoam, rose, honey
        case green, blue, red, amber

        public static let defaultArrow = Ink.amber
    }

    public struct Mark: Equatable, Sendable {
        public let from: Int
        public let to: Int
        public let ink: Ink

        public func hasSamePath(as other: Mark) -> Bool {
            from == other.from && to == other.to
        }

        /// Knight arrows run two squares along the long leg, then one along the short leg.
        public var bend: Int? {
            let dx = abs(from % 8 - to % 8), dy = abs(from / 8 - to / 8)
            if dx == 2 && dy == 1 { return from / 8 * 8 + to % 8 }
            if dx == 1 && dy == 2 { return to / 8 * 8 + from % 8 }
            return nil
        }
    }

    public private(set) var marks: [Mark] = []
    public private(set) var preview: Mark?
    private var origin: (square: Int, arrow: Ink, highlight: Ink)?
    public var drawing: Bool { origin != nil }

    public init() {}

    public mutating func begin(at square: Int, ink: Ink = .defaultArrow, highlight: Ink = .red) {
        origin = (square, ink, highlight)
        drag(to: square)
    }

    public mutating func drag(to square: Int?) {
        guard let origin else { return }
        preview = square.map {
            Mark(from: origin.square, to: $0, ink: $0 == origin.square ? origin.highlight : origin.arrow)
        }
    }

    public mutating func finish(at square: Int?) {
        defer { cancel() }
        drag(to: square)
        guard let preview else { return }
        if let index = marks.firstIndex(where: { preview.hasSamePath(as: $0) }) {
            let previous = marks.remove(at: index)
            if previous == preview { return }
        }
        marks.append(preview)
    }

    public mutating func cancel() {
        origin = nil
        preview = nil
    }

    public mutating func clear() {
        cancel()
        marks.removeAll()
    }
}
