import Foundation

/// One player's decisions at one site, time control and rated status.
/// A decision can belong to several themes but is counted once in the pool.
struct FocusPool {
    struct Theme {
        var chances = 0
        var mistakes = 0
        var misses = 0
        var missGames = Set<Int>()
        var loss = 0.0
    }

    var decisions = 0
    var mistakes = 0
    var themes = [ExampleSkill: Theme]()

    mutating func record(game: Int, mistake: Bool, loss: Double, opportunities: [ExampleSkill: Bool]) {
        decisions += 1
        if mistake { mistakes += 1 }
        for (skill, missed) in opportunities {
            themes[skill, default: Theme()].chances += 1
            // A move can save the attacked piece but still be a mistake.
            // Exclude that whole decision from the baseline for defense.
            if mistake { themes[skill]?.mistakes += 1 }
            if missed {
                themes[skill]?.misses += 1
                themes[skill]?.missGames.insert(game)
                themes[skill]?.loss += loss
            }
        }
    }
}

/// Compare the theme with other decisions within each pool. Conditional on
/// the number of misses, the null count follows a hypergeometric distribution.
/// This accounts for uncertainty even when the other moves have no misses.
struct WeaknessComparison {
    static let minimumChances = 10
    let theme: FocusPool.Theme
    let other: Int
    let otherMisses: Int

    init?(_ skill: ExampleSkill, in pool: FocusPool) {
        guard let theme = pool.themes[skill] else { return nil }
        self.init(theme: theme, other: pool.decisions - theme.chances, otherMisses: pool.mistakes - theme.mistakes)
    }

    init?(theme: FocusPool.Theme, other: Int, otherMisses: Int) {
        guard other > 0 else { return nil }
        self.theme = theme
        self.other = other
        self.otherMisses = otherMisses
    }

    var expected: Double { Double(theme.chances) * Double(otherMisses) / Double(other) }

    static func aboveAverage(_ pools: [Self]) -> Bool {
        let observed = pools.reduce(0) { $0 + $1.theme.misses }
        return Double(observed) > pools.reduce(0.0) { $0 + $1.expected }
    }

    /// Holm's step-down test limits false alarms across all testable themes.
    /// Keep themes with no misses in the family, even though they cannot pass.
    static func passingHolm<Theme: Hashable>(_ probabilities: [Theme: Double]) -> Set<Theme> {
        var passed = Set<Theme>()
        for (theme, probability) in probabilities.sorted(by: { $0.value < $1.value }) {
            guard probability < 0.05 / Double(probabilities.count - passed.count) else { break }
            passed.insert(theme)
        }
        return passed
    }

    private func distribution() -> [Double] {
        func logChoose(_ n: Int, _ k: Int) -> Double {
            lgamma(Double(n + 1)) - lgamma(Double(k + 1)) - lgamma(Double(n - k + 1))
        }
        let misses = otherMisses + theme.misses
        let denominator = logChoose(theme.chances + other, misses)
        var probabilities = Array(repeating: 0.0, count: min(theme.chances, misses) + 1)
        for k in max(0, misses - other)..<probabilities.count {
            probabilities[k] = exp(logChoose(theme.chances, k) + logChoose(other, misses - k) - denominator)
        }
        return probabilities
    }

    /// Convolve independent pool counts. The last bucket accumulates the
    /// entire upper tail directly, avoiding subtraction of near-equal numbers.
    static func probability(_ pools: [Self], atLeast observed: Int) -> Double {
        var sums = [1.0]
        for pool in pools {
            let mass = pool.distribution()
            var next = Array(repeating: 0.0, count: min(observed + 1, sums.count + mass.count - 1))
            for (i, left) in sums.enumerated() where left > 0 {
                for (j, right) in mass.enumerated() {
                    next[min(i + j, observed)] += left * right
                }
            }
            sums = next
        }
        return sums[observed]
    }
}
