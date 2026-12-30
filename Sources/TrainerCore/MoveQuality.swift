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

    var positiveComment: Bool {
        switch self {
        case .best, .excellent, .brilliant, .only, .great: true
        default: false
        }
    }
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
              let other = otherLine.first, other != assessment.best, position.hasLegalLine(otherLine)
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

public extension ReviewedMove {
    /// Keep engine settings and score units out of the commentary.
    var reviewDetails: String {
        var details = [engine, checked.formatted(date: .abbreviated, time: .omitted)]
        if let budgets = assessment.comparisonBudgets {
            details.append(budgets.map { $0.formatted() }.joined(separator: " / ") + " nodes")
        }
        if let pair = assessment.reviewEvidence, pair.valid {
            details.append("Win-chance loss \(pair.loss.formatted(.number.precision(.fractionLength(0...2)))) points")
        }
        if let scores = assessment.scores, scores.usable {
            details.append("Expected score loss \(scores.loss.formatted()) percentage points")
        }
        if let edge = assessment.comparison?.reviewEdge {
            details.append("Lead over the next move \(edge.formatted(.number.precision(.fractionLength(0...2)))) win-chance points")
        }
        return details.joined(separator: " · ")
    }
}

public extension Game {
    func reviewExplanation(at index: Int, analysis: GameAnalysis?) -> String? {
        reviewNote(at: index, analysis: analysis, inReport: false)?.text
    }

    /// The move list and report describe the same ply, even when the report
    /// has no graph point or the game has never been checked.
    func reviewNote(at index: Int, analysis: GameAnalysis?, inReport: Bool,
                    refuted: Set<Move> = []) -> ReviewNote? {
        guard !Task.isCancelled, moves.indices.contains(index),
              analysis == nil || analysis?.gameID == (legacyKey ?? id),
              analysis?.disputed(index) != true else { return nil }
        let result = analysis?.reportMove(at: index)?.assessment
        let mark = quality(at: index, analysis: analysis)
        let step = MoveComment(before: positions[index], move: moves[index], after: positions[index + 1],
                               positiveOnly: mark?.positiveComment == true)
        if analysis?.hasEnding(at: index) == true || result?.exactReview == true ||
            analysis?.mixed?[index]?.qualified?.exact == true {
            return step.exactObservation.map { ReviewNote(step.captureLead($0)) }
        }
        let mine = analysis?.results[index] != nil
        let mistake = analysis?.grade(at: index) == .miss
        if mistake, mark != .forced, let result, let analysis,
           let note = mistakeExplanation(at: index, result: result, mine: mine, inReport: inReport, analysis: analysis) {
            return ReviewNote(step.captureLead(note.text), score: note.score, exchangeLesson: note.exchangeLesson)
        }
        let evidence = ReviewAction(game: self, index: index, result: result)
        let action = evidence.text(refuted: refuted, mark: mark)
        if mark == .only, !san[index].hasSuffix("#"), refuted.isEmpty, !action.contains(". "),
           let comparison = evidence.challenger { return ReviewNote(step.captureLead(comparison)) }
        guard !Task.isCancelled else { return nil }
        if san[index].hasSuffix("#") { return ReviewNote(action) }
        if !mistake, let result, analysis?.mixed?[index]?.qualified?.exact != true,
           let comment = betterMoveComment(at: index, mark: mark, result: result, mine: mine) {
            let observation = action.prefix { $0 != "." }
            return ReviewNote(action == Self.quietMove ? comment : "\(observation). \(comment)")
        }
        if action.contains(". ") { return ReviewNote(action) }
        let quality: String?
        switch mark {
        case .forced: quality = "\(san[index]) was the only legal move."
        case .inaccuracy:
            if let result, result.hasTrainingScores, let better = positions[index].parse(result.best), better != moves[index] {
                quality = "\(positions[index].san(better)) was slightly better."
            } else {
                quality = nil
            }
        case nil, .mistake, .blunder, .missed: quality = result?.reviewBalance(mine: mine)
        default: quality = action == Self.quietMove ? result?.reviewBalance(mine: mine) : nil
        }
        // Named positions are sparse. An unlisted board between two
        // matches is a gap in the index, not the end of the opening.
        if (quality == nil || (action == Self.quietMove && mark != .inaccuracy && mark != .forced)),
           mark != .book, openingName != nil, positions.first == Position(),
           OpeningNames.byPosition[positions[index].referenceKey] != nil,
           !positions[(index + 1)...].contains(where: { OpeningNames.byPosition[$0.referenceKey] != nil }) {
            let exit = "This leaves the openings the app knows."
            if action == Self.quietMove { return ReviewNote([exit, quality].compactMap { $0 }.joined(separator: " ")) }
            return ReviewNote("\(action) \(exit)")
        }
        return ReviewNote([action, quality].compactMap { $0 }.joined(separator: " "))
    }

    private func betterMoveComment(at index: Int, mark: MoveQuality?, result: Assessment, mine: Bool) -> String? {
        let stillWinning: Bool
        switch mark {
        case .mistake, .blunder, .missed:
            stillWinning = result.reviewEvidence?.clearlyWinning == true
        case .good, nil:
            // The displayed win-chance loss is the smaller drop across the two searches.
            guard let pair = result.reviewEvidence, pair.valid, pair.loss >= 5 else { return nil }
            stillWinning = false
        default: return nil
        }
        guard let history = try? LabLine(start: positions[0], moves: Array(moves.prefix(index))),
              !history.claimable, history.intendedClaims.isEmpty else { return nil }
        let board = positions[index]
        guard let better = board.parse(result.best), better != moves[index] else { return nil }
        let alternative = "\(board.san(better)) was better"
        return stillWinning ? "\(alternative), but \(mine ? "you’re" : "they’re") still winning." : "\(alternative)."
    }

    func quality(at index: Int, analysis: GameAnalysis?) -> MoveQuality? {
        guard moves.indices.contains(index) else { return nil }
        if positions[index].legalMoves.count == 1 { return .forced }
        guard let analysis, analysis.gameID == (legacyKey ?? id), !analysis.disputed(index) else { return nil }
        return reviewMark(at: index, analysis: analysis)
    }
}
