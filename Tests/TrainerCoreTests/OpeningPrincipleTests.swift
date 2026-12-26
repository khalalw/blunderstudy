import Foundation
import Testing
@testable import TrainerCore

struct OpeningPrincipleTests {
    private func note(_ sequence: String) throws -> String? {
        var board = Position(), history = [Move]()
        let moves = sequence.split(separator: " ")
        for token in moves.dropLast() {
            let step = try #require(board.parse(String(token)))
            history.append(step)
            board = board.playing(step)
        }
        let last = try #require(moves.last)
        let move = try #require(board.parse(String(last)))
        return MoveComment(before: board, move: move, after: board.playing(move)).openingPrinciple(history: history)
    }

    @Test func developmentAttacksTheQueenOnBothSides() throws {
        #expect(try note("e4 d5 exd5 Qxd5") == "Qxd5 lets White develop the knight and attack the queen with Nc3.")
        #expect(try note("e4 d5 exd5 Qxd5 Nc3") == "Nc3 develops the knight and attacks the queen on d5.")
        #expect(try note("d4 e5 e3 exd4 Qxd4") == "Qxd4 lets Black develop the knight and attack the queen with Nc6.")
        #expect(try note("d4 e5 e3 exd4 Qxd4 Nc6") == "Nc6 develops the knight and attacks the queen on d4.")
    }

    @Test func queenChaseUsesLegalAndSafeAttackers() throws {
        #expect(try note("e4 e6 Nc3 Ne7 Qh5") == "Qh5 lets Black attack the queen with g6.")
        #expect(try note("e4 e5 Bc4 Nc6 Qh5")?.contains("Nf6") != true) // Qxf7#
        #expect(try note("e4 e5 Nc3 Nf6 Qh5") == nil) // already attacked
        #expect(try note("e4 e5 Nf3") == nil)
    }

    @Test func repeatNeedsTheSamePieceAndAnotherUnmovedMinor() throws {
        #expect(try note("Nf3 d5 Ng1") == "Ng1 moves the knight again while the knight on b1 has yet to move.")
        #expect(try note("d4 Nf6 c4 Ng8") == "Ng8 moves the knight again while the knight on b8 has yet to move.")
        #expect(try note("Nf3 d5 Nc3") == nil)
        #expect(try note("d4 Nf6 c4 Nc6") == nil)
    }

    @Test func concreteDevelopmentCountsAndCastlingHistory() throws {
        #expect(try note("a3 Nf6 h3 Nc6 b3")?.contains("4 minor pieces") == true)
        #expect(try note("Nf3 a6 Nc3 h6")?.contains("4 minor pieces") == true)
        #expect(try note("e4 e5 Nf3 Nc6 Bc4 Nf6 O-O a6") ==
                "a6 leaves Black’s king on e8 while White has already castled.")
        #expect(try note("e4 e5 Nf3 Nf6 Nc3 Bc5 a3 O-O b3") ==
                "b3 leaves White’s king on e1 while Black has already castled.")
        #expect(try note("e4 e5 Nf3 Nc6 Bc4 Nf6 a3 a6") == nil)
    }

    @Test func nameALegalCaptureBeforeCountingDevelopment() throws {
        #expect(try note("d4 a6 Bh6")?.contains("take the bishop") == true)
        #expect(try note("a3 d5 a4 Bh3")?.contains("take the bishop") == true)
        #expect(try note("d4 e5 Be3") == nil)
        #expect(try note("e4 d5 a3 Be6") == nil)
    }

    @Test func aCountercaptureElsewhereCanRefuteTheChaseOrCapture() throws {
        #expect(try note("e4 e5 Nc3 Ne7 Qh5") == nil) // g6 allows Qxe5
        #expect(try note("d4 e5 Bh6") == nil) // gxh6 allows dxe5
        #expect(try note("e4 d5 a3 Bh3") == nil) // gxh3 allows exd5
        // The apparent chaser allows Qxh1 or an en passant capture.
        #expect(try note("b4 d5 e4 Bh3 Ne2 e5 exd5 Bxb4 Nd4 exd4 g4 Qxd5") == nil)
        // Taking the minor piece would leave a queen or rook exposed.
        #expect(try note("Nc3 Nf6 e4 d5 d4 Bg4 Ba6 Nxe4 Nxd5 e5 Bg5 exd4 c4 Bxd1 h4 Bd6 Bf6 Nxa6 Nc3") == nil)
        #expect(try note("Nf3 d5 d4 Bg4 Ne5 Qd6 Nc3 Nd7 Bg5 f6 Nxd5 Nxe5 e4 Qxd5 b4 Bxd1 Bc4") == nil)
        #expect(try note("Nh3 Nf6 b4 Nd5 d4 b6 Bh6 e5 Bxg7 e4 Nc3") == nil)
    }

    @Test func revealedSolutionsKeepPositiveOpeningObservations() throws {
        let moves = ["e2e4", "d7d5", "e4d5", "d8d5", "b1c3"]
        let steps = try #require(Position().replay(moves))
        let history = try LabLine(start: Position(), moves: steps.dropLast().map(\.move))
        let result = Assessment(best: "b1c3", bestLine: ["b1c3"], playedLine: ["b1c3"], verdict: "", detail: "",
                                stable: true, grade: .sound,
                                witness: SearchWitness(discovery: "b1c3", best: ["b1c3"], played: ["b1c3"]))
        let facts = try #require(MoveExplanation(history: history, assessment: result))
        let text = try #require(PracticeLesson.reason(facts, through: 1))
        #expect(text.contains("attacks the queen on d5"))
        #expect(PracticeLesson.line(from: Position(), moves: moves, at: 4) == text)
    }

    @Test func openingWarningsStayOffSolutionsAndHighlyRatedMoves() throws {
        for (pgn, alternative, warning) in [
            ("1.Nf3 d5 2.Ng1 1/2-1/2", "d2d4", "has yet to move"),
            ("1.a3 Nf6 2.h3 Nc6 3.b3 1/2-1/2", "d2d4", "still to develop"),
            ("1.e4 e5 2.Nf3 Nc6 3.Bc4 Nf6 4.O-O a6 1/2-1/2", "f8c5", "leaves Black’s king"),
            ("1.e4 d5 2.exd5 Qxd5 1/2-1/2", "g8f6", "lets White")
        ] {
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let ply = game.moves.count - 1
            let history = try LabLine(start: Position(), moves: Array(game.moves.dropLast()))
            let item = LibraryGame(game: game, side: history.board.turn, imported: .distantPast)
            let move = game.moves[ply]
            let lesson = PracticeLesson.line(from: history.board, moves: [move.uci], history: history)
            #expect(lesson?.contains(warning) != true)
            #expect(game.reviewExplanation(at: ply, analysis: nil)?.contains(warning) == true)

            func trial(_ move: Move, cp: Int) throws -> MixedTrial {
                let line = try #require(SearchLine("info depth 18 score cp \(cp) wdl 50 900 50 pv \(move.uci)"))
                return MixedTrial(move: move, early: line, late: line)
            }
            let played = try trial(move, cp: 0)
            let other = try #require(history.board.parse(alternative))
            for (best, mark) in [(played, MoveQuality.best), (try trial(other, cp: 10), .excellent),
                                 (try trial(other, cp: 30), .good)] {
                let result = played.assessment(against: best)
                var job = GameAnalysis(item)
                try job.record(.init(assessment: result, engine: "Fixture", checked: .distantPast), at: ply, in: item)
                #expect(game.quality(at: ply, analysis: job) == mark)
                let text = try #require(game.reviewExplanation(at: ply, analysis: job))
                #expect(text.contains(warning) == (mark == .good))
                let facts = try #require(MoveExplanation(history: history, assessment: result, usePlayed: true))
                #expect(PracticeLesson.reason(facts, through: 1)?.contains(warning) != true)
            }
        }
    }
}
