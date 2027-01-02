import Foundation
import Testing
@testable import TrainerCore

struct PracticeLessonTests {
    @Test func ruyLopezTrapNamesTheBishopBeforeAnyCapture() throws {
        let pgn = """
        1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 4.Ba4 d6 5.d4 b5 6.Bb3 Nxd4 7.Nxd4 exd4
        8.Qxd4 c5 9.Qd5 Be6 10.Qc6+ Bd7 11.Qd5 c4 0-1
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let trap = "c4 stops the threat of Qxf7# and attacks the bishop on b3, which has no safe square."
        #expect(PracticeLesson.line(from: game.positions[21], moves: ["c5c4"]) == trap)
        #expect(game.reviewExplanation(at: 21, analysis: nil)?.hasPrefix(trap) == true)
    }

    @Test func trappedBishopPayoffFollowsTheRevealedLineDespiteDifferentReplies() throws {
        let pgn = "1.e4 b5 2.Bc4 c5 3.Bb3 d6 4.Nf3 a6 5.Nc3 Nf6 0-1"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        let decision = try #require(Decision(.game(item.id, 9), library: [item]))
        let history = try decision.replayLine()
        let early = ["c5c4", "b3a4", "b5a4"]
        let shown = ["c5c4", "b3c4", "b5c4"]
        let saved = Assessment(best: "c5c4", bestLine: shown, playedLine: ["g8f6"], verdict: "", detail: "",
                               stable: true, grade: .miss,
                               witness: SearchWitness(discovery: "c5c4", best: early, played: ["g8f6"]))
        let facts = try #require(MoveExplanation(history: history, assessment: saved))
        let trap = "c4 attacks the bishop on b3, which has no safe square."
        let payoff = "\(trap) After Bxc4, bxc4 takes the bishop."
        let one = Assessment(best: "c5c4", bestLine: ["c5c4"], playedLine: ["g8f6"], verdict: "", detail: "",
                             stable: true, grade: .miss, witness: saved.witness)
        let short = try #require(MoveExplanation(history: history, assessment: one))
        #expect(PracticeLesson.reason(short, through: 1) == trap)
        var unwitnessed = one
        unwitnessed.witness = nil
        let attempt = Attempt(id: UUID(), exercise: decision.exercise, submitted: .distantPast,
                              uci: "g8f6", san: "Nf6", assessment: unwitnessed)
        #expect(PracticeLesson.idea(for: attempt, decision: decision, analyses: [:], showingSolution: true) == trap)
        for count in 1...3 {
            let expected = count < 3 ? trap : payoff
            #expect(PracticeLesson.reason(facts, through: count) == expected)
            #expect(PracticeLesson.line(from: history.board, moves: Array(shown.prefix(count)), history: history) == expected)
        }
        var job = GameAnalysis(item)
        try job.record(.init(assessment: saved, engine: "Fixture", checked: .distantPast), at: 9, in: item)
        #expect(PracticeLesson.reportRetry(decision: decision, solution: saved, analyses: [item.id: job]) ==
                "\(payoff) In your game, you played Nf6.")
    }

    @Test func aSafeRetreatOrAnEqualTradeRulesOutATrap() throws {
        for (fen, reply) in [
            ("4k3/8/8/1pp5/8/1BP5/PP6/4K3 b - - 0 1", "b3c2"),
            ("4k3/8/8/1pp5/n7/1B6/PPP5/4K3 b - - 0 1", "b3a4")
        ] {
            let board = try Position(fen: fen)
            try #require(board.replay(["c5c4", reply]) != nil)
            #expect(PracticeLesson.line(from: board, moves: ["c5c4"])?.contains("no safe square") != true)
        }
    }

    @Test func aCapturePinsTheQueenEvenWhenItCanMoveAlongTheDiagonal() throws {
        let pgn = """
        [SetUp "1"]
        [FEN "6k1/8/4q3/3b4/2B1P3/8/8/K7 w - - 0 1"]

        1.Bxd5 1-0
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let note = MoveComment(before: game.positions[0], move: game.moves[0], after: game.positions[1])
        let pin = "Bxd5 takes the bishop and pins the queen on e6 to the king on g8."
        #expect(note.trappedPiece() == nil)
        #expect(PracticeLesson.line(from: note.before, moves: ["c4d5"]) == pin)
        #expect(game.reviewExplanation(at: 0, analysis: nil) == pin)

        // Both queen moves stay on the pin line, but the recaptures differ.
        let early = ["c4d5", "e6d5", "e4d5"]
        let shown = ["c4d5", "e6f7", "d5f7", "g8f7"]
        #expect(PracticeLesson.line(from: note.before, moves: shown) ==
                "\(pin) After Qf7, Bxf7+ takes the queen. Kxf7 takes back.")
        let result = Assessment(best: "c4d5", bestLine: shown, playedLine: shown, verdict: "", detail: "",
                                stable: true, grade: .sound,
                                witness: SearchWitness(discovery: "c4d5", best: early, played: early))
        let facts = try #require(MoveExplanation(history: LabLine(start: note.before), assessment: result))
        #expect(PracticeLesson.reason(facts, through: shown.count)?.hasPrefix(pin) == true)
    }

    @Test func aCaptureOmitsTheIncidentalPawnPin() throws {
        let board = try Position(fen: "6k1/5p2/8/3b4/2B1P3/8/8/K7 w - - 0 1")
        #expect(PracticeLesson.line(from: board, moves: ["c4d5"]) == "Bxd5 takes the bishop.")
    }

    @Test func anUnpinnedKnightWithOnlyALosingExitIsTrapped() throws {
        let pgn = """
        [SetUp "1"]
        [FEN "4kr2/7n/5p2/6P1/7P/8/8/K7 w - - 0 1"]

        1.g6 1-0
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let note = MoveComment(before: game.positions[0], move: game.moves[0], after: game.positions[1])
        let trap = "g6 attacks the knight on h7, which has no safe square."
        #expect(note.trappedPiece() == trap)
        #expect(PracticeLesson.line(from: note.before, moves: ["g5g6"]) == trap)
        #expect(game.reviewExplanation(at: 0, analysis: nil) == trap)
    }

    @Test func namesTheAttackButOnlyClaimsASkewerWithConfirmedPayoff() throws {
        let text = """
        [SetUp "1"]
        [FEN "rk6/5ppp/1p2p3/3q4/8/P3P1P1/4QP1P/5BK1 w - - 0 1"]

        1.Bg2 Qd6 2.Bxa8 Kxa8 1-0
        """
        let game = try #require(PGN.parse(Data(text.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 0)
        let decision = try #require(Decision(exercise, library: [item]))
        let line = ["f1g2", "d5c5", "g2a8", "b8a8"]
        let early = game.moves.map(\.uci)
        var answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: line[0], san: "Bg2")
        answer.assessment = Assessment(best: line[0], bestLine: line, playedLine: line, verdict: "Best",
                                       detail: "", stable: true, grade: .sound,
                                       witness: SearchWitness(discovery: line[0], best: early, played: early))
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:]) ==
                "Bg2 skewers the queen on d5 with the rook on a8 behind it. After Qc5, Bxa8 takes the rook.")
        answer.assessment?.witness = SearchWitness(discovery: line[0], best: [line[0]], played: early)
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:]) ==
                "Bg2 attacks the queen on d5. After Qc5 Bxa8, Kxa8 takes back.")
        answer.assessment?.grade = nil
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:]) == nil)
    }

    @Test func theRevealedSkewerNamesTheCaptureWithoutClaimingANetGain() throws {
        for (fen, line, early) in [
            ("rk6/5ppp/1p2p3/3q4/8/P3P1P1/4QP1P/5BK1 w - - 0 1",
             ["f1g2", "d5c5", "g2a8", "b8a8"], ["f1g2", "d5d6", "g2a8", "b8a8"]),
            ("5bk1/4qp1p/p3p1p1/8/3Q4/1P2P3/5PPP/RK6 b - - 0 1",
             ["f8g7", "d4c4", "g7a1", "b1a1"], ["f8g7", "d4d3", "g7a1", "b1a1"])
        ] {
            let history = try LabLine(start: Position(fen: fen))
            var result = Assessment(best: line[0], bestLine: line, playedLine: line, verdict: "Best", detail: "",
                                    stable: true, grade: .sound,
                                    witness: SearchWitness(discovery: line[0], best: early, played: early))
            let facts = try #require(MoveExplanation(history: history, assessment: result))
            let steps = facts.best.late.steps
            let partial = try #require(PracticeLesson.reason(facts, through: 2, afterMiss: true))
            #expect(partial.contains("skewers") && !partial.contains("After ") && !partial.contains("Check whether"))
            let note = MoveComment(before: history.board, move: steps[0].move, after: steps[0].position)
            #expect(note.winningIdea(facts) == partial)
            let payoff = "\(partial) After \(steps[1].san), \(steps[2].san) takes the rook."
            #expect(PracticeLesson.reason(facts, through: 3) == payoff)
            #expect(PracticeLesson.reason(facts, through: 4, afterMiss: true) == payoff)
            result.witness = SearchWitness(discovery: line[0], best: line, played: line)
            let shared = try #require(MoveExplanation(history: history, assessment: result))
            #expect(PracticeLesson.reason(shared, through: 4, afterMiss: true) == payoff)
        }
    }

    @Test func bundledPayoffsStayOnTheRevealedBranch() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let rows = try await ReferencePuzzleStore(file: file, includeStarters: true).starterPuzzles().values
        for (id, start, finish) in [
            ("0BIN8", "Nd2+ forks the king on b1 and the rook on e4.", "After Kc2, Nxe4 takes the rook."),
            ("0GtjA", "Rc1 pins the knight on c2 to the king on c7.", "After Kb8, Rxc2 takes the knight."),
            ("0Jbgg", "Rb1 pins the rook on c1 to the king on g1.", "After Nc6, Rxc1+ takes the rook."),
            ("0R8az", "After f4+, the rook on g3 skewers the king on e3 with the rook on a3 behind it.",
             "After Kxf4, Rxa3 takes the rook."),
            // These attackers can be taken. Quote the capture in the example without claiming a pin or skewer.
            ("1NAO7", "Rxb5 takes the pawn.", "After Rxd7, Rxe5 takes the bishop."),
            ("4JHDg", "Rxf2 takes the pawn.", "After d5, Rxc2+ takes the queen."),
            ("CMHfe", "Bd3 stops the threat of Qc2#.", "After Qc6, Bxf5 takes the bishop.")
        ] {
            let row = try #require(rows.first { $0.puzzle.origins[0].label.hasSuffix(id) })
            let moves = try #require(row.solution)
            func idea(_ branch: [String]) -> String? {
                PracticeLesson.idea(for: row.puzzle, published: branch, at: 0, checked: nil)
            }
            #expect(idea(moves) == "\(start) \(finish)")
            for limit in 1...2 {
                let short = try #require(idea(Array(moves.prefix(limit))))
                #expect(!short.contains(finish))
            }
            guard id == "0BIN8" else { continue }
            #expect(idea([moves[0]]) == start)
            #expect(idea([moves[0], "b1a2", moves[2]])?.contains("Ka2, Nxe4 takes the rook.") == true)
            let changed = try #require(idea([moves[0], "b1a2", "h3a3"]))
            #expect(changed.contains("Rxa3+") && !changed.contains("Kc2") && !changed.contains("Nxe4"))
        }
    }

    @Test func describesAnActualReplyOnlyForTheSubmittedMove() throws {
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 2)
        let decision = try #require(Decision(exercise, library: [item]))
        var answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: "g2g4", san: "g4")
        answer.assessment = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4", "d8h4"],
                                       verdict: "Missed", detail: "", stable: true, grade: .miss)
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:]) ==
                "After g4, Qh4# is checkmate.")
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:], concise: true) ==
                "After g4, Qh4# is checkmate. e4 controls d5 and opens a diagonal for the bishop on f1.")
        let other = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: "b1c3", san: "Nc3",
                            assessment: answer.assessment)
        #expect(PracticeLesson.idea(for: other, decision: decision, analyses: [:]) == nil)
    }

    @Test func publishedAndRetryFeedbackChecksTheSubmittedTurnForMate() throws {
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        let board = game.positions[0]
        let line = ["f2f3", "e7e5", "e2e4"]
        let played = game.moves.prefix(3).map(\.uci)
        let origin = ReferenceOrigin(digest: String(repeating: "a", count: 64), row: 1, ply: 0, label: "Fixture")
        let puzzle = try ReferencePuzzle(published: line[0], line: LabLine(start: board), origin: origin)
        let move = game.moves[2]
        let mate = "After g4, Qh4# is checkmate."
        let feedback = "\(mate) e4 controls d5 and opens a diagonal for the bishop on f1."
        #expect(PracticeLesson.mateLesson(mate, from: board, solution: line, at: 2) == feedback)
        #expect(PracticeLesson.mateLesson(mate, from: board, solution: played, at: 2) == mate)
        #expect(PracticeLesson.idea(for: puzzle, published: line, at: 2, checked: nil, missed: move) == feedback)
        #expect(PracticeLesson.revealedMiss(for: puzzle, published: line, at: 2, move: move, checked: nil) == feedback)
        #expect(PracticeLesson.allowedMate(from: board, moves: played, at: 2) == mate)
        #expect(PracticeLesson.allowedMate(from: board, moves: played, at: 0) == nil)
        #expect(PracticeLesson.allowedMate(from: board, moves: line, at: 2) == nil)
        #expect(PracticeLesson.allowedMate(from: board, moves: played + ["a1a8"], at: 2) == nil)
    }

    @Test func offlineExampleAndLaterDecisions() throws {
        let exercise = Exercise.sample("sample-03")
        let decision = try #require(Decision(exercise, library: [LibraryGame]()))
        let answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: "d5e7", san: "Ne7+")
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:]) == decision.note)
        #expect(answer.score == nil)
        let line = ["d5e7", "g8h8", "e7c8"]
        #expect(PracticeLesson.line(from: decision.position, moves: line) ==
                "Ne7+ forks the king on g8 and the queen on c8. After Kh8, Nxc8 takes the queen.")
        #expect(PracticeLesson.line(from: decision.position, moves: line, at: 2) == "Nxc8 takes the queen.")
        for ply in [-2, 1, 4] {
            #expect(PracticeLesson.line(from: decision.position, moves: line, at: ply) == nil)
        }
        #expect(PracticeLesson.line(from: decision.position, moves: line + ["a1a2"]) == nil)
    }

    @Test func describesThePlayedAlternativeInsteadOfAnUnplayedSolution() throws {
        let exercise = Exercise.sample("sample-11")
        let decision = try #require(Decision(exercise, library: [LibraryGame]()))
        #expect(PracticeLesson.line(from: decision.position, moves: ["c7c8r"]) ==
                "c8=R promotes to a rook and leaves just one reply, Ka6.")
        let assessment = Assessment(best: "c6d6", bestLine: ["c6d6"], playedLine: ["c7c8r"],
                                    verdict: "", detail: "", stable: true, grade: .sound)
        let answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: "c7c8r", san: "c8=R",
                             assessment: assessment)
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:]) ==
                "c8=R promotes to a rook and leaves just one reply, Ka6.")
    }
}

extension PracticeLessonTests {
    private func lesson(_ played: [String], best: [String], feedback: PuzzleFeedback? = nil,
                        fen: String? = nil, history: String = "1.Rd2 Ra1+ 2.Rd1 Rxd1# 0-1", stable: Bool = true,
                        witnessed: Bool = false, sidebar: Bool = false) throws -> String? {
        let source = fen.map { "[SetUp \"1\"]\n[FEN \"\($0)\"]\n\n\(history)" } ?? "1.d4 d5 1-0"
        let game = try #require(PGN.parse(Data(source.utf8)).games.first)
        let item = LibraryGame(game: game, side: game.positions[0].turn, imported: .distantPast)
        let exercise = Exercise.game(item.id, 0)
        let decision = try #require(Decision(exercise, library: [item]))
        var result = Assessment(best: best[0], bestLine: best, playedLine: played, verdict: "", detail: "",
                                stable: stable, grade: .miss, puzzleFeedback: feedback)
        if witnessed { result.witness = SearchWitness(discovery: best[0], best: best, played: played) }
        let answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: played[0], san: "", assessment: result)
        return PracticeLesson.idea(for: answer, decision: decision, analyses: [:],
                                   showingSolution: sidebar, concise: sidebar)
    }

    @Test func solutionSidebarExplainsTheMoveBeforeTheConsequence() throws {
        let capture = try lesson(["d4d5", "a8a1"], best: ["a1a8", "b8a8"],
                                 fen: "rk6/8/8/8/3P4/8/6K1/R7 w - - 0 1",
                                 history: "1.d5 Rxa1 0-1", witnessed: true, sidebar: true)
        #expect(capture == "Rxa8+ takes the rook with check. You played d5, allowing Rxa1 to take your rook.")

        let fork = try lesson(["h7h6", "c3c4", "b5a3", "c4d5"], best: ["d5f3", "h2h3"],
                              fen: "6k1/7p/8/1n1b4/8/1PP5/7P/6K1 b - - 0 1",
                              history: "1...h6 2.c4 Na3 3.cxd5 1-0", witnessed: true, sidebar: true)
        #expect(fork == "Bf3 moves the bishop away first. h6 allows c4, forking the knight on b5 and the bishop on d5.")

        let exposure = try lesson(["f2f3", "d6c5"], best: ["b2b3"],
                                  fen: "6k1/1p6/3b4/8/8/8/1P3P2/6K1 w - - 0 1",
                                  history: "1.f3 Bc5+ 0-1", witnessed: true, sidebar: true)
        #expect(exposure == "b3 keeps the pawn on f2. f3 opens the diagonal for Bc5+.")
    }

    @Test func namesOnlyTheFirstMateReply() throws {
        let fen = "r3k3/8/8/8/8/8/5PPP/3R2K1 w - - 0 1"
        let line = ["d1d2", "a8a1", "d2d1", "a1d1"]
        #expect(try lesson(line, best: ["h2h3"], feedback: .allowsMate, fen: fen, witnessed: true) ==
                "Rd2 allows forced mate starting with Ra1+.")
        #expect(try lesson(Array(line.prefix(2)), best: ["h2h3"], feedback: .allowsMate, fen: fen, witnessed: true) ==
                "Rd2 allows forced mate starting with Ra1+.")
        #expect(try lesson(line, best: ["h2h3"], feedback: .allowsMate, fen: fen) ==
                "Your opponent can force checkmate.")
        #expect(try lesson(line, best: ["h2h3"], fen: fen) == "Rd2 allows Ra1+, which gives check.")
    }

    @Test func checkmateTakesPriorityOverDescribingACapture() throws {
        let fen = "3qk3/8/8/8/8/4n3/3PPP2/3QKB2 w - - 0 1"
        #expect(try lesson(["f2e3", "d8h4"], best: ["d2d3"], fen: fen, history: "1.fxe3 Qh4# 0-1") ==
                "After fxe3, Qh4# is checkmate.")
    }

    @Test func missedMatePrecedesAnOpposingPromotion() throws {
        let fen = "6k1/5ppp/8/8/8/8/3p4/4R1K1 w - - 0 1"
        #expect(try lesson(["e1f1", "d2d1q"], best: ["e1e8"], fen: fen, history: "1.Re8# 1-0")
                == "You missed checkmate with Re8#.")
    }

    @Test func aMissedCheckIncludesItsProvenFollowUpOnly() throws {
        for (fen, history, played, best, miss, check, reply, take) in [
            ("6k1/8/8/8/4N1r1/8/7P/K7 w - - 0 1", "1.Nf6+ Kh8 2.Nxg4 1-0",
             "h2h4", ["e4f6", "g8h8", "f6g4"], "h4", "Nf6+", "Kh8", "Nxg4"),
            ("k7/7p/8/4n1R1/8/8/8/6K1 b - - 0 1", "1...Nf3+ 2.Kh1 Nxg5 0-1",
             "h7h5", ["e5f3", "g1h1", "f3g5"], "h5", "Nf3+", "Kh1", "Nxg5")
        ] {
            #expect(try lesson([played], best: best, fen: fen, history: history, witnessed: true) ==
                    "\(miss) misses \(check). After \(reply), \(take) takes the rook.")
            #expect(try lesson([played], best: [best[0]], fen: fen, history: history, witnessed: true) ==
                    "You missed \(check), which gives check.")
        }
    }

    @Test func stopsAtTheThirdPlyOfEitherLine() throws {
        let capture = ["e2e4", "d7d5", "g1f3", "d5e4", "d2d3", "e4f3"]
        #expect(try lesson(capture, best: ["d2d4"]) == "After e4, your opponent’s best reply is d5.")
        #expect(try lesson(["e2e4", "e7e5", "f2f4", "d8h4"], best: ["d2d4"]) ==
                "After e4, your opponent’s best reply is e5.")
        #expect(try lesson(["f1e1", "d3d2", "e1f1", "d2d1q"], best: ["f1a1"],
                           fen: "7k/8/8/8/8/3p4/8/5RK1 w - - 0 1", history: "1.Re1 d2 2.Rf1 d1=Q 0-1") ==
                "After Re1, your opponent’s best reply is d2.")
        #expect(try lesson(["d2d4", "g8f6"], best: ["e2e4", "a7a6", "h2h3", "f7f5", "e4f5"]) ==
                "After d4, your opponent’s best reply is Nf6.")
        #expect(try lesson(["d2d4"], best: ["e2e4", "f7f5", "e4f5"]) ==
                "You missed e4, setting up exf5, which takes the pawn in this line.")
        #expect(try lesson(["d2d4"], best: ["e2e4", "d7d5"]) == nil)
        #expect(try lesson(capture, best: ["d2d4"], stable: false) == nil)
        #expect(try lesson(capture + ["f3f7"], best: ["d2d4"]) == nil)
    }

    @Test func aLaterPayoffDoesNotReplaceTheReplyWithTacticArrows() throws {
        let text = """
        [SetUp "1"]
        [FEN "4k3/7p/8/4n3/8/8/7P/R6K w - - 0 1"]

        1.Rb1 h6 1-0
        """
        let game = try #require(PGN.parse(Data(text.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 0)
        let decision = try #require(Decision(exercise, library: [item]))
        let best = ["a1e1", "h7h6", "h2h3", "h6h5", "e1e5"]
        let played = game.moves.map(\.uci)
        let result = Assessment(best: best[0], bestLine: best, playedLine: played, verdict: "Miss",
                                detail: "", stable: true, grade: .miss,
                                witness: SearchWitness(discovery: best[0], best: best, played: played))
        let history = try decision.replayLine()
        try #require(TacticalOpportunity.confirmed(.pin, history: history, assessment: result)?.capture == 4)
        let facts = try #require(MoveExplanation(history: history, assessment: result))
        let pin = try #require(PracticeLesson.reason(facts, through: 5))
        #expect(pin.contains("pins") && !pin.contains("Check whether"))
        #expect(PracticeLesson.reason(facts, through: 5, afterMiss: true) ==
                pin + " Check whether the pinned piece can take the attacker.")
        let answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: played[0], san: "Rb1",
                             assessment: result)
        #expect(PracticeLesson.tactic(for: answer, decision: decision, analyses: [:]) == nil)
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:]) ==
                "After Rb1, your opponent’s best reply is h6.")
    }

    @Test func queenTradesAreNeitherLossesNorMissedGains() throws {
        let fen = "3qk3/8/8/8/8/8/8/3QK3 w - - 0 1"
        let game = "1.Qxd8+ Kxd8 1/2-1/2"
        let trade = ["d1d8", "e8d8"]
        #expect(try lesson(trade, best: ["e1f2"], fen: fen, history: game, witnessed: true) ==
                "After Qxd8+ takes the queen, your opponent’s best reply is Kxd8.")
        #expect(try lesson(["e1e2", "d8d1", "e2d1"], best: trade, fen: fen, history: game) ==
                "After Ke2, your opponent’s best reply is Qxd1+.")
        #expect(try lesson(["e1f2"], best: trade, fen: fen, history: game) == nil)
    }

    @Test func recapturesCountEvenAcrossSquaresOrBeyondATruncatedLine() throws {
        let fen = "1r5k/8/8/8/8/qQ6/8/R5K1 w - - 0 1"
        #expect(try lesson(["g1f1", "b8b3", "a1a3"], best: ["g1h1"], fen: fen,
                           history: "1.Kf1 Rxb3 2.Rxa3 1-0", witnessed: true) ==
                "After Kf1, your opponent’s best reply is Rxb3.")
        // Black can answer exd5 with Qxd5, even when the saved line stops.
        #expect(try lesson(["d2d4", "g8f6"], best: ["e2e4", "d7d5", "e4d5"]) ==
                "After d4, your opponent’s best reply is Nf6.")
        // A later refund still matters when the original capture is in range.
        #expect(try lesson(["d2d4", "g8f6"], best: ["e2e4", "f7f5", "e4f5", "d7d5", "a2a3", "c8f5"]) ==
                "After d4, your opponent’s best reply is Nf6.")
    }

    @Test func queenForRookStillCostsMaterialAfterRecapture() throws {
        #expect(try lesson(["e1e2", "d8d1", "e2d1"], best: ["e1f2"],
                           fen: "3rk3/8/8/8/8/8/8/3QK3 w - - 0 1", history: "1.Ke2 Rxd1 2.Kxd1 0-1") ==
                "Ke2 allows Rxd1, which takes the queen.")
        #expect(try lesson(["e1f2", "e8f7"], best: ["d1d8", "e8d8"],
                           fen: "3qk3/8/8/8/8/8/8/3RK3 w - - 0 1", history: "1.Rxd8+ Kxd8 1-0") ==
                "You missed Rxd8+, which takes the queen with check.")
    }

    @Test func usesTheActualMissedTurnInACombination() throws {
        let exercise = Exercise.sample("sample-03")
        let decision = try #require(Decision(exercise, library: [LibraryGame]()))
        let line = ["d5e7", "g8h8", "e7c8"]
        let plan = try #require(PuzzlePlan(root: decision.position, best: line, earlier: line))
        var run = PuzzleRun(line: line, ply: 2)
        run.pending = "e7d5"
        let puzzle = PuzzleResult(run: run, plan: plan, root: decision.position, retry: false)
        var answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: line[0], san: "Nd5", puzzle: puzzle)
        answer.assessment = Assessment(best: line[0], bestLine: line, playedLine: puzzle.moves,
                                       verdict: "", detail: "", stable: true, grade: .miss)
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:]) ==
                "You missed Nxc8, which takes the queen.")
    }

    @Test func namesAnUnderpromotion() throws {
        let exercise = Exercise.sample("sample-11")
        let decision = try #require(Decision(exercise, library: [LibraryGame]()))
        let result = Assessment(best: "c7c8r", bestLine: ["c7c8r"], playedLine: ["c7c8q"],
                                verdict: "", detail: "", stable: true, grade: .miss)
        let answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: "c7c8q", san: "c8=Q", assessment: result)
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:]) ==
                "You missed c8=R, which promotes to a rook.")
    }
}

extension PracticeLessonTests {
    @Test func aRevealedCombinationFollowsTheBoardInBothDirections() {
        let moves = ["d5e7", "g8h8", "e7c8"]
        for (step, ply) in [0, 0, 2, 2].enumerated() {
            #expect(PracticeLesson.turn(in: moves, step: step, revealed: true) == ply)
            #expect(PracticeLesson.turn(in: moves, step: step, revealed: false) == nil)
        }
        #expect(PracticeLesson.turn(in: [], step: 0, revealed: true) == nil)
        #expect(PracticeLesson.turn(in: moves, step: -1, revealed: true) == nil)
        #expect(PracticeLesson.turn(in: moves, step: 4, revealed: true) == nil)
        #expect(PracticeLesson.turn(in: nil, step: 4, revealed: true) == 0)
    }

    @Test func personalCombinationUsesOnlyTheSelectedTurnAndBranch() throws {
        let exercise = Exercise.sample("sample-03")
        let decision = try #require(Decision(exercise, library: [LibraryGame]()))
        let moves = ["d5e7", "g8h8", "e7c8"]
        let plan = try #require(PuzzlePlan(root: decision.position, best: moves, earlier: moves))
        var run = PuzzleRun(line: moves, ply: 2)
        run.pending = "e7g6"
        let puzzle = PuzzleResult(run: run, plan: plan, root: decision.position, retry: false)
        let result = Assessment(best: moves[0], bestLine: moves, playedLine: puzzle.moves,
                                verdict: "", detail: "", stable: true, grade: .sound)
        let answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: moves[0], san: "Ne7+",
                             assessment: result, puzzle: puzzle)
        let choice = try #require(PracticeLesson.idea(for: answer, decision: decision, analyses: [:]))
        #expect(choice.contains("Ng6+") && !choice.contains("Nxc8"))
        let capture = PracticeLesson.idea(for: answer, decision: decision, analyses: [:], at: 2, showingSolution: true)
        #expect(capture == "Nxc8 takes the queen.")
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:], at: 0, showingSolution: true) ==
                "Ne7+ forks the king on g8 and the queen on c8. After Kh8, Nxc8 takes the queen.")
        for ply in [-2, 1, 4] {
            #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:], at: ply) == nil)
        }
    }

    @Test func aPublishedLineNeverBorrowsTheRootMotifForALaterMoveOrDifferentBranch() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ReferencePuzzleStore(file: file, includeStarters: true)
        let rows = try await store.starterPuzzles().values
        for id in ["00DPI", "01yqP"] {
            let row = try #require(rows.first { $0.puzzle.origins[0].label.hasSuffix(id) })
            let moves = try #require(row.solution)
            let frames = try #require(row.puzzle.board.replay(moves))
            let first = try #require(PracticeLesson.idea(for: row.puzzle, published: moves, at: 0, checked: nil))
            let later = try #require(PracticeLesson.idea(for: row.puzzle, published: moves, at: 2, checked: nil))
            #expect(first.contains(frames[0].san))
            #expect(later.contains(frames[2].san) && !later.contains("fork"))
            #expect(PracticeLesson.idea(for: row.puzzle, published: moves, at: 1, checked: nil) == nil)
            #expect(PracticeLesson.idea(for: row.puzzle, published: moves, at: 4, checked: nil) == nil)
            guard id == "00DPI" else { continue }
            let puzzle = row.puzzle
            let move = ["d1d4"]
            let observed = "Rxd4 takes the pawn."
            #expect(PracticeLesson.idea(for: puzzle, published: move, at: 0, checked: nil) == observed)
            #expect(PracticeLesson.idea(for: puzzle, published: moves + ["a1a2"], at: 0, checked: nil) == nil)
            let other = Assessment(best: moves[0], bestLine: moves, playedLine: move,
                                   verdict: "", detail: "", stable: true, grade: .sound)
            #expect(PracticeLesson.idea(for: puzzle, published: nil, at: 0, checked: other) == observed)
            let unstable = Assessment(best: moves[0], bestLine: moves, playedLine: move,
                                      verdict: "", detail: "", stable: false)
            #expect(PracticeLesson.idea(for: puzzle, published: nil, at: 0, checked: unstable) == nil)
            let abandoned = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return PracticeLesson.idea(for: puzzle, published: moves, at: 0, checked: nil)
            }
            #expect(await abandoned.value == nil)
        }
    }
}
