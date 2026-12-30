import Foundation
import Testing
@testable import TrainerCore

struct WinningCommentTests {
    private let pinSetup = "4k2r/5ppp/3p4/4p3/8/8/5PPP/4R1K1 w k - 0 1"
    private let pin = "f4 attacks the e5 pawn. That pawn can’t take on f4 because the rook on e1 pins it to the king."
    private let attack = "f4 attacks the pinned pawn on e5, which can’t take on f4."

    @Test func takingTheAttackerCanOpenALineToMate() throws {
        let board = try Position(fen: "5rk1/6p1/8/4P3/5B2/6Pq/3Q3P/R4R1K b - - 0 1")
        let idea = "g5 attacks the bishop on f4. Taking with Bxg5 opens the f-file for Rxf1+. " +
            "White must play Rxf1, allowing Qxf1#. The bishop’s only other move, Be3, also allows Rxf1+."
        let trade = ["g7g5", "e5e6", "g5f4", "g3f4"]
        let mate = ["g7g5", "f4g5", "f8f1", "a1f1", "h3f1"]
        for line in [["g7g5"], trade, mate] {
            #expect(PracticeLesson.line(from: board, moves: line) == idea)
        }
        let result = Assessment(best: "g7g5", bestLine: trade, playedLine: trade, verdict: "", detail: "",
                                stable: true, grade: .sound,
                                witness: SearchWitness(discovery: "g7g5", best: trade, played: trade))
        let facts = try #require(MoveExplanation(history: LabLine(start: board), assessment: result))
        #expect(PracticeLesson.reason(facts, through: trade.count) == idea)
        // Interposing with the bishop is a legal defense on the other branch.
        let other = try #require(board.replay(["g7g5", "f4e3", "f8f1"])?.last?.position)
        #expect(other.parse("Bg1") != nil)
    }

    @Test(arguments: [
        ("5rk1/6p1/8/4P3/5B1P/6Pq/3Q3P/R4R1K", "h4g5", 1),
        ("5rk1/6p1/8/4P3/4NB2/6Pq/3Q3P/R4R1K", "e4g5", 1),
        ("5rk1/6p1/8/4P2P/5B2/6Pq/3Q3P/R4R1K", "h5g6", 1), // En passant.
        ("5rk1/6pp/8/4P2P/5B2/6Pq/3Q3P/R4R1K", "h5g6", 0) // ...hxg6 trades evenly.
    ])
    func anotherCaptureCanRefuteTheBishopTrap(_ setup: String, _ reply: String, _ gain: Int) throws {
        let board = try Position(fen: "\(setup) b - - 0 1")
        let move = try #require(board.parse("g5"))
        let after = board.playing(move)
        let take = try #require(after.parse(reply))
        #expect(after.captureFact(take)?.gain == gain)
        // The bishop capture still leads to mate in every position.
        #expect(after.replay(["f4g5", "f8f1", "a1f1", "h3f1"])?.last?.san == "Qxf1#")
        let idea = MoveComment(before: board, move: move, after: after).matingClearance()
        #expect((idea != nil) == (gain == 0))
    }

    @Test func theMateNeedsAForcedReplyAndAnActualFinish() throws {
        for fen in [
            "5rk1/6p1/8/4P3/5B2/6Pq/3QN2P/R4R1K b - - 0 1", // Ng1 can also block.
            "5rk1/6p1/8/4P3/5B2/6P1/3Q3P/R4R1K b - - 0 1"
        ] {
            let board = try Position(fen: fen)
            let move = try #require(board.parse("g5"))
            let note = MoveComment(before: board, move: move, after: board.playing(move))
            #expect(note.matingClearance() == nil)
        }
    }

    @Test func anotherBishopMoveNeedsItsOwnCheckAndFinish() throws {
        // Here Be3 gives check, so Black can't reply with Rxf1+.
        let escape = try Position(fen: "5r2/6p1/8/2k1P3/5B2/6Pq/3Q3P/R4R1K b - - 0 1")
        let short = try #require(PracticeLesson.line(from: escape, moves: ["g7g5"]))
        #expect(short.contains("Qxf1#") && !short.contains("Be3"))

        // This line ends in a different mate, with the d4 bishop guarding g1.
        let board = try Position(fen: "5rk1/6p1/8/4P3/3b1B2/6Pq/3Q3P/R4R1K b - - 0 1")
        let moves = ["g7g5", "f4e3", "f8f1", "a1f1", "h3f1", "e3g1", "f1g1"]
        #expect(PracticeLesson.line(from: board, moves: moves) == "In this line, g5 sets up mate with Qxg1#.")
    }

    @Test func theCaptureMustMatchBothTheAttackerAndThePinnedPiece() throws {
        let board = try Position(fen: pinSetup)
        for (moves, expected) in [
            (["f2f4"], pin),
            (["f2f4", "e8g8"], pin),
            (["f2f4", "e8g8", "e1e5"], pin), // The rook captures instead.
            (["f2f4", "g7g5", "f4g5"], pin), // The pawn takes a different target.
            (["f2f4", "e8g8", "f4e5"], "\(attack) After O-O, fxe5 takes the pawn."),
            (["f2f4", "e8g8", "f4e5", "d6e5"], "\(attack) After O-O, fxe5 takes the pawn. dxe5 takes back.")
        ] {
            #expect(PracticeLesson.line(from: board, moves: moves) == expected)
        }
        // A legal push along the file does not make the diagonal capture legal.
        let move = try #require(board.parse("f4"))
        #expect(board.playing(move).parse("e4") != nil)
    }

    @Test func twoPinnedTargetsFollowTheDisplayedCapture() throws {
        let board = try Position(fen: "8/8/5k2/4p1p1/3B3B/8/5P2/K7 w - - 0 1")
        for (reply, target) in [("f6e7", "e5"), ("f6g7", "g5")] {
            let text = try #require(PracticeLesson.line(from: board, moves: ["f2f4", reply, "f4\(target)"]))
            #expect(text.contains("pinned pawn on \(target)") && text.contains("fx\(target)"))
        }
    }

    @Test func aVerifiedQueenCaptureOutranksAnUnrelatedPin() throws {
        let board = try Position(fen: "4k3/p7/8/4p1q1/8/6P1/5P1P/4R2K w - - 0 1")
        let line = ["f2f4", "a7a6", "f4g5"]
        let result = Assessment(best: "f2f4", bestLine: line, playedLine: line, verdict: "", detail: "",
                                stable: true, grade: .sound,
                                witness: SearchWitness(discovery: "f2f4", best: line, played: line))
        let facts = try #require(MoveExplanation(history: LabLine(start: board), assessment: result))
        let note = MoveComment(before: board, move: facts.best.first.move, after: facts.best.first.position)
        #expect(!note.exploitedPins.isEmpty)
        for text in [note.winningIdea(facts), PracticeLesson.reason(facts, through: 3)] {
            #expect(text?.contains("fxg5") == true && text?.contains("pin") == false)
        }
    }

    @Test func revealedPinUsesTheSelectedBranchAndNeverTruncatesAKnownTrade() throws {
        let board = try Position(fen: pinSetup)
        let shown = ["f2f4", "e8g8", "f4e5", "d6e5"]
        let payoff = "\(attack) After O-O, fxe5 takes the pawn. dxe5 takes back."
        let move = try #require(board.parse("f4"))
        let note = MoveComment(before: board, move: move, after: board.playing(move))
        for early in [["f2f4", "e8d7"], Array(shown.prefix(3)), shown] {
            let result = Assessment(best: "f2f4", bestLine: shown, playedLine: shown, verdict: "", detail: "",
                                    stable: true, grade: .sound,
                                    witness: SearchWitness(discovery: "f2f4", best: early, played: early))
            let facts = try #require(MoveExplanation(history: LabLine(start: board), assessment: result))
            for visible in 1...3 {
                #expect(PracticeLesson.reason(facts, through: visible) == pin)
            }
            #expect(PracticeLesson.reason(facts, through: 4) == payoff)
            #expect(note.winningIdea(facts) == (early == shown ? payoff : pin))
        }
    }

    @Test func reviewNamesOnlyTheRecordedContinuationAndHonorsRefutations() throws {
        for (line, expected) in [
            ("1.f4", pin),
            ("1.f4 O-O 2.Rxe5", pin),
            ("1.f4 O-O 2.fxe5 dxe5", "\(attack) In the game, fxe5 took the pawn after O-O. dxe5 took back.")
        ] {
            let pgn = "[SetUp \"1\"]\n[FEN \"\(pinSetup)\"]\n\n\(line) 1/2-1/2"
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            #expect(game.reviewExplanation(at: 0, analysis: nil) == expected)
            let item = LibraryGame(game: game, side: .white, imported: .distantPast)
            var job = GameAnalysis(item)
            let incomplete = Assessment(best: "f2f4", bestLine: ["f2f4"], playedLine: ["f2f4", "e8d7"],
                                        verdict: "", detail: "", stable: false)
            try job.record(.init(assessment: incomplete, engine: "Fixture", checked: .distantPast), at: 0, in: item)
            #expect(game.reviewNote(at: 0, analysis: job, inReport: true)?.text == expected)
            let take = try #require(game.positions[1].afterPass?.parse("fxe5"))
            let refuted = game.reviewNote(at: 0, analysis: nil, inReport: true, refuted: [take])
            #expect(refuted?.text.contains("pin") == false)
        }
    }

    @Test(arguments: [
        ("4q2k/8/8/4p3/8/8/5PPP/4R1K1", "f4"),    // A relative pin permits exf4.
        ("4k3/8/8/4n3/8/8/5PPP/4R1K1", "f4"),    // A knight never attacks f4.
        ("4k3/8/8/4p1p1/8/8/5PPP/4R1K1", "f4"),  // Another pawn can take.
        ("4k3/8/8/4p3/6p1/8/5P1P/4R1K1", "f4"),  // No g2 pawn to recapture after en passant.
        ("7k/8/8/2B1b3/8/8/8/B5K1", "Bcd4")      // The bishop can take along the diagonal.
    ])
    func anIncidentalPinMustNotExplainTheMoveInEitherView(_ setup: String, _ san: String) throws {
        let pgn = "[SetUp \"1\"]\n[FEN \"\(setup) w - - 0 1\"]\n\n1.\(san) 1/2-1/2"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let lesson = PracticeLesson.line(from: game.positions[0], moves: [game.moves[0].uci])
        let review = try #require(game.reviewExplanation(at: 0, analysis: nil))
        for text in [lesson ?? "", review] {
            #expect(!text.contains("can’t take") && !text.contains("pin"))
        }
    }

    @Test func enPassantRefutesAnApparentPawnForkInBothViews() throws {
        for (rank, line, fork) in [("6p1", "1.f4 gxf3", false), ("6p1", "1.f4", false), ("8", "1.f4", true)] {
            let fen = "k7/8/8/4r1r1/\(rank)/8/5P2/7K w - - 0 1"
            let pgn = "[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(line) 1/2-1/2"
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let lesson = PracticeLesson.line(from: game.positions[0], moves: game.moves.map(\.uci))
            let review = try #require(game.reviewExplanation(at: 0, analysis: nil))
            for text in [lesson ?? "", review] {
                #expect(text.contains("fork") == fork)
            }
            if game.moves.count == 2 {
                #expect(review == "In the game, f4 was met by gxf3, taking the pawn on f4 en passant.")
            }
        }
    }

    @Test func anEvenEnPassantReplyDoesNotHideThePin() throws {
        let pgn = """
        [SetUp "1"]
        [FEN "4k3/8/8/4p3/6p1/8/5PPP/4R1K1 w - - 0 1"]

        1.f4 1/2-1/2
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        #expect(PracticeLesson.line(from: game.positions[0], moves: ["f2f4"]) == pin)
        #expect(game.reviewExplanation(at: 0, analysis: nil) == pin)
    }

    @Test func aPinnedKnightOnlyExplainsTheBranchThatAttacksIt() throws {
        let pgn = "[SetUp \"1\"]\n[FEN \"4k3/8/8/4n3/8/8/5P2/4R1NK w - - 0 1\"]\n\n1.Nf3 1-0"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let decision = try #require(Decision(.game(item.id, 0), library: [item]))
        let knight = "Nf3 attacks the e5 knight. That knight can’t take on f3 because the rook on e1 pins it to the king."
        #expect(game.reviewExplanation(at: 0, analysis: nil) == knight)
        let assessment = Assessment(best: "g1f3", bestLine: ["g1f3"], playedLine: ["f2f4"],
                                    verdict: "", detail: "", stable: true, grade: .sound,
                                    witness: SearchWitness(discovery: "g1f3", best: ["g1f3"], played: ["f2f4"]))
        let answer = Attempt(id: UUID(), exercise: decision.exercise, submitted: .distantPast,
                             uci: "f2f4", san: "f4", assessment: assessment)
        let played = PracticeLesson.idea(for: answer, decision: decision, analyses: [:])
        #expect(played == PracticeLesson.line(from: decision.position, moves: ["f2f4"]))
        #expect(played?.contains("pin") != true)
        #expect(PracticeLesson.idea(for: answer, decision: decision, analyses: [:], showingSolution: true) == knight)
    }

    @Test func uncoveredAttacksAndDeflectionsNameTheRightPiece() throws {
        for (fen, uci, square) in [
            ("r1b2r2/ppp1Nppk/6qp/2Q1P2n/3n4/8/P4PPP/R1B1R1K1 w - - 2 19", "e7g6", "c5"),
            ("r1b1r1k1/p4ppp/8/3N4/2q1p2N/6QP/PPP1nPPK/R1B2R2 b - - 2 19", "e2g3", "c4")
        ] {
            let board = try Position(fen: fen)
            let move = try #require(board.parse(uci))
            let note = MoveComment(before: board, move: move, after: board.playing(move))
            #expect(note.doubleAttack?.contains("the queen on \(square) forks") == true)
        }
        let board = try Position(fen: "4rk2/pp1n1p2/3P3p/2p2p2/P7/2B3PP/5PK1/4R3 w - - 1 33")
        let pv = ["c3g7", "f8g7", "e1e8"]
        let result = Assessment(best: pv[0], bestLine: pv, playedLine: pv, verdict: "", detail: "",
                                stable: true, grade: .sound, witness: SearchWitness(discovery: pv[0], best: pv, played: pv))
        let facts = try #require(MoveExplanation(history: LabLine(start: board), assessment: result))
        let note = MoveComment(before: board, move: facts.best.first.move, after: facts.best.first.position)
        #expect(note.winningIdea(facts)?.contains("After Bg7+, Kxg7 moves the king away from f8") == true)
        #expect(note.winningIdea(facts, through: 2)?.contains("Rxe8") != true)
    }

    private func opera(_ ending: String) throws -> Game {
        let start = """
        1.e4 e5 2.Nf3 d6 3.d4 Bg4 4.dxe5 Bxf3 5.Qxf3 dxe5 6.Bc4 Nf6 7.Qb3 Qe7 8.Nc3 c6
        9.Bg5 b5 10.Nxb5
        """
        return try #require(PGN.parse(Data((start + " " + ending).utf8)).games.first)
    }

    @Test func acceptingAnOfferAndTheForcedFinishAreDifferentClaims() throws {
        let game = try opera("""
        cxb5 11.Bxb5+ Nbd7 12.O-O-O Rd8 13.Rxd7 Rxd7 14.Rd1 Qe6
        15.Bxd7+ Nxd7 16.Qb8+ Nxb8 17.Rd8# 1-0
        """)
        let offer = try #require(game.reviewExplanation(at: 18, analysis: nil))
        #expect(offer.contains("offers the knight") && offer.contains("In the game"))
        #expect(offer.contains("cxb5") && offer.contains("diagonal") && offer.contains("Bxb5+"))
        let finish = try #require(game.reviewExplanation(at: 30, analysis: nil))
        #expect(finish.contains("queen") && finish.contains("d7") && finish.contains("d-file") && finish.contains("Rd8#"))
        let different = try opera("Qb4+ 1-0")
        #expect(different.reviewExplanation(at: 18, analysis: nil)?.contains("cxb5") == false)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let mate = try #require(SearchLine("info depth 16 score mate 2 wdl 1000 0 0 pv b3b8 d7b8 d1d8"))
        let top = MixedTrial(move: game.moves[30], early: mate, late: mate)
        let result = top.assessment(against: top)
        let facts = try #require(MoveExplanation(history: LabLine(start: game.positions[30]), assessment: result))
        let note = MoveComment(before: game.positions[30], move: game.moves[30], after: game.positions[31])
        #expect(note.winningIdea(facts) == finish)
        #expect(note.winningIdea(facts, through: 1)?.contains("Rd8#") != true)
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .distantPast), at: 30, in: item)
        #expect(game.reviewExplanation(at: 30, analysis: job) == finish)
    }

    @Test func aSingleLineDoesNotImplyOnlyOneDefense() throws {
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g3 1-0".utf8)).games.first)
        let safe = try #require(SearchLine("info depth 14 score cp 5 wdl 50 900 50 pv g2g3"))
        let trial = MixedTrial(move: game.moves[2], early: safe, late: safe)
        var result = trial.assessment(against: trial)
        result.comparison = .init(gap: 320, floor: 1000, otherLine: ["g2g4", "d8h4"], sacrifice: false)
        let text = try #require(ReviewAction(game: game, index: 2, result: result).challenger)
        #expect(text.contains("Qh4#") && text.contains("g4") && !text.contains("only"))
        result.comparison = .init(gap: 320, floor: 1000, otherLine: ["g2g4"], sacrifice: false)
        #expect(ReviewAction(game: game, index: 2, result: result).challenger == nil)
    }
}
