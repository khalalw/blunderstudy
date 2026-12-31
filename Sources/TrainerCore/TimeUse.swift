import Foundation

/// All clock arithmetic uses centiseconds. Elapsed clock charge includes any server
/// adjustments. It cannot establish how long the player thought.
public struct ClockReading: Sendable, Identifiable {
    public let id: Int
    public let before: Int?
    public let charged: Int?
    public let forced: Bool
    public let earlyWithTime: Bool

    public static func format(_ value: Int) -> String {
        let seconds = max(0, value) / 100
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    public static func duration(_ value: Int) -> String {
        if value == 0 { return "0 s" }
        if value < 10 { return "<0.1 s" }
        return String(format: "%.1f s", Double(value) / 100)
    }
}

public struct TimeUse: Sendable {
    public let readings: [ClockReading]
    public var discretionary: [ClockReading] { readings.filter { !$0.forced } }
    public var measured: [ClockReading] { discretionary.filter { $0.charged != nil } }
    public var longest: Int { measured.compactMap(\.charged).max() ?? 0 }

    public init(_ item: LibraryGame) {
        self.init(item, includeForced: false)
    }

    // Reports measure discretionary decisions. A sparring opponent also needs
    // samples for positions where there is only one legal reply.
    init(_ item: LibraryGame, includeForced: Bool) {
        let game = item.game
        let control = Self.control(game)
        let clocks = game.replayClocks
        var prior: Int?
        var maximum = control?.base ?? 0
        var samples = [ClockReading]()
        for ply in item.playerPlies {
            let forced = game.positions[ply].legalMoves.count <= 1
            let before = prior
            prior = nil
            var charge: Int?
            var early = false
            if let control {
                early = ply < 20 && (before ?? 0) * 4 >= control.base * 3
                // A gap breaks the charge calculation but the last valid clock
                // still limits how much time the player could have gained.
                maximum += control.increment
                if let time = clocks[ply].flatMap(Self.parse), time > 0, time >= control.increment, time <= maximum {
                    maximum = time
                    prior = time
                    // First moves can be free. Some providers omit the last increment.
                    if let before, includeForced || !forced, control.increment == 0 || ply + 1 < game.moves.count {
                        charge = before + control.increment - time
                    }
                }
            }
            samples.append(ClockReading(id: ply, before: before, charged: charge,
                                        forced: forced, earlyWithTime: early))
        }
        readings = samples
    }

    static func control(_ game: Game) -> (base: Int, increment: Int)? {
        guard game.positions.first == Position(), let control = controlSeconds(game),
              !game.tags.keys.contains(where: {
                  let key = $0.lowercased()
                  return key.contains("delay") || key.contains("berserk") || key.contains("odds")
              }) else { return nil }
        return (control.base * 100, control.increment * 100)
    }

    static func controlSeconds(_ game: Game) -> (base: Int, increment: Int)? {
        guard let raw = game.tags["TimeControl"] else { return nil }
        return controlSeconds(raw)
    }

    static func controlSeconds(_ raw: String) -> (base: Int, increment: Int)? {
        let parts = raw.split(separator: "+", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let base = number(parts[0]), (1...86400).contains(base),
              let increment = parts.count == 2 ? number(parts[1]) : 0, increment <= 3600 else { return nil }
        return (base, increment)
    }

    private static func number(_ part: Substring) -> Int? {
        guard part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(part)
    }

    static func parse(_ value: String) -> Int? {
        let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count) else { return nil }
        let fields = pieces[0].split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 3, let hours = number(fields[0]), hours <= 24,
              fields[1].count == 2, let minutes = number(fields[1]), minutes < 60,
              fields[2].count == 2, let seconds = number(fields[2]), seconds < 60 else { return nil }
        var total = ((hours * 60 + minutes) * 60 + seconds) * 100
        if pieces.count == 2 {
            guard (1...2).contains(pieces[1].count), let fraction = number(pieces[1]) else { return nil }
            total += fraction * (pieces[1].count == 1 ? 10 : 1)
        }
        return total
    }
}
