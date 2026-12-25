import Foundation

/// Only the resulting positions identify possible continuations. A later
/// exercise must replay its own source history, including repetition rights.
struct PreparationLines: Sendable {
    let ends: [Position]
    let covered: Set<String>

    static func collect(target: PreparationTarget, side: BoardPerspective, pool: MaterialPool?,
                        games: [String: LibraryGame], practice: Practice, hidden: Set<String>, now: Date,
                        analyses: [String: GameAnalysis] = [:]) throws -> Self {
        try Task.checkCancellation()
        var ends = [Position]()
        var covered = Set<String>()
        var found = false

        // The board key suffices for exclusion, never for replay or scoring.
        for (id, saved) in practice.repertoire ?? [:] where id.pool == pool {
            try Task.checkCancellation()
            guard let board = try? Position(fen: id.key + " 0 1"), board.turn == side,
                  board.parse(saved.move)?.uci == saved.move else { continue }
            covered.insert(id.key)
        }

        // Use the same source eligibility as repertoire recall, independent
        // of the card's next due date. The saved move can differ from play.
        if case .response(let id) = target {
            guard let pool, pool == id.pool, covered.contains(id.key) else { throw LabError.changed }
            let coverage = OpeningCoverage(games: Array(games.values), analyses: analyses, practice: practice,
                                           pool: pool, side: side, days: nil, now: now)
            try Task.checkCancellation()
            guard let entry = coverage.entries.first(where: { $0.id == id }),
                  let move = entry.prepared, let row = entry.drill,
                  var line = try? LabLine(start: row.item.game.positions[0], moves: Array(row.item.game.moves.prefix(row.ply)))
            else { throw LabError.changed }
            line.append(move)
            guard hidden.isEmpty || !line.boards.contains(where: { hidden.contains($0.practiceKey) })
            else { throw LabError.changed }
            found = true
            if line.ended == nil { ends.append(line.board) }
        }

        for study in practice.studies where study.repertoireSide == side {
            try Task.checkCancellation()
            let selected = target == .chapter(study.id)
            let item = study.gameID.flatMap { games[$0] }
            if study.gameID != nil {
                guard let item, MaterialPool(item) == pool else { continue }
                if selected, analyses[item.id]?.disputed(study.ply) == true {
                    throw LabError.changed
                }
            }
            var decisions = Set<String>()
            var seen = Set<String>()
            do {
                _ = try StudyLineGraph(study: study, item: item, hidden: hidden) { line, key, leaf in
                    if !leaf, line.board.turn == side {
                        decisions.insert(key)
                    } else if selected, leaf, line.moves.count > study.ply, line.board.turn != side,
                              line.ended == nil, seen.insert(key).inserted {
                        ends.append(line.board)
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                // A hidden or invalid sibling disqualifies the entire chapter.
                if selected { throw LabError.changed }
                continue
            }
            covered.formUnion(decisions)
            if selected { found = true }
        }
        try Task.checkCancellation()
        guard found else { throw LabError.changed }
        return Self(ends: ends, covered: covered)
    }
}
