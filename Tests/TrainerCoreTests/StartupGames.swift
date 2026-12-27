import Foundation
@testable import TrainerCore

/// Generate once, outside any measurement. Counts share the same prefix, and
/// changing analysis density never advances the move generator. GameAnalysis
/// supplies its own opaque generation UUID, as on a normal save.
func startupGames(count: Int, analyses: Int, plies: Int = 64, stride: Int = 1, varied: Bool = false) throws
    -> ([LibraryGame], [GameAnalysis]) {
    precondition((0...count).contains(analyses) && plies >= 16 && plies.isMultiple(of: 2) && stride > 0)
    let spread = (plies * 3 / 16) * 2
    let lengths = [plies, plies - spread, plies + spread, plies]
    var games = [LibraryGame](), jobs = [GameAnalysis]()
    for i in 0..<count {
        try Task.checkCancellation()
        let item = try startupGame(i, length: lengths[i % lengths.count], varied: varied)
        games.append(item)
        guard i < analyses else { continue }
        var job = GameAnalysis(item)
        let game = item.game
        for (number, ply) in item.playerPlies.enumerated() where number.isMultiple(of: stride) {
            let root = game.positions[ply]
            let targets = ply == 0 ? [] : root.newTargets(after: game.positions[ply - 1])
            let played = game.moves[ply...].prefix(6).map(\.uci)
            var best = played
            let alternative = varied ? !(number + i).isMultiple(of: 5) : (number + i).isMultiple(of: 7)
            if ply >= 6, alternative,
               let other = root.legalMoves.first(where: { $0 != game.moves[ply] }) {
                best = [other.uci]
                var board = root.playing(other)
                while best.count < 6, let reply = board.legalMoves.first {
                    best.append(reply.uci)
                    board = board.playing(reply)
                }
            }
            // Simulate both comparison budgets. All lines go through the normal
            // verifier. No live engine or external source supplies these scores.
            let miss = best != played, score = miss ? 700 : 1100
            // In the varied workload, earlier searches can choose different replies.
            func earlier(_ line: [String]) -> [String] {
                guard varied, let first = root.parse(line[0]) else { return Array(line.prefix(4)) }
                var board = root.playing(first)
                var result = [first.uci]
                while result.count < 4, let reply = board.legalMoves.last {
                    result.append(reply.uci)
                    board = board.playing(reply)
                }
                return result
            }
            let witness = SearchWitness(discovery: best[0], best: earlier(best), played: earlier(played))
            let review = Assessment(best: best[0], bestLine: best, playedLine: played,
                verdict: miss ? "Synthetic miss" : "Synthetic sound", detail: "Synthetic matched-budget comparison",
                stable: true, grade: miss ? .miss : .sound,
                material: .init(targets, targets.isEmpty ? .clear : .uncertain, "Synthetic"),
                witness: witness, searchProfile: .init(.standard), comparisonBudgets: [200_000, 600_000],
                scores: .init(earlyBest: 1100, earlyPlayed: score, best: 1100, played: score, agreed: true))
            try job.record(.init(assessment: review, engine: "Synthetic", checked: item.imported), at: ply, in: item)
        }
        jobs.append(job)
    }
    return (games, jobs)
}

private func startupGame(_ i: Int, length: Int, varied: Bool) throws -> LibraryGame {
    let openings = ["e4 e5 Nf3 Nc6 Bb5 a6", "d4 d5 c4 e6 Nc3 Nf6", "e4 c5 Nf3 d6 d4 cxd4",
                    "c4 e5 Nc3 Nf6 g3 d5", "d4 Nf6 c4 g6 Nc3 Bg7"]
    let opening = openings[i % openings.count].split(separator: " ").map(String.init)
    var random = DailyRandom(state: UInt64(i) + 42)
    let white = i.isMultiple(of: 2) ? "Student" : "Opponent"
    let black = i.isMultiple(of: 2) ? "Opponent" : "Student"
    let link = "https://www.chess.com/game/live/\(10_000_000_000 + i)"
    let finish = 1_780_000_000 - 7_200 * i
    let end = Date(timeIntervalSince1970: Double(finish))
    let wins = (i / 2).isMultiple(of: 2)
    let archive = ChessArchiveRecord(url: link, uuid: nil, white: .init(username: white, result: wins ? "win" : "resigned"),
        black: .init(username: black, result: wins ? "resigned" : "win"), rules: "chess", time_control: "600",
        rated: true, time_class: "rapid", end_time: finish, start_time: finish - 900, fen: nil, status: nil, game_status: nil)

    // Regenerate games ending early. Preserve SAN and annotated clocks in
    // both the primary PGN and the independent sync record.
    for _ in 0..<100 {
        try Task.checkCancellation()
        var board = Position(), moves = [String]()
        for ply in 0..<length {
            let choice = ply < opening.count ? board.parse(opening[ply]) : board.legalMoves.randomElement(using: &random)
            guard let move = choice, !board.deadMaterial else { break }
            let prefix = ply.isMultiple(of: 2) ? "\(ply / 2 + 1)." : ""
            let remaining = 600 - 900 * (ply / 2 + 1) / length
            let clock = String(format: "0:%02d:%02d", remaining / 60, remaining % 60)
            moves.append("\(prefix)\(board.san(move)) {[%clk \(clock)]}")
            board = board.playing(move)
        }
        guard moves.count == length, !board.legalMoves.isEmpty, !board.deadMaterial else { continue }
        let pgn = """
        [Link "\(link)"]
        [White "\(white)"]
        [Black "\(black)"]
        [TimeControl "600"]

        \(moves.joined(separator: " ")) \(wins ? "1-0" : "0-1")
        """
        let report = PGN.parse(Data(pgn.utf8))
        guard report.errors.isEmpty, report.games.count == 1, var game = report.games.first,
              game.moves.count == length else { throw StorageError("Invalid synthetic PGN.") }
        // Vary provenance independently of the move generator. One fifth identical
        // sync, two fifths file + extra sync header and two fifths file alone.
        switch varied ? i % 5 : 0 {
        case 0:
            game.archive = archive
            game.sync = SyncLink(archive: archive, raw: game.raw, received: end, hasFile: false)
        case 1, 2:
            let source = Data(("[Event \"Rapid\"]\n" + pgn).utf8)
            game.sync = SyncLink(archive: archive, raw: source, received: end, hasFile: true)
        default: break
        }
        return LibraryGame(game: game, side: i.isMultiple(of: 2) ? .white : .black, imported: end)
    }
    throw StorageError("Could not generate a completed synthetic game of the requested length.")
}
