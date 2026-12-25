import Testing
import TrainerCore
@testable import Blunderstudy

struct WhyNotTests {
    @Test func solvedLineStartsAtFirstChoiceAndFollowsReplayOnEitherSideOfAReply() throws {
        let root = try LabLine(start: Position()).continuing(["e2e4"])
        let moves = ["e7e5", "g1f3", "b8c6", "f1c4", "g8f6"]
        func solved(_ step: Int) throws -> WhyNotQuestion {
            try #require(WhyNotQuestion.after(line: root, solution: moves, ply: 4, revealed: true,
                                              replayStep: step, solved: true))
        }
        let question = try solved(5)
        #expect(question.turns.map(\.label) == ["1. e5", "2. Nc6", "3. Nf6"])
        #expect(question.line.moves.map(\.uci) == ["e2e4"])
        for turn in question.turns {
            let selected = question.choosing(turn.id)
            #expect(selected.side == .black)
            #expect(selected.line.moves.map(\.uci) == ["e2e4"] + Array(moves.prefix(turn.ply)))
            #expect(selected.best.uci == moves[turn.ply])
        }
        #expect(try solved(2).selected.ply == 2)
        #expect(try solved(3).selected.ply == 2)
        let miss = WhyNotQuestion.after(line: root, solution: moves, ply: 2, revealed: true, replayStep: 5)
        #expect(miss?.selected.ply == 2)
        #expect(WhyNotQuestion.after(line: root, solution: moves, ply: 4, revealed: false, replayStep: 5) == nil)
        #expect(WhyNotQuestion.after(line: root, solution: moves, ply: 0, revealed: true)?.turns.count == 1)
    }

    @Test func aForcedTurnDoesNotBlockTheOtherChoices() throws {
        let root = try LabLine(start: Position(fen: "r7/8/8/8/8/2k5/8/K7 w - - 0 1"))
        let moves = ["a1b1", "a8d8", "b1c1"]
        #expect(WhyNotQuestion.after(line: root, solution: moves, ply: 0, revealed: true) == nil)
        let question = try #require(WhyNotQuestion.after(line: root, solution: moves, ply: 2,
                                                         revealed: true, replayStep: 3, solved: true))
        #expect(question.turns.map(\.ply) == [2])
        #expect(question.best.uci == "b1c1")
    }

    @Test func twoPawnsCanCaptureTheSamePiece() throws {
        let board = try Position(fen: "4k3/8/8/3n4/2P1P3/8/8/4K3 w - - 0 1")
        let line = try LabLine(start: board)
        let question = try #require(WhyNotQuestion.after(line: line, solution: ["e4d5"], ply: 0, revealed: true))
        #expect(question.otherCaptures.map(board.san) == ["cxd5"])
        #expect(question.best.uci == "e4d5")
        #expect(WhyNotQuestion.after(line: line, solution: ["e4d5"], ply: 0, revealed: false) == nil)
    }

    @Test func preservesHistoryAtTheSecondDecision() throws {
        let line = try LabLine(start: Position()).continuing(["e2e4"])
        let moves = ["e7e5", "g1f3", "b8c6"]
        let question = try #require(WhyNotQuestion.after(line: line, solution: moves, ply: 2, revealed: true))
        #expect(question.line.moves.map(\.uci) == ["e2e4", "e7e5", "g1f3"])
        #expect(question.best.uci == "b8c6")
        #expect(question.side == .black)
        let miss = PreviousPuzzle(root: line, played: ["e7e5", "g1f3", "g8f6"], solution: moves)
        #expect(miss.decisionPly == 2)
        #expect(PreviousPuzzle(root: line, played: moves, solution: moves).decisionPly == 2)
        #expect(question.otherCaptures.isEmpty)
        for ply in [-1, 1, 4] {
            #expect(WhyNotQuestion.after(line: line, solution: moves, ply: ply, revealed: true) == nil)
        }
        #expect(WhyNotQuestion.after(line: line, solution: ["e2e4"], ply: 0, revealed: true) == nil)
    }

    @Test func promotionsPreserveThePieceChoice() throws {
        let board = try Position(fen: "1r2k3/P1P5/8/8/8/8/8/4K3 w - - 0 1")
        let line = try LabLine(start: board)
        let question = try #require(WhyNotQuestion.after(line: line, solution: ["a7b8q"], ply: 0, revealed: true))
        #expect(Set(question.otherCaptures.map(\.uci)) == ["c7b8q", "c7b8n", "c7b8r", "c7b8b"])
        #expect(try line.continuing(["c7b8n"]).board.pieces[57] == "N")
    }

    @Test func comparisonArrowsStayDistinctFromEachOtherAndManualMarks() {
        for ink in BoardAnnotations.Ink.allCases {
            let solution = ink.comparisonReply(bestLine: true)
            let alternative = ink.comparisonReply(bestLine: false)
            #expect(solution != alternative)
            #expect(solution != ink && alternative != ink)
        }
    }

    @Test func replyArrowFollowsOnlyTheSelectedLineAndPly() throws {
        let line = try LabLine(start: Position()).continuing(["f2f3", "e7e5"])
        let best = ["e2e4", "g8f6"]
        let other = ["g2g4", "d8h4"]
        func show(_ moves: [String], _ step: Int) -> WhyNotReplay {
            WhyNotReplay(position: line.board, moves: moves, step: step)
        }
        #expect(show(other, 1).arrows.map(\.uci) == ["d8h4"])
        #expect(show(other, 2).replay.label.contains("Qh4#"))
        #expect(show(other, 2).arrows.isEmpty)
        #expect(show(best, 1).arrows.map(\.uci) == ["g8f6"])
        #expect(show(best, 0).replay.position == line.board)
        #expect(show(best, 0).arrows.isEmpty)
        #expect(show(["e2e4"], 1).arrows.isEmpty)
    }
}
