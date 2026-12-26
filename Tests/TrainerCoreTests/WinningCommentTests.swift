import Foundation
import Testing
@testable import TrainerCore

struct WinningCommentTests {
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
