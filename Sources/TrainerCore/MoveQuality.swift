import Foundation

public extension Position {
    /// Check belongs to the current legal position, independent of orientation and engine state.
    var checkedKing: Int? {
        inCheck ? pieces.firstIndex(of: turn == .white ? "K" : "k") : nil
    }
}

public enum MoveQuality: String, Codable, Sendable {
    case brilliant = "Brilliant"
    case only = "Only good move"
    case great = "Great"
    case book = "Book"
    case best = "Best"
    case excellent = "Excellent"
    case good = "Good"
    case forced = "Forced"
    case inaccuracy = "Inaccuracy"
    case mistake = "Mistake"
    case missed = "Missed opportunity"
    case blunder = "Blunder"
}

/// Expected-score differences use the engine's 0...2000 half-point scale.
/// Save the smaller gap so a single outlier cannot trigger a distinction.
public struct MoveComparison: Codable, Equatable, Sendable {
    let gap: Int
    let floor: Int
    public let otherLine: [String]
    let sacrifice: Bool
    var reviewEdge: Double? = nil

    func valid(for assessment: Assessment, at position: Position) -> Bool {
        guard (0...2000).contains(gap), (0...2000).contains(floor),
              reviewEdge.map({ (0...100).contains($0) && !otherLine.isEmpty }) ?? true else { return false }
        if !assessment.stable {
            return assessment.grade == nil && assessment.best != assessment.playedLine.first &&
                (61...200).contains(gap) && !sacrifice && otherLine.isEmpty
        }
        guard let grade = assessment.grade else { return false }
        if grade == .miss { return !sacrifice && otherLine.isEmpty }
        guard assessment.best == assessment.playedLine.first, let witness = assessment.witness,
              let other = otherLine.first, other != assessment.best, position.replay(otherLine) != nil
        else { return false }
        return !sacrifice || (position.showsSacrifice(assessment.playedLine) && position.showsSacrifice(witness.played))
    }
}

public extension Assessment {
    var quality: MoveQuality? {
        if !stable && comparison != nil { return .inaccuracy }
        guard stable, let grade else { return nil }
        if grade == .miss {
            return (comparison?.gap ?? 0) >= 500 ? .blunder : .mistake
        }
        guard best == playedLine.first else { return .good }
        guard let comparison, witness != nil, comparison.floor >= 900 else { return .best }
        if comparison.sacrifice && comparison.floor >= 1200 && comparison.gap > 200 { return .brilliant }
        if comparison.gap > 200 { return .only }
        if comparison.gap >= 120 { return .great }
        return .best
    }

    // Reuse historical challenger evidence without invalidating reports or
    // rerunning the engine when both saved lines already show the investment.
    func quality(at board: Position) -> MoveQuality? {
        guard quality == .only, let comparison, comparison.floor >= 1200,
              let witness, board.showsSacrifice(playedLine), board.showsSacrifice(witness.played)
        else { return quality }
        return .brilliant
    }

    func qualityExplanation(at board: Position) -> String {
        let quality = quality(at: board)
        if grade == .sound, board.isMatingLine(playedLine), let steps = board.replay(playedLine) {
            if steps.count == 1 { return "\(steps[0].san) is checkmate." }
            let intro = quality == .brilliant ? "The sacrifice forces mate." : "Stockfish finds a forced mate."
            let start = steps.prefix(5).map(\.san).joined(separator: "  ")
            return intro + "  " + start + (steps.count > 5 ? " …" : "")
        }
        if grade == .miss, let mateOpportunity, let steps = board.replay(mateOpportunity), !steps.isEmpty {
            return "Stockfish found mate starting with \(steps[0].san). Choose Alternative to replay the line."
        }
        guard let comparison, let quality else { return detail }
        let points = Double(comparison.gap) / 20
        let gap = String(format: points.rounded() == points ? "%.0f" : "%.1f", points)
        let next = comparison.otherLine.first.flatMap { board.parse($0) }.map(board.san)
        let challenger = next ?? "the next choice"
        switch quality {
        case .brilliant:
            return "Both searches support the sacrifice. It scores at least \(gap) percentage points above \(challenger)."
        case .only, .great:
            return "\(challenger) loses at least \(gap) percentage points of expected score in both checks."
        case .inaccuracy:
            return "Both searches preferred another move by at least \(gap) percentage points. This small loss stays ungraded."
        case .blunder, .mistake:
            return "The better move gains at least \(gap) percentage points of expected score in both checks. " + detail
        default: return detail
        }
    }
}

public extension Game {
    func reviewExplanation(at index: Int, analysis: GameAnalysis) -> String? {
        reviewNote(at: index, analysis: analysis, inReport: false)?.text
    }

    /// Keep the existing tactical and exchange notes when the new explanation
    /// only describes a score change. A missing note also hides those details.
    func reviewNote(at index: Int, analysis: GameAnalysis, inReport: Bool) -> (text: String?, includeNotes: Bool)? {
        guard !Task.isCancelled, moves.indices.contains(index), analysis.gameID == (legacyKey ?? id),
              !analysis.disputed(index), !analysis.hasEnding(at: index),
              let result = analysis.reportMove(at: index)?.assessment, result.stable,
              result.exactReview != true, result.scores?.usable != false,
              result.reviewEvidence?.valid != false else { return nil }
        // The searches can agree on a miss while disagreeing about its severity.
        let mark = quality(at: index, analysis: analysis)
        if let mistake = mistakeExplanation(at: index, analysis: analysis, result: result, mark: mark) {
            return mistake
        }
        guard let mark else { return nil }
        if let threat = reviewThreat(at: index, analysis: analysis) { return (threat, true) }
        // Legacy detail addresses the player. Opponent moves appear in the report.
        guard !inReport, analysis.results[index] != nil else { return (nil, true) }
        if mark == .book { return ("This move follows a known opening line.", true) }
        if mark == .forced { return ("This was the only legal move.", true) }
        guard result.reviewEvidence != nil else {
            return (result.qualityExplanation(at: positions[index]), true)
        }
        switch mark {
        case .brilliant: return ("Both searches support a move that offers material.", true)
        case .great: return ("The next choice falls at least 15 win-chance points behind in both searches.", true)
        case .missed: return ("Both searches found a stronger way to take advantage of your opponent’s error.", true)
        default: return (result.detail, true)
        }
    }

    func quality(at index: Int, analysis: GameAnalysis?) -> MoveQuality? {
        guard moves.indices.contains(index) else { return nil }
        if positions[index].legalMoves.count == 1 { return .forced }
        guard let analysis, analysis.gameID == (legacyKey ?? id), !analysis.disputed(index) else { return nil }
        return reviewMark(at: index, analysis: analysis)
    }
}
