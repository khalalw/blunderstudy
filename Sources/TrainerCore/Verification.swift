import Foundation

public extension TransferPeriod {
    var sensitivity: ClosedRange<Double>? {
        guard !rows.isEmpty else { return nil }
        return Double(saves) / Double(rows.count)...Double(saves + uncertain) / Double(rows.count)
    }
}

struct GameCluster {
    let saves: Int
    let n: Int
}

/// Unadjusted descriptive difference, percentage points. Each draw selects
/// whole games, preserving dependence between decisions in the same game.
public struct TransferInterval: Sendable {
    public let lower, upper: Double
    public static let seed: UInt64 = 0x5350415245
    private struct Generator: RandomNumberGenerator {
        var state = TransferInterval.seed
        mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var x = state
            x = (x ^ (x >> 30)) &* 0xbf58476d1ce4e5b9
            x = (x ^ (x >> 27)) &* 0x94d049bb133111eb
            return x ^ (x >> 31)
        }
    }

    init?(before: TransferPeriod, later: TransferPeriod) {
        guard before.enough, later.enough else { return nil }
        func clusters(_ period: TransferPeriod) -> [GameCluster] {
            let groups = Dictionary(grouping: period.rows.filter { $0.review.resolved }, by: { $0.item.id })
            return groups.keys.sorted().compactMap { id in
                guard let rows = groups[id] else { return nil }
                return GameCluster(saves: rows.filter { $0.review.outcome == .protected }.count, n: rows.count)
            }
        }
        self.init(clusters(before), clusters(later))
    }

    init?(_ a: [GameCluster], _ b: [GameCluster]) {
        guard [a,b].allSatisfy({ values in
            values.count >= 20 && values.reduce(0) { $0 + $1.n } >= 30 &&
            values.contains { $0.saves > 0 } && values.contains { $0.saves < $0.n }
        }) else { return nil }
        var rng = Generator()
        func sample(_ period: [GameCluster]) -> Double {
            var saves = 0, n = 0
            for _ in period {
                let row = period[Int.random(in: period.indices, using: &rng)]
                saves += row.saves
                n += row.n
            }
            return 100 * Double(saves) / Double(n)
        }
        var deltas = [Double]()
        for _ in 0..<2000 {
            guard !Task.isCancelled else { return nil }
            deltas.append(sample(b) - sample(a))
        }
        deltas.sort()
        lower = deltas[49]
        upper = deltas[1949]
        guard lower < upper else { return nil }
    }
}

/// A concrete local comparison of conversion margins. A count of moves
/// cannot establish practical difficulty or predict this player's accuracy.
public struct ConversionMargin: Sendable {
    public let move: String
    public let replies: Int
    public let minimumSaves: Int
    public let maximumSaves: Int
}

public extension EndgameTables {
    func margins(_ decision: Decision, played: String, alternative: String) throws -> [ConversionMargin] {
        guard played != alternative, decision.position.smallEnding else { return [] }
        let line = try decision.replayLine()
        let root = try choices(line)
        guard root.before == .win else { return [] }
        var margins = [ConversionMargin]()
        for uci in [played, alternative] {
            guard let move = line.board.parse(uci), root.results[move] == .win else { return [] }
            var child = line
            child.append(move)
            let replies = child.board.legalMoves
            var counts = [Int]()
            for reply in replies {
                try Task.checkCancellation()
                var turn = child
                turn.append(reply)
                guard turn.ended == nil, !turn.claimable else { return [] }
                let options = try choices(turn)
                guard options.before == .win else { return [] }
                counts.append(options.results.values.filter { $0 == .win }.count)
            }
            guard let lo = counts.min(), let hi = counts.max(), lo > 0 else { return [] }
            margins.append(ConversionMargin(move: line.board.san(move), replies: replies.count,
                                            minimumSaves: lo, maximumSaves: hi))
        }
        return margins
    }
}
