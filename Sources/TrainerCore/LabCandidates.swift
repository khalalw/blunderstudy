import Foundation

extension Position {
    // Even with unsupported castling rights, a small position stays out
    // of the estimated pool when an exact result is unavailable.
    var needsTables: Bool { pieces.lazy.filter { $0 != " " }.prefix(6).count <= 5 }

    public var labEnding: Bool {
        pieces.reduce(0) { total, man in
            switch man.uppercased() {
            case "Q": total + 9
            case "R": total + 5
            case "B", "N": total + 3
            case "P": total + 1
            default: total
            }
        } <= 20
    }
}

struct LabCandidate: Sendable {
    let source: LabSource
    let line: LabLine

    // Historical analysis only helps order the work. Its played move, classification
    // and game result never supply the objective of the new training position.
    static func personal(in games: [LibraryGame], analyses: [String:GameAnalysis],
                         practice: Practice, at now: Date) async throws -> [Self] {
        let book = practice.lab
        let seen = book.seenPositions
        let saved = practice.schedule
        var choices = [(Int,Self)]()
        for item in games.sorted(by: { ($0.game.playedAt ?? $0.imported) > ($1.game.playedAt ?? $1.imported) }) {
            try Task.checkCancellation()
            let game = item.game
            let report = analyses[item.id]
            var best: (Int,Int)?
            for ply in game.moves.indices.reversed() {
                let board = game.positions[ply]
                let manual = saved[.game(item.id, ply)]?.manual == true
                guard item.automaticPractice || manual, board.turn == item.side, !board.needsTables,
                      (book.catalog?.deferred?[.personal(item.id, ply)] ?? .distantPast) <= now,
                      board.labEnding, board.legalMoves.count > 1, report?.disputed(ply) != true,
                      !seen.contains(board.referenceKey.base64EncodedString()) else { continue }
                let scores = report?.results[ply]?.assessment.scores
                let weight = manual ? 3 : scores?.usable == true ? 2 : 1
                if weight > (best?.0 ?? 0) { best = (weight, ply) }
                if weight == 3 { break }
            }
            guard let (weight, ply) = best,
                  let line = try? LabLine(start: game.positions[0], moves: Array(game.moves.prefix(ply))),
                  line.supportsEstimate else { continue }
            choices.append((weight, Self(source: .personal(item.id, ply), line: line)))
            if choices.count >= 24 { break }
        }
        return choices.sorted { $0.0 > $1.0 }.map(\.1)
    }
}
