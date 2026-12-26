import Foundation
import Testing
@testable import TrainerCore

struct StructureCommentTests {
    @Test func bothLinesMustShowTheNewCheckThroughThePawnSquare() throws {
        for (fen, best, played, check, other, square) in [
            ("6k1/8/3b4/8/8/8/4PP2/6K1 w - - 0 1", "e2e4", "f2f3", "d6c5", "d6b4", "f2"),
            ("6k1/4pp2/8/8/8/3B4/8/6K1 b - - 0 1", "e7e5", "f7f6", "d3c4", "d3b5", "f7")
        ] {
            let board = try Position(fen: fen)
            let history = try LabLine(start: board)
            func facts(_ early: String, _ reply: String) throws -> MoveExplanation {
                let witness = SearchWitness(discovery: best, best: [best], played: [played, early])
                let result = Assessment(best: best, bestLine: [best], playedLine: [played, reply],
                                        verdict: "", detail: "", stable: true, grade: .miss, witness: witness)
                return try #require(MoveExplanation(history: history, assessment: result))
            }
            let text = try #require(facts(check, check).mistakeReason)
            #expect(text.contains("opens the diagonal") && text.contains("keeps the pawn on \(square)"))
            #expect(try facts(other, check).exposedKing == nil)
            #expect(try facts(other, other).exposedKing == nil)
        }
    }

    @Test func solutionsSkipPawnWeaknessesAndARaceIsNotAShield() throws {
        let board = try Position(fen: "8/8/1p2Kp2/p4Pk1/1P6/P7/8/8 w - - 0 45")
        #expect(PracticeLesson.line(from: board, moves: ["b4a5"]) ==
                "bxa5 takes the pawn and leaves Black with an isolated pawn on b6.")
        #expect(PracticeLesson.line(from: board, moves: ["b4a5", "b6a5", "a3a4"]) == "bxa5 takes the pawn.")
        let race = try Position(fen: "7k/7p/8/8/8/8/P7/K7 w - - 0 40")
        for ply in [0, 2] {
            #expect(PracticeLesson.line(from: race, moves: ["a2a4", "h7h5", "a4a5"], at: ply)?.contains("passed pawn") == true)
        }
    }

    @Test func aSavedAlternativeSuppressesUnrelatedStructureJudgments() throws {
        for (fen, uci) in [
            ("6k1/8/8/8/8/4p3/3PP3/6K1 w - - 0 1", "d2e3"),
            ("6k1/3pp3/4P3/8/8/8/8/6K1 b - - 0 1", "d7e6")
        ] {
            let board = try Position(fen: fen)
            let capture = try #require(board.parse(uci))
            let note = MoveComment(before: board, move: capture, after: board.playing(capture))
            let structure = try #require(note.captureStructure)
            #expect(structure.contains("doubled"))
            let explanation = note.captureLead(structure)
            #expect(explanation.hasPrefix("\(note.san) takes the pawn and "))
            let lesson = try #require(PracticeLesson.line(from: board, moves: [uci]))
            #expect(lesson.hasPrefix("\(note.san) takes the pawn and ") && lesson.contains("passed pawn"))
            let pgn = "[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(note.san) 1/2-1/2"
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let better = try #require(board.legalMoves.first(where: { $0 != capture }))
            let result = Assessment(best: better.uci, bestLine: [better.uci], playedLine: [uci],
                                    verdict: "", detail: "", stable: true, grade: .sound)
            let plain = ReviewAction(game: game, index: 0, result: nil).text()
            #expect(plain == explanation)
            #expect(!ReviewAction(game: game, index: 0, result: result).text().contains("doubled"))
        }
    }
}
