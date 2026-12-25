import Foundation

/// Private matchmaking estimate on the CSV scale. Neither a rapid rating nor
/// a synchronized Lichess account rating. Puzzle grades are never changed.
struct PuzzleDifficulty {
    private(set) var estimate = 1500.0
    private(set) var graded = 0

    mutating func record(rating: Int, solved: Bool) {
        let expectation = 1 / (1 + pow(10, (Double(rating) - estimate) / 400))
        estimate += (graded < 10 ? 80 : 40) * ((solved ? 1 : 0) - expectation)
        graded += 1
    }

    /// Aim near a 65% success probability, with room for variety.
    func band(within bounds: ClosedRange<Int>) -> ClosedRange<Int> {
        let target = min(bounds.upperBound, max(bounds.lowerBound, Int(estimate.rounded()) - 100))
        return max(bounds.lowerBound, target - 100)...min(bounds.upperBound, target + 100)
    }
}
