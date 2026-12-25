import Foundation

/// Both estimates are for the mover at the same root. WDL half-points
/// are exact integers. Never reconstruct an evaluation from a move badge.
public struct MatchedScores: Codable, Equatable, Sendable {
    let earlyBest: Int
    let earlyPlayed: Int
    let best: Int
    let played: Int
    let agreed: Bool

    var valid: Bool {
        [earlyBest, earlyPlayed, best, played].allSatisfy { (0...2000).contains($0) }
    }

    var stableValues: Bool {
        valid && abs(earlyBest - best) <= 300 && abs(earlyPlayed - played) <= 300
    }

    var usable: Bool { agreed && stableValues }

    public var loss: Double { Double(max(0, min(earlyBest - earlyPlayed, best - played))) / 20 }
}

public struct GameReport: Sendable {
    /// One point per board including the start. Nil always breaks the graph.
    public let points: [Double?]
    public let turningPoints: [Int]
    public let missing: [Int]
    public let moves: [Int: ReviewedMove]
    private let gameID: String
    public var measured: Int { points.dropFirst().compactMap { $0 }.count }

    public init(item: LibraryGame, analysis: GameAnalysis?) {
        let game = item.game
        gameID = item.id
        var points = [Double?](repeating: nil, count: game.positions.count)
        var turns = [Int]()
        var pending = [Int]()
        var moves = [Int: ReviewedMove]()
        let job = analysis?.gameID == item.id ? analysis : nil
        for i in game.moves.indices {
            guard job?.disputed(i) != true else { continue }
            guard let review = job?.reportMove(at: i), let pair = review.assessment.scores else {
                pending.append(i)
                continue
            }
            guard pair.usable else { continue }
            moves[i] = review
            let mine = game.positions[i].turn == item.side
            if i == 0 { points[0] = Double(mine ? pair.best : 2000 - pair.best) / 20 }
            points[i + 1] = Double(mine ? pair.played : 2000 - pair.played) / 20
            if review.assessment.grade == .miss && pair.loss > 10 { turns.append(i) }
        }
        self.points = points
        turningPoints = turns
        missing = pending
        self.moves = moves
    }

    public func canPractice(_ index: Int, item: LibraryGame) -> Bool {
        guard item.id == gameID, item.game.moves.indices.contains(index),
              item.game.positions[index].turn == item.side, let result = moves[index]?.assessment,
              result.stable, result.grade != nil, result.witness != nil, item.game.positions[index].legalMoves.count > 1
        else { return false }
        return true
    }
}

/// Ephemeral graph overlay. No draft value can be a ReviewedMove or practice grade.
public struct ReportPreview: Sendable {
    public let points: [Double?]
    public let provisional: Set<Int>
    public let possibleTurns: [Int]

    public init(report: GameReport, draft: [Int: Double]) {
        var values = report.points
        var provisional = Set<Int>()
        for ply in report.missing {
            guard let score = draft[ply], (0...100).contains(score) else { continue }
            values[ply + 1] = score
            provisional.insert(ply + 1)
        }
        points = values
        self.provisional = provisional
        possibleTurns = provisional.sorted().compactMap { i in
            guard let before = values[i - 1], let after = values[i], abs(before - after) > 10 else { return nil }
            return i - 1
        }
    }
}
