import Foundation
import Testing
@testable import TrainerCore

struct PracticeExplanationAuditTests {
    /// The same legal turn as a personal decision, a published solution and
    /// a comparison. Use a bundled position (00DPI) and simulated searches.
    @Test func forkAcrossRevealedViews() throws {
        let pgn = """
        [SetUp "1"]
        [FEN "3r2k1/1B3p1p/6p1/3N4/3p2P1/6r1/5KP1/3R4 b - - 5 35"]

        35...Rxg4 36.Nf6+ Kg7 37.Nxg4 1-0
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 1)
        let decision = try #require(Decision(exercise, library: [item]))
        let line = try decision.replayLine()
        func trial(_ pv: String, score: String) throws -> MixedTrial {
            let search = try #require(SearchLine("info depth 20 score \(score) pv \(pv)"))
            let move = try #require(line.board.parse(search.root))
            return MixedTrial(move: move, early: search, late: search)
        }
        let best = try trial("d5f6 g8g7 f6g4", score: "cp 400 wdl 1000 0 0")
        let other = try trial("d5b4 g4f4 b7f3", score: "cp -100 wdl 0 600 400")
        let result = best.assessment(against: best)
        let answer = Attempt(id: UUID(), exercise: exercise, submitted: .distantPast, uci: best.move.uci,
                             san: "Nf6+", assessment: result)
        let fork = "Nf6+ forks the rook on g4 and the king on g8."
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:]) ==
                "\(fork) After Kg7, Nxg4 takes the rook.")

        let origin = ReferenceOrigin(digest: String(repeating: "a", count: 64), row: 1, ply: 1, label: "Fixture")
        let candidate = ReferenceCandidate(line: line, origin: origin, priority: 0)
        let proof = MixedProof(kind: .tactic, choices: [result, other.assessment(against: best)], exact: false,
                               uniqueness: .engine(gap: 1400, runner: other.late.moves))
        let puzzle = try #require(ReferencePuzzle(candidate: candidate, proof: proof, engine: "Fixture"))
        #expect(PracticeLesson.idea(for: puzzle, published: result.bestLine, at: 0, checked: nil) ==
                "\(fork) After Kg7, Nxg4 takes the rook.")
        #expect(PracticeLesson.idea(for: puzzle, published: result.bestLine, at: 2, checked: nil) ==
                "Nxg4 takes the rook without allowing an immediate recapture.")
        let missed = try #require(PracticeLesson.revealedMiss(for: puzzle, published: result.bestLine, at: 0,
                                                             move: other.move, checked: nil))
        #expect(missed.contains("Rf4+"))
        let later = try #require(line.board.replay(result.bestLine)?[1].position)
        let alternative = try #require(later.parse("d1d4"))
        let published = try #require(PracticeLesson.revealedMiss(for: puzzle, published: result.bestLine, at: 2,
                                                                move: alternative, checked: other.assessment(against: best)))
        #expect(published.contains("Nxg4") && published.contains("Rxd4"))
        #expect(!published.contains("Rf4+") && !published.contains("better"))
        #expect(PracticeLesson.revealedMiss(for: puzzle, published: result.bestLine, at: 0,
                                           move: best.move, checked: nil) == nil)
        #expect(PracticeLesson.revealedMiss(for: puzzle, published: nil, at: 0,
                                           move: other.move, checked: result) == nil)
        let compare = try WhyNotComparison(line: line, best: best, played: other)
        #expect(compare.text == "Nb4 allows Rf4+ with check. \(fork)")
    }

    @Test func revealedMissUsesTheReplyShownEvenIfTheSavedSearchDiffers() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let rows = try await ReferencePuzzleStore(file: file, includeStarters: true).starterPuzzles().values
        for (id, answer, expected) in [
            ("018ZF", "h2h4", "h4 misses Qe6+. After Kg7, Qxc8 takes the rook."),
            ("0dC0Z", "a1d1", "Rd1 misses Qg5+. After Kh2, Qxd8 takes the rook.")
        ] {
            let row = try #require(rows.first { $0.puzzle.origins.first?.label.hasSuffix(id) == true })
            let move = try #require(row.puzzle.board.parse(answer))
            let line = try #require(row.solution)
            #expect(PracticeLesson.revealedMiss(for: row.puzzle, published: line, at: 0,
                                                move: move, checked: nil) == expected)
            let short = PracticeLesson.revealedMiss(for: row.puzzle, published: [line[0]], at: 0,
                                                     move: move, checked: nil)
            #expect(short?.contains("takes the rook") == false)
        }
    }

    @Test func publishedTurnsKeepTheTacticAndTheDisplayedCapture() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let rows = try await ReferencePuzzleStore(file: file, includeStarters: true).starterPuzzles().values
        for (id, ply, expected) in [
            ("2XTDa", 0, "Bxd5 takes the bishop and pins the queen on e6 to the king on g8. After Kf8, Bxe6 takes the queen."),
            ("0OywO", 0, "Nd6 attacks the bishop on c8, which has no safe square. After Rxd6, exd6 takes the rook."),
            ("0ig23", 0, "Bc4 pins the queen on d5 to the king on g8. After Qxc4, bxc4 takes the queen."),
            ("6HkKO", 2, "Re1 stops the threat of Qxe8# and pins the rook on f1 to the king on h1."),
            ("4azUk", 0, "Bxb4 takes the pawn and uncovers a pin by the rook on a8. After axb4, Rxa1+ takes the rook."),
            ("00rcR", 2, "Nxc3 takes the bishop."),
            ("0AoeA", 2, "Rc8 covers b8, the promotion square for White’s passed pawn on b7."),
            ("0Jbgg", 4, "Rd1 covers c1, the promotion square for Black’s passed pawn on c2."),
            ("0xmjy", 4, "Ra1 covers b1, the promotion square for Black’s passed pawn on b2."),
            ("2g4et", 2, "Rd8 puts the rook behind Black’s passed pawn on d2."),
            ("7XCyp", 2, "Rc4 puts the rook behind Black’s passed pawn on c2."),
            ("8TjV5", 4, "Rc8 puts the rook behind Black’s passed pawn on c2."),
            ("ASGL9", 2, "Re7 puts the rook behind Black’s passed pawn on e2."),
            ("HF3Lp", 4, "Ra3 puts the rook behind White’s passed pawn on a7.")
        ] {
            let row = try #require(rows.first { $0.puzzle.origins[0].label.hasSuffix(id) })
            let moves = try #require(row.solution)
            #expect(PracticeLesson.idea(for: row.puzzle, published: moves, at: ply, checked: nil) == expected)
        }
    }

    /// Only bundled puzzles. Today and Puzzles share this published-line
    /// renderer. Check every solver turn, including alternate legal mates.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHECK_EXPLANATIONS"] == "1" ||
                       ProcessInfo.processInfo.environment["FULL_COMMENT_AUDIT_DIR"] != nil))
    func publishedTurns() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ReferencePuzzleStore(file: file, includeStarters: true)
        let rows = try await store.starterPuzzles().values.sorted {
            $0.puzzle.origins[0].label < $1.puzzle.origins[0].label
        }
        try #require(rows.count == 1_966)
        var tsv = "puzzle\tbranch\tply\tfen\tmoves\tcategory\tnote\treplayOnly\n"
        var counts = [String: [String: Int]]()
        for row in rows {
            let puzzle = row.puzzle
            let solution = try #require(row.solution)
            let frames = try #require(puzzle.board.replay(solution))
            for ply in stride(from: 0, to: solution.count, by: 2) {
                let board = ply == 0 ? puzzle.board : frames[ply - 1].position
                func record(_ branch: String, _ moves: [String]) throws {
                    try #require(PracticeLesson.turn(in: moves, step: ply, revealed: false) == nil)
                    counts[branch, default: [:]]["suppressedBeforeReveal", default: 0] += 1
                    let turn = try #require(PracticeLesson.turn(in: moves, step: ply + 1, revealed: true))
                    try #require(turn == ply)
                    let text = PracticeLesson.idea(for: puzzle, published: moves, at: turn, checked: nil) ?? ""
                    let remaining = Array(moves.dropFirst(ply))
                    let replay = try #require(board.replay(remaining))
                    // A bare action is generic. A deflection can name only the reply and payoff.
                    let bare = text.wholeMatch(of: /\S+ (takes the \w+( with check)?|gives check|gets the king out of check|promotes the pawn to a \w+)\./) != nil
                    let specific = !bare && replay.contains { text.contains($0.san) }
                    let category = text.isEmpty ? "missing" : (specific ? "specific" : "generic")
                    counts[branch, default: [:]][category, default: 0] += 1
                    let observation = PracticeLesson.line(from: puzzle.board, moves: moves, at: turn)
                    if board.captures(replay[0].move) {
                        for comment in [text, observation ?? ""] {
                            #expect(!comment.contains("and attacks the pawn"))
                            #expect(!comment.contains("pins the pawn"))
                        }
                    }
                    tsv += [puzzle.origins[0].label, branch, String(ply), board.fen, remaining.joined(separator: " "),
                            category, text, observation ?? ""].joined(separator: "\t") + "\n"
                }
                try record(ply == 0 ? "root" : "later", solution)
                for move in board.legalMoves where move != frames[ply].move && board.isMatingLine([move.uci]) {
                    try record("alternate", Array(solution.prefix(ply)) + [move.uci])
                }
            }
        }
        for branch in counts.keys.sorted() {
            let fields = ["specific", "generic", "missing", "suppressedBeforeReveal"].map {
                "\($0)=\(counts[branch]?[$0] ?? 0)"
            }
            print("Practice", branch, fields.joined(separator: " "))
        }
        if let path = ProcessInfo.processInfo.environment["FULL_COMMENT_AUDIT_DIR"] {
            let folder = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().resolvingSymlinksInPath()
            try #require(path.hasPrefix("/") && folder.path != root.path && !folder.path.hasPrefix(root.path + "/"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(tsv.utf8).write(to: folder.appendingPathComponent("practice.tsv"), options: .withoutOverwriting)
        }
    }
}
