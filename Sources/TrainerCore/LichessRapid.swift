/// Board API seeks use a base in minutes and an increment in seconds.
/// Store both as whole seconds so even quarter-minute bases are exact.
public struct LichessRapid: Hashable, Sendable {
    public let baseSeconds: Int
    public let increment: Int

    public static let ten = LichessRapid(baseSeconds: 600, increment: 0)!
    public static let tenFive = LichessRapid(baseSeconds: 600, increment: 5)!
    public static let fifteen = LichessRapid(baseSeconds: 900, increment: 10)!

    // Every whole-minute base from 25 minutes up is already classical.
    public static let bases = [0, 15, 30, 45, 60, 90] + (2...24).map { $0 * 60 }

    public init?(baseSeconds: Int, increment: Int) {
        guard Self.bases.contains(baseSeconds), (0...180).contains(increment),
              (480..<1500).contains(baseSeconds + 40 * increment) else { return nil }
        self.baseSeconds = baseSeconds
        self.increment = increment
    }

    public static func choices(for baseSeconds: Int) -> [LichessRapid] {
        (0...180).compactMap { LichessRapid(baseSeconds: baseSeconds, increment: $0) }
    }

    public var label: String {
        let minutes = baseSeconds / 60
        let seconds = baseSeconds % 60
        return seconds == 0 ? "\(minutes)+\(increment)" : "\(minutes):\(seconds)+\(increment)"
    }
}
