/// The player in the game or exercise owns the perspective, even during replay.
public enum BoardPerspective: String, CaseIterable, Codable, Sendable {
    case white, black

    /// Display cells are row-major from the top left. Logical square zero is a1.
    public func square(at cell: Int) -> Int {
        precondition((0..<64).contains(cell))
        return cell ^ (self == .white ? 56 : 7)
    }

    public func cell(for square: Int) -> Int {
        // Both transforms are their own inverse.
        self.square(at: square)
    }

    public func label(at cell: Int) -> String {
        let index = square(at: cell)
        let file = UnicodeScalar(97 + index % 8)!
        return "\(file)\(index / 8 + 1)"
    }
}
