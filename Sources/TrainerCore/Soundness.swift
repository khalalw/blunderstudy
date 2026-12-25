import Foundation

/// Only the first move. Never used to decide exercise success or change a card.
struct Soundness: Codable, Equatable, Sendable {
    enum Source: String, Codable, Sendable {
        case matched, saved, table, forced, uncertain, estimatedLoss, exactLoss
    }
    let version: Int
    let source: Source
    let grade: Assessment.Grade?

    init(_ source: Source, _ grade: Assessment.Grade? = nil) {
        version = 1
        self.source = source
        self.grade = grade
    }

    static func exact(_ before: LabOutcome, _ after: LabOutcome) -> Self {
        guard before != .loss else { return Self(.exactLoss) }
        return Self(.table, after.preserves(before) ? .sound : .miss)
    }

    static func compare(_ early: Comparison, _ late: Comparison) -> Self {
        let best = [early.best, late.best], played = [early.played, late.played]
        guard early.best.root == late.best.root, early.played.root == late.played.root,
              early.best.agrees(with: late.best), early.played.agrees(with: late.played) else {
            return Self(.uncertain)
        }
        if LabEstimate.consensus(best) == .loss { return Self(.estimatedLoss) }
        guard !best.contains(where: { $0.estimate == .loss }) else { return Self(.uncertain) }
        if LabEstimate.consensus(best) == .win && LabEstimate.consensus(played) == .win {
            return Self(.matched, .sound)
        }
        func outcome(_ c: Comparison) -> Comparison.Outcome {
            Comparison(best: c.best, played: c.played, practiceTolerance: true).outcome
        }
        guard outcome(early) == outcome(late) else { return Self(.uncertain) }
        switch outcome(late) {
        case .close, .findsMate:
            return played.contains(where: { $0.estimate == .loss }) ? Self(.uncertain) : Self(.matched, .sound)
        case .allowsMate, .loss: return Self(.matched, .miss)
        case .unclear: return Self(.uncertain)
        }
    }

    var summary: String {
        switch source {
        case .estimatedLoss: return "First move ungraded · likely lost already"
        case .exactLoss: return "First move ungraded · tablebase loss already"
        case .uncertain: return "First move ungraded · inconclusive checks"
        case .forced: return "First move ungraded · forced"
        case .matched, .saved, .table:
            let method = source == .table ? "local tables" : source == .saved ? "saved checks" : "engine estimate"
            return "First move · " + (grade == .sound ? "sound" : "unsound") + " · " + method
        }
    }
}

extension LabDecision {
    var soundness: Soundness? {
        if exact, let before, let after { return .exact(before, after) }
        guard let estimate, estimate.best.count == 2, estimate.played.count == 2 else { return nil }
        func comparison(_ i: Int) -> Comparison {
            Comparison(best: estimate.best[i], played: estimate.played[i], practiceTolerance: true)
        }
        return .compare(comparison(0), comparison(1))
    }
}

extension Practice {
    // Deferred work may finish after a different board is already on screen.
    mutating func attachSoundness(_ result: Assessment, answer: UUID, board: Position) {
        guard let i = measurements?.records.lastIndex(where: { $0.answer == answer }),
              let row = measurements?.records[i], row.soundness == nil,
              row.move != nil, row.move == result.playedLine.first, row.board == board.practiceKey else { return }
        if board.legalMoves.count == 1 {
            measurements?.records[i].soundness = Soundness(.forced)
        } else if !board.needsTables || result.firstMove?.source == .table || result.firstMove?.source == .exactLoss {
            measurements?.records[i].soundness = result.firstMove
        }
    }

    mutating func captureRoot(_ i: Int, decision: Decision, analyses: [String: GameAnalysis]) {
        guard let row = measurements?.records[i], let move = row.move else { return }
        if decision.position.legalMoves.count == 1 {
            measurements?.records[i].soundness = Soundness(.forced)
            return
        }
        let item = decision.exercise
        let pair = active?.pairs?[item]?.line(for: item)
        var check = pair?.proof
        if case let .game(id, ply) = item, pair == nil {
            let job = analyses[id]
            if let ending = job?.ending(at: ply), let before = ending.before,
               let best = decision.savedReview(in: analyses)?.best, move == best, let after = ending.best {
                measurements?.records[i].soundness = .exact(before.labOutcome, after.labOutcome.opposite)
                return
            }
            if active?.puzzleSet != nil { check = job?.puzzleChecks?[ply] }
        }
        guard let first = pair?.moves.first ?? active?.run?.line.first ?? answer?.puzzle?.run.line.first,
              first == move else { return }
        if case .unique(let steps) = check, let step = steps.first {
            switch step {
            case .engine: measurements?.records[i].soundness = Soundness(.saved, .sound)
            case .table: measurements?.records[i].soundness = Soundness(.table, .sound)
            case .forced: measurements?.records[i].soundness = Soundness(.forced)
            }
        } else if let candidate = decision.position.parse(first) {
            measurements?.records[i].soundness = pair?.alternatives?.match(candidate)?.firstMove
        }
    }
}

public extension Library {
    func firstMoveSummary(_ answer: UUID) -> String? {
        guard let row = practice.measurements?.records.last(where: { $0.answer == answer }),
              let result = row.soundness else { return nil }
        if case .exercise(let item) = row.origin {
            if practice.mixedDisputed(item) || practice.pairDisputed(item) { return nil }
            if isDisputed(item) { return nil }
        }
        return result.summary
    }
}
