import Foundation
import Testing
@testable import TrainerCore

/// Completed synthetic games only. The saved scores exercise wording paths, not chess strength.
/// FULL_COMMENT_AUDIT_DIR exports per-ply evidence. FULL_COMMENT_BASELINE_DIR compares a prior run.
struct FullCommentAuditTests {
    private struct Sample {
        let name: String
        let game: Game
        let side: BoardPerspective
        let alternatives: [Int: String] // zero-based plies with simulated misses

        init(_ name: String, _ game: Game, _ side: BoardPerspective, _ alternatives: [Int: String]) {
            self.name = name
            self.game = game
            self.side = side
            self.alternatives = alternatives
        }
    }

    private func games() throws -> [Sample] {
        let url = try #require(Bundle.module.url(forResource: "reference", withExtension: "pgn", subdirectory: "Fixtures"))
        let reference = PGN.parse(try Data(contentsOf: url)).games
        try #require(reference.count == 100)
        func game(_ text: String, fen: String? = nil) throws -> Game {
            let setup = fen.map { "[SetUp \"1\"]\n[FEN \"\($0)\"]\n\n" } ?? ""
            let report = PGN.parse(Data((setup + text).utf8))
            try #require(report.errors.isEmpty, "\(text)")
            return try #require(report.games.first)
        }
        return try [
            Sample("Synthetic 1", reference[0], .white, [12: "d2d4 e5d4 c3d4"]),
            Sample("Synthetic 2", reference[1], .black, [6: "g2g3 g5g4 h3f4"]),
            Sample("Synthetic 5", reference[4], .black, [7: "f6e6 e2e4 g8f6"]),
            Sample("Synthetic 98", reference[97], .white, [2: "c2c4 e7e6 b1c3", 24: "h7h2 g5g3"]),
            Sample("Italian", game("""
            1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 4.d3 Nf6 5.O-O O-O 6.c3 d6 7.b4 Bb6 8.a4 a5
            9.b5 Ne7 10.Nbd2 Ng6 11.Re1 Be6 12.Bxe6 fxe6 13.Nc4 Ba7 14.Ba3 Qd7 1/2-1/2
            """), .black, [6: "c2c3 g8f6 d2d4", 14: "b4b5 c6e7 c1g5"]),
            Sample("Queen's gambit", game("""
            1.d4 d5 2.c4 e6 3.Nc3 Nf6 4.Bg5 Be7 5.e3 O-O 6.Nf3 h6 7.Bh4 b6 8.cxd5 Nxd5
            9.Bxe7 Qxe7 10.Nxd5 exd5 11.Rc1 Be6 12.Bd3 c5 13.O-O Nd7 14.Bb1 Rac8 15.Qd3 Nf6
            16.dxc5 bxc5 17.Rfd1 Rfd8 18.Qa3 1/2-1/2
            """), .white, [13: "b8d7 a1c1 c7c6", 26: "d4c5 d7c5 d3e2"]),
            Sample("Mate", game("1.e4 e5 2.Bc4 a6 3.Qh5 Nf6 4.Qxf7# 1-0"), .black, [5: "d8e7 g1f3 b8c6"]),
            Sample("Fork", game("26.Nb4 Qe6 27.a3 Qe2 28.Rb1 Rd8 29.h3 Rd2 0-1",
                fen: "2q2rk1/pp3ppp/2p5/3N4/8/2P5/PP3PPP/3R2K1 w - - 0 26"), .white,
                [0: "d5e7 g8h8 e7c8 f8c8"]),
            Sample("Race", game("40.a4 h5 41.a5 h4 42.a6 h3 43.a7 h2 44.a8=Q+ Kh7 45.Qh1 Kg6 46.Qxh2 1-0",
                fen: "7k/7p/8/8/8/8/P7/K7 w - - 0 40"), .black, [1: "h8g7 a4a5 g7f6"]),
            Sample("Opposition", game("""
            36.Kf3 Kf6 37.Ke4 Ke6 38.f4 f5+ 39.Kd4 Kd6 40.Kc4 Kc6 41.Kb4 Kb6 42.Kc4 Kc6 1/2-1/2
            """, fen: "8/5pk1/6p1/7p/7P/6P1/5PK1/8 w - - 0 36"), .white, [4: "e4d4 e6d6 d4c4"])
        ]
    }

    private func analysis(_ sample: Sample) throws -> GameAnalysis {
        let game = sample.game
        let item = LibraryGame(game: game, side: sample.side, imported: .distantPast)
        var job = GameAnalysis(item)
        for ply in game.moves.indices {
            let alternative = sample.alternatives[ply]
            let line = game.moves[ply...].prefix(6).map(\.uci).joined(separator: " ")
            let value = alternative == nil ? "cp 0 wdl 0 1000 0" : "cp -200 wdl 0 300 700"
            let best = try #require(SearchLine("info depth 1 score cp 0 wdl 0 1000 0 pv \(alternative ?? line)"))
            let played = try #require(SearchLine("info depth 1 score \(value) pv \(line)"))
            let pair = Comparison(best: best, played: played, practiceTolerance: false)
            var result = pair.assessment(earlier: pair)
            result.witness = .init(discovery: best.root, best: best.moves, played: played.moves)
            result.scores = .init(earlyBest: best.expected, earlyPlayed: played.expected,
                                  best: best.expected, played: played.expected, agreed: true)
            result.reviewEvidence = .init(early: ReviewStanding(pair), late: ReviewStanding(pair),
                                          playedWasBest: alternative == nil)
            let review = ReviewedMove(assessment: result, engine: "Simulated", checked: .distantPast)
            try #require(Decision.validate(result, on: game.positions[ply], for: game.moves[ply]), "\(sample.name) \(ply)")
            if game.positions[ply].turn == sample.side {
                try job.record(review, at: ply, in: item)
            } else {
                try job.recordReply(review, at: ply, in: item)
            }
            #expect(job.grade(at: ply) == (alternative == nil ? .sound : .miss))
        }
        return job
    }

    // Count the explanation, ignoring a trailing grade or score. A board action alone does
    // not explain a decision. A concrete attack, defense, exchange or consequence does.
    private enum Kind: String, Codable {
        case specific, generic, named, action, quiet, missing

        init(_ text: String, best: String) {
            let first = text.components(separatedBy: ". ").first ?? ""
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self = .missing }
            else if text.hasPrefix("A quiet move.") { self = .quiet }
            else if first.contains("This leaves the openings the app knows") { self = .generic }
            else if text.hasPrefix("\(best) was better.") { self = .named }
            else if ["Takes ", "Develops ", "Castles ", "Gives check", "Promotes "].contains(where: first.hasPrefix) {
                self = .action
            } else if ["The position ", "You ", "Your opponent ", "This made ", "A good move", "The best move"]
                .contains(where: first.hasPrefix) {
                self = .generic
            } else { self = .specific }
        }
    }

    private struct Row: Codable {
        let game: String
        let ply: Int
        let player: BoardPerspective
        let fen, san, uci: String
        let groups: [String]
        let simulated: Assessment
        let saved, unsaved: String
        let savedKind, unsavedKind: Kind
    }

    private func rows(_ sample: Sample) throws -> [Row] {
        let game = sample.game, job = try analysis(sample)
        return try game.moves.indices.map { ply in
            let board = game.positions[ply], san = game.san[ply]
            let evidence = try #require(job.reportMove(at: ply)?.assessment)
            let best = try #require(board.parse(evidence.best))
            var groups = ["All", sample.alternatives[ply] == nil ? "Good" : "Mistakes"]
            if !san.contains(where: { "x+#=".contains($0) }), !san.hasPrefix("O-O") { groups.append("Quiet") }
            if game.positions[0] == Position(), ply < 12 { groups.append("Opening") }
            if board.pieces.filter({ $0 != " " }).count <= 10 { groups.append("Endgame") }
            if board.turn != sample.side { groups.append("Opponent") }
            func comment(_ analysis: GameAnalysis?) -> String {
                let text = game.reviewExplanation(at: ply, analysis: analysis)
                #expect(text == game.reviewNote(at: ply, analysis: analysis, inReport: true)?.text)
                #expect(text?.isEmpty == false, "\(sample.name) \(ply)")
                return text ?? ""
            }
            let saved = comment(job), unsaved = comment(nil)
            return Row(game: sample.name, ply: ply, player: sample.side, fen: board.fen, san: san,
                       uci: game.moves[ply].uci, groups: groups, simulated: evidence, saved: saved, unsaved: unsaved,
                       savedKind: Kind(saved, best: board.san(best)), unsavedKind: Kind(unsaved, best: board.san(best)))
        }
    }

    @Test func everyPly() throws {
        let rows = try games().flatMap(rows)
        let env = ProcessInfo.processInfo.environment
        guard env["CHECK_EXPLANATIONS"] == "1" || env["FULL_COMMENT_AUDIT_DIR"] != nil ||
              env["FULL_COMMENT_BASELINE_DIR"] != nil else { return }
        print("Simulated review | group | total | specific | generic (incl. named, action, quiet) | named | action | quiet | missing")
        for group in ["All", "Mistakes", "Good", "Quiet", "Opening", "Endgame", "Opponent"] {
            let selected = rows.filter { $0.groups.contains(group) }
            for saved in [true, false] {
                let kinds = selected.map { saved ? $0.savedKind : $0.unsavedKind }
                func count(_ kind: Kind) -> Int { kinds.filter { $0 == kind }.count }
                print(saved ? "saved" : "unsaved", group, kinds.count, count(.specific),
                      kinds.count - count(.specific) - count(.missing), count(.named), count(.action),
                      count(.quiet), count(.missing))
            }
            let lost = selected.filter { $0.unsavedKind == .specific && $0.savedKind != .specific }
            print("Lost when saved", group, lost.count)
            if group == "All" {
                for row in lost { print(row.game, row.ply, row.san, row.unsaved, "→", row.saved) }
            }
        }
        let filename = "comments.jsonl"
        if let path = env["FULL_COMMENT_BASELINE_DIR"] {
            let data = try Data(contentsOf: URL(fileURLWithPath: path).appendingPathComponent(filename))
            let previous = try data.split(separator: 10).map { try JSONDecoder().decode(Row.self, from: $0) }
            try #require(previous.count == rows.count)
            for (old, new) in zip(previous, rows) {
                try #require(old.game == new.game && old.ply == new.ply && old.fen == new.fen &&
                             old.player == new.player && old.san == new.san && old.uci == new.uci &&
                             old.groups == new.groups && old.simulated == new.simulated)
                if old.savedKind == .specific && new.savedKind != .specific ||
                    old.unsavedKind == .specific && new.unsavedKind != .specific {
                    print("Lost specific", new.game, new.ply, old.saved, new.saved, old.unsaved, new.unsaved)
                }
            }
        }
        if let path = env["FULL_COMMENT_AUDIT_DIR"] {
            let folder = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().resolvingSymlinksInPath()
            try #require(path.hasPrefix("/") && folder.path != root.path && !folder.path.hasPrefix(root.path + "/"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var data = Data()
            for row in rows {
                data.append(try encoder.encode(row))
                data.append(10)
            }
            try data.write(to: folder.appendingPathComponent(filename), options: .atomic)
        }
    }
}
