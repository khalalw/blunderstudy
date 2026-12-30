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

extension GameAnalysis {
    /// List rows need the same verdicts for both players, without building the graph.
    package func keyMomentCount(in item: LibraryGame) -> Int {
        guard gameID == item.id else { return 0 }
        return item.game.moves.indices.count { grade(at: $0) == .miss }
    }
}

public struct GameReport: Sendable {
    /// One point per board including the start. Nil always breaks the graph.
    public let points: [Double?]
    public let turningPoints: [Int]
    public let missing: [Int]
    public let moves: [Int: ReviewedMove]
    private let analysis: GameAnalysis?
    public var measured: Int { points.dropFirst().compactMap { $0 }.count }
    public var hasReview: Bool { !turningPoints.isEmpty || !moves.isEmpty }

    public init(item: LibraryGame, analysis: GameAnalysis?) {
        let game = item.game
        var points = [Double?](repeating: nil, count: game.positions.count)
        var turns = [Int]()
        var pending = [Int]()
        var moves = [Int: ReviewedMove]()
        let job = analysis?.gameID == item.id ? analysis : nil
        self.analysis = job
        for i in game.moves.indices {
            guard job?.disputed(i) != true else { continue }
            // Agreement on a mistake does not require an agreed graph score.
            if job?.grade(at: i) == .miss { turns.append(i) }
            guard let review = job?.reportMove(at: i), let pair = review.assessment.scores else {
                pending.append(i)
                continue
            }
            guard pair.usable else { continue }
            moves[i] = review
            let mine = game.positions[i].turn == item.side
            if i == 0 { points[0] = Double(mine ? pair.best : 2000 - pair.best) / 20 }
            points[i + 1] = Double(mine ? pair.played : 2000 - pair.played) / 20
        }
        self.points = points
        turningPoints = turns
        missing = pending
        self.moves = moves
    }

    public func canPractice(_ index: Int, item: LibraryGame) -> Bool {
        let decision = Decision(.game(item.id, index), library: [item])
        return decision?.reportRetry(in: analysis) != nil
    }

    /// Learn from mistakes applies the study filter. Retry blind can still open a single excluded move.
    public func mistakes(in item: LibraryGame) -> [Int] {
        guard let analysis else { return [] }
        let analyses = [item.id: analysis]
        return turningPoints.filter { ply in
            canPractice(ply, item: item) && Exercise.game(item.id, ply).eligibleForStudy(in: [item], analyses: analyses)
        }
    }
}

/// Ephemeral graph overlay. No draft value can be a ReviewedMove or practice grade.
public struct ReportPreview: Sendable {
    public let points: [Double?]
    public let provisional: Set<Int>
    public let possibleTurns: [Int]

    /// Draft keys index boards, including zero for the starting position.
    public init(report: GameReport, boardScores: [Int: Double]) {
        var values = report.points
        var provisional = Set<Int>()
        for ply in report.missing {
            let index = ply + 1
            guard let score = boardScores[index], (0...100).contains(score) else { continue }
            values[index] = score
            provisional.insert(index)
        }
        if report.missing.first == 0, let initial = boardScores[0], (0...100).contains(initial) {
            values[0] = initial
            provisional.insert(0)
        }
        points = values
        self.provisional = provisional
        possibleTurns = provisional.sorted().compactMap { i in
            guard i > 0, let before = values[i - 1], let after = values[i], abs(before - after) > 10 else { return nil }
            return i - 1
        }
    }
}

/// Draft swings affect search order only. Keep both sides of a possible
/// missed opportunity close together and never discard quieter moves.
enum DraftPass {
    static func boards(for moves: [Int]) -> [Int] {
        Set(moves.flatMap { [$0, $0 + 1] }).sorted()
    }

    static func order(_ moves: [Int], scores: [Int: Double]) -> [Int] {
        var weights = [Int: Double]()
        for ply in scores.keys {
            guard let before = scores[ply], let after = scores[ply + 1] else { continue }
            let swing = abs(before - after)
            weights[ply] = max(weights[ply, default: 0], swing)
            if swing > 10 {
                for neighbor in [ply - 1, ply + 1] {
                    weights[neighbor] = max(weights[neighbor, default: 0], min(10, swing / 2))
                }
            }
        }
        return moves.sorted {
            let a = weights[$0, default: 0], b = weights[$1, default: 0]
            return a == b ? $0 < $1 : a > b
        }
    }
}

/// Short-lived estimates cannot become evidence or survive an engine change.
struct BackgroundDraft: Sendable {
    let generation: UUID
    let session: UUID
    var scores = [Int: Double]()
    var unavailable = Set<Int>()

    func attempted(_ index: Int) -> Bool {
        scores[index] != nil || unavailable.contains(index)
    }
}
