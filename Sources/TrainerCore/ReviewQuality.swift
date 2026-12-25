import Foundation

/// A display value. The fill is the same bounded score curve used by review.
public struct WhiteEvaluation: Equatable, Sendable {
    public let label: String
    public let fraction: Double
}

// Adapted from Théophile Wallez's LichessNeo v0.2.537 review judge (MIT).
// Both scores are from the mover's perspective with the search rooted before the move.
struct ReviewEvaluation: Codable, Equatable, Sendable {
    let centipawns: Int?
    let mate: Int?

    init(_ line: SearchLine) {
        centipawns = line.centipawns
        mate = line.mate
    }

    var valid: Bool {
        if let centipawns { return mate == nil && (-100_000...100_000).contains(centipawns) }
        guard let mate else { return false }
        return mate != 0 && (-100_000...100_000).contains(mate)
    }

    // Published Win% formula from https://lichess.org/page/accuracy.
    // This population estimate is independent of the player's rating.
    private static func winPercent(_ cp: Int) -> Double {
        100 / (1 + exp(-0.00368208 * Double(cp)))
    }

    var humanWinPercent: Double? {
        guard valid, let centipawns else { return nil }
        return Self.winPercent(min(1000, max(-1000, centipawns)))
    }

    // Keep the existing display curve and mate endpoints for game reports.
    var chance: Double {
        if let mate { return mate > 0 ? 100 : 0 }
        return Self.winPercent(centipawns ?? 0)
    }

    /// UCI scores belong to the side at the search root, regardless of board orientation or PV length.
    func forWhite(mover: BoardPerspective, compact: Bool = false) -> WhiteEvaluation? {
        guard let label = formattedForWhite(mover: mover, compact: compact) else { return nil }
        return WhiteEvaluation(label: label, fraction: (mover == .white ? chance : 100 - chance) / 100)
    }

    private func formattedForWhite(mover: BoardPerspective, compact: Bool) -> String? {
        guard valid else { return nil }
        let sign = mover == .white ? 1 : -1
        if let mate {
            return (mate * sign > 0 ? "M" : "−M") + String(abs(mate))
        }
        guard let centipawns else { return nil }
        let cp = centipawns * sign
        if compact {
            let tenths = (Double(cp) / 10).rounded()
            return tenths == 0 ? "0.0" : String(format: "%+.1f", tenths / 10)
        }
        return cp == 0 ? "0.00" : String(format: "%+.2f", Double(cp) / 100)
    }
}

struct ReviewStanding: Codable, Equatable, Sendable {
    let best: ReviewEvaluation
    let played: ReviewEvaluation

    init(_ comparison: Comparison) {
        best = ReviewEvaluation(comparison.best)
        played = ReviewEvaluation(comparison.played)
    }

    var valid: Bool { best.valid && played.valid }
    var loss: Double { max(0, best.chance - played.chance) }

    var humanLoss: Double? {
        guard let top = best.humanWinPercent, let actual = played.humanWinPercent else { return nil }
        return max(0, top - actual)
    }

    static func lossClass(_ loss: Double) -> MoveQuality {
        if loss < 2 { return .excellent }
        if loss < 5 { return .good }
        if loss < 10 { return .inaccuracy }
        return loss < 20 ? .mistake : .blunder
    }

    private var soonerMate: MoveQuality? {
        guard let mate = played.mate, (-5 ... -1).contains(mate) else { return nil }
        if let before = best.mate {
            guard before < 0, mate - before >= 3 else { return nil }
        } else {
            guard let cp = best.centipawns, cp < -1000 else { return nil }
        }
        return mate >= -2 ? .inaccuracy : .good
    }

    private var mateClass: MoveQuality? {
        if let cp = best.centipawns, let mate = played.mate, mate < 0 {
            if cp >= -700 { return .blunder }
            if cp >= -1000 { return .mistake }
        }
        if let mate = best.mate, (1...5).contains(mate) {
            // Both mate distances include the move at the common search root.
            guard let after = played.mate, after > 0 else {
                return played.mate == nil ? .inaccuracy : nil
            }
            let extra = after - mate
            if extra > 0 { return extra <= 2 ? .excellent : extra <= 5 ? .good : .inaccuracy }
        }
        return soonerMate
    }

    func classify(top: Bool, edge: Double?, offer: Bool, recapture: Bool, punishing: Bool) -> MoveQuality {
        if top || loss < 0.5 {
            if played.chance >= 50, best.chance < 95, loss < 2, offer { return .brilliant }
            if let edge, edge >= 15, best.chance < 97, played.chance > 25, !recapture { return .great }
            if top { return .best }
        }
        let result = Self.lossClass(loss)
        let order: [MoveQuality] = [.excellent, .good, .inaccuracy, .mistake, .blunder]
        if let mate = mateClass, let normal = order.firstIndex(of: result),
           let special = order.firstIndex(of: mate), special > normal {
            if mate == .blunder || special < 3 { return mate }
            return punishing && best.chance >= 60 ? .missed : mate
        }
        if (result == .mistake || result == .blunder), punishing, best.chance >= 60,
           mateClass != .blunder { return .missed }
        return result
    }
}

struct ReviewEvidence: Codable, Equatable, Sendable {
    let early: ReviewStanding
    let late: ReviewStanding
    let playedWasBest: Bool

    var valid: Bool { early.valid && late.valid }
    var loss: Double { min(early.loss, late.loss) }

    var clearlyWinning: Bool {
        guard let first = early.played.humanWinPercent, let second = late.played.humanWinPercent else { return false }
        return min(first, second) >= 75
    }

    /// Both searches start before the move. Split verdicts stay ungraded.
    var centipawnGrade: Assessment.Grade? {
        guard let first = early.humanLoss, let second = late.humanLoss else { return nil }
        if clearlyWinning { return .sound }
        guard (first > 10) == (second > 10) else { return nil }
        return first > 10 ? .miss : .sound
    }
}

extension Assessment {
    // The confirmation checks also protect the historical analysis and its detectors.
    var requiresMissConfirmation: Bool { grade == .miss || trainingGrade == .miss }

    var hasTrainingScores: Bool { exactReview != true && reviewEvidence != nil && scores != nil }

    /// Derive a practice verdict without rewriting the completed game's analysis.
    var trainingGrade: Grade? {
        guard hasTrainingScores else { return stable ? grade : nil }
        return humanMistake.map { $0 ? .miss : .sound }
    }

    var humanMistake: Bool? {
        // scores.agreed also encodes the old verdict. Keep its score stability
        // check, then require agreement on the new threshold independently.
        guard exactReview != true, scores?.stableValues == true,
              let pair = reviewEvidence, pair.valid,
              pair.early.best.mate?.signum() == pair.late.best.mate?.signum(),
              pair.early.played.mate?.signum() == pair.late.played.mate?.signum() else { return nil }
        if pair.early.best.mate != nil || pair.early.played.mate != nil {
            // A mate score has no centipawn equivalent. Preserve the original mate ruling.
            return stable ? grade.map { $0 == .miss } : nil
        }
        return pair.centipawnGrade.map { $0 == .miss }
    }
}

extension Game {
    private struct Label {
        let quality: MoveQuality
        let loss: Double?

        var error: Bool { [.inaccuracy, .mistake, .blunder, .missed].contains(quality) }
        var punishable: Bool { error && (loss ?? 0) >= 10 }
    }

    func reviewMark(at index: Int, analysis: GameAnalysis) -> MoveQuality? {
        // Only the three preceding plies are needed to identify a missed punishment.
        let start = max(0, index - 3)
        var recent: [Label?] = []
        for ply in start...index {
            guard !analysis.disputed(ply) else { recent.append(nil); continue }
            if positions[ply].legalMoves.count == 1 {
                recent.append(Label(quality: .forced, loss: 0))
                continue
            }
            if isBookMove(ply) {
                recent.append(Label(quality: .book, loss: 0))
                continue
            }
            guard let assessment = analysis.reportMove(at: ply)?.assessment else {
                recent.append(nil)
                continue
            }
            guard let evidence = assessment.reviewEvidence else {
                recent.append(assessment.quality(at: positions[ply]).map { Label(quality: $0, loss: nil) })
                continue
            }
            guard evidence.valid, assessment.scores?.usable == true else {
                recent.append(nil)
                continue
            }
            let previous = recent.last ?? nil
            let continued = recent.count == 3 && recent[0]?.punishable == true &&
                recent[1]?.error == false && (previous?.loss ?? 100) < 5 && previous?.error == false
            let punishment = previous?.punishable == true || continued
            let recapture = ply > 0 && moves[ply - 1].to == moves[ply].to &&
                san[ply - 1].contains("x") && san[ply].contains("x")
            let needsOffer = [evidence.early, evidence.late].allSatisfy {
                $0.played.chance >= 50 && $0.best.chance < 95 && $0.loss < (evidence.playedWasBest ? 2 : 0.5)
            }
            let offer = needsOffer && offersMaterial(at: ply)
            let edge = assessment.comparison?.reviewEdge
            let early = evidence.early.classify(top: evidence.playedWasBest, edge: edge, offer: offer,
                                               recapture: recapture, punishing: punishment)
            let late = evidence.late.classify(top: evidence.playedWasBest, edge: edge, offer: offer,
                                             recapture: recapture, punishing: punishment)
            recent.append(early == late ? Label(quality: late, loss: evidence.loss) : nil)
        }
        return (recent.last ?? nil)?.quality
    }

    private func offersMaterial(at ply: Int) -> Bool {
        let board = positions[ply]
        let after = positions[ply + 1]
        let move = moves[ply]
        let side = board.turn
        let opponent = after.turn
        let taken = san[ply].contains("x") ? max(1, value(board.pieces[move.to])) : 0

        func hanging(_ target: Int, on position: Position) -> Bool {
            let captures = position.turn == opponent
                ? position.legalMoves.filter { $0.to == target }
                : position.legalThreats(to: target)
            guard !captures.isEmpty else { return false }
            return !position.attacked(target, by: side) || captures.contains {
                let attacker = position.pieces[$0.from]
                return attacker.lowercased() != "k" && value(attacker) < value(position.pieces[target])
            }
        }

        let moved = value(board.pieces[move.from])
        if moved >= 3, moved > taken, hanging(move.to, on: after) { return true }
        guard !board.inCheck else { return false }
        let rescued = hanging(move.from, on: board) ? moved : 0
        return after.pieces.indices.contains { square in
            let piece = after.pieces[square]
            guard square != move.to, piece.isUppercase == (side == .white),
                  value(piece) >= 3, value(piece) > max(taken, rescued), hanging(square, on: after)
            else { return false }
            if !hanging(square, on: board) { return true }
            guard ply > 0, board.legalThreats(to: square).contains(where: { $0.from == moves[ply - 1].to })
            else { return false }
            return board.legalMoves.contains { escape in
                escape.from == square && board.pieces[escape.to] == " " &&
                    !hanging(escape.to, on: board.playing(escape))
            }
        }
    }

    private func value(_ piece: Character) -> Int {
        switch piece.lowercased() {
        case "p": 1
        case "b", "n": 3
        case "r": 5
        case "q": 9
        default: 0
        }
    }

    private func isBookMove(_ ply: Int) -> Bool {
        guard ply < Self.longestBookLine, positions.first == Position() else { return false }
        return Self.bookPrefixes.contains(san.prefix(ply + 1).joined(separator: " "))
    }
}


// Opening lines from lichess-org/chess-openings (CC0), selected by LichessNeo.
private extension Game {
    static let bookLines = """
    Nf3 d5 c4
    Nf3 d5 g3
    c4
    d4 Nf6 Bg5
    d4 Nf6 c4 c5 d5 b5
    d4 Nf6 c4 e6 Nc3 Bb4
    d4 Nf6 c4 e6 Nf3 b6
    d4 Nf6 c4 e6 g3
    d4 Nf6 c4 g6 Nc3 Bg7 e4 d6
    d4 Nf6 c4 g6 Nc3 d5
    d4 d5 Nf3 Nf6 Bf4
    d4 d5 c4
    d4 d5 c4 c6
    d4 d5 c4 dxc4
    d4 d5 c4 e6
    d4 f5
    e4 Nf6
    e4 c5
    e4 c5 Nf3 Nc6 d4 cxd4 Nxd4 g6
    e4 c5 Nf3 d6 d4 cxd4 Nxd4 Nf6 Nc3 a6
    e4 c5 Nf3 d6 d4 cxd4 Nxd4 Nf6 Nc3 g6
    e4 c5 c3
    e4 c5 d4 cxd4 c3
    e4 c6
    e4 d5
    e4 d6
    e4 e5 Nc3
    e4 e5 Nf3 Nc6 Bb5
    e4 e5 Nf3 Nc6 Bb5 Nf6
    e4 e5 Nf3 Nc6 Bc4
    e4 e5 Nf3 Nc6 Bc4 Bc5 b4
    e4 e5 Nf3 Nc6 Bc4 Nf6
    e4 e5 Nf3 Nc6 d4
    e4 e5 Nf3 Nf6
    e4 e5 Nf3 d6
    e4 e5 d4 exd4 c3
    e4 e5 f4
    e4 e6
    e4 g6
    f4
    """.split(separator: "\n")

    static let longestBookLine = bookLines.map { $0.split(separator: " ").count }.max() ?? 0
    static let bookPrefixes: Set<String> = Set(bookLines.flatMap { line in
        let moves = line.split(separator: " ")
        return (1...moves.count).map { moves.prefix($0).joined(separator: " ") }
    })
}

public extension Assessment {
    /// Deeper matched search for the played move, displayed from White's side.
    func replayEvaluation(mover: BoardPerspective) -> String? {
        replayScore(mover: mover)?.label
    }

    func replayScore(mover: BoardPerspective) -> WhiteEvaluation? {
        guard let evidence = reviewEvidence, evidence.valid, scores?.usable == true else { return nil }
        guard evidence.early.played.mate?.signum() == evidence.late.played.mate?.signum() else { return nil }
        return evidence.late.played.forWhite(mover: mover, compact: true)
    }
}
