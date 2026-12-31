import Foundation

/// An append-only observation tied to one historical Stockfish review. The
/// root and each continuation stand on their own, including entry by capture.
struct EndingReview: Codable, Sendable, Equatable {
    static let version = 1
    let rules: Int
    let catalog: String
    let reviewed: Date
    let checked: Date
    let before: EndgameOutcome?
    let best: EndgameOutcome?
    let played: EndgameOutcome?

    func applies(to move: ReviewedMove) -> Bool {
        catalog == EndgameTables.catalog && rules == Self.version && reviewed == move.checked
    }

    func description(turn: BoardPerspective, side: BoardPerspective) -> String {
        let reply: BoardPerspective = turn == .white ? .black : .white
        var lines = [String]()
        if let before { lines.append("Before · " + before.description(turn: turn, side: side)) }
        if let best { lines.append("Engine line · " + best.description(turn: reply, side: side)) }
        if let played { lines.append("Played · " + played.description(turn: reply, side: side)) }
        return lines.joined(separator: "\n")
    }
}

extension EndgameTables {
    /// This pass uses the original saved decision. A new engine assessment,
    /// changed catalog or rules revision makes its old observation historical.
    func updates(games: [LibraryGame], analyses: [String: GameAnalysis]) async throws -> [GameAnalysis] {
        guard let path = installed else { return [] }
        var changes = [GameAnalysis]()
        for item in games {
            try Task.checkCancellation()
            guard var job = analyses[item.id], job.state == .idle,
                  job.pending(in: item).isEmpty else { continue }
            var changed = false
            for index in item.game.moves.indices {
                try Task.checkCancellation()
                guard let move = job.reportMove(at: index), !job.disputed(index),
                      job.ending(at: index) == nil,
                      let review = try review(item.game, index: index, move: move) else { continue }
                job.add(review, at: index)
                changed = true
                await Task.yield()
            }
            if changed { changes.append(job) }
        }
        guard changes.isEmpty || (path == installed && verified()) else { throw Failure.unavailable }
        return changes
    }

    private func review(_ game: Game, index: Int, move: ReviewedMove) throws -> EndingReview? {
        let root = game.positions[index]
        // Only a capture from six men can add coverage on the next ply.
        guard root.pieces.lazy.filter({ $0 != " " }).prefix(7).count <= 6 else { return nil }
        let before = try read(game.positions, at: index)
        var best: EndgameOutcome?
        if move.assessment.best != game.moves[index].uci, let choice = root.parse(move.assessment.best) {
            let next = root.playing(choice)
            if next.smallEnding {
                var branch = Array(game.positions.prefix(index+1))
                branch.append(next)
                best = try read(branch, at: index+1)
            }
        }
        let played = try read(game.positions, at: index+1)
        guard before != nil || played != nil || best != nil else { return nil }
        return EndingReview(rules: EndingReview.version, catalog: Self.catalog,
                            reviewed: move.checked, checked: .now, before: before, best: best, played: played)
    }

    public func confirmedChoices(items: [LibraryGame], analyses: [String: GameAnalysis],
                                 includeContinuations: Bool = false, bothSides: Bool = false,
                                 openingOnly: Bool = false) -> Set<Exercise> {
        var verified = Set<Exercise>()
        for item in items {
            guard let job = analyses[item.id], let endings = job.endings else { continue }
            for ply in endings.keys where !openingOnly || item.game.phases.at(ply) == .opening {
                if Task.isCancelled { return [] }
                // A capture can enter the tables from a six-piece position.
                guard bothSides || job.results[ply] != nil, let ending = job.ending(at: ply),
                      ending.before != nil || (includeContinuations && (ending.played != nil || ending.best != nil)),
                      comparison(item: item, job: job, index: ply) != nil else { continue }
                verified.insert(.game(item.id, ply))
            }
        }
        return verified
    }

    /// Never trust a cached record on its own. Verify the files and replay the
    /// actual branches before displaying a claim, even after a library restore.
    public func comparison(item: LibraryGame, job: GameAnalysis, index: Int, explaining: Bool = false) -> String? {
        guard item.id == job.gameID, item.game.moves.indices.contains(index),
              let saved = job.ending(at: index), let move = job.reportMove(at: index),
              let current = try? review(item.game, index: index, move: move),
              current.before == saved.before, current.best == saved.best, current.played == saved.played,
              !Task.isCancelled else { return nil }
        let board = item.game.positions[index]
        let summary = current.description(turn: board.turn, side: item.side)
        guard explaining else { return summary }
        let other = board.parse(move.assessment.best).map(board.san)
        guard let change = current.resultChange(played: item.game.san[index], alternative: other) else { return summary }
        let chance: MissedChance = current.before == .draw ? .draw : .win
        return chance.rawValue + " · " + change + "\n" + summary
    }
}
