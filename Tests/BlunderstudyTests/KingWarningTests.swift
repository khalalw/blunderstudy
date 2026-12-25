import Testing
import TrainerCore
@testable import Blunderstudy

struct KingWarningTests {
    @MainActor @Test(arguments: BoardPerspective.allCases)
    func captureEscapesCheckBeforeSmotheredMate(side: BoardPerspective) throws {
        let start = try Position(fen: "5r1k/6pp/4Q2N/8/8/q7/5PPP/6K1 w - - 0 1")
        let frames = try #require(start.replay(["e6g8", "f8g8", "h6f7"]))
        let boards = frames.map { ChessBoard(position: $0.position, side: side, highlight: $0.move) }
        #expect(frames[0].position.legalMoves.map(\.uci) == ["f8g8"])
        #expect(boards[0].warning?.mate == false)
        #expect(boards[0].warning?.label(at: 63) == ", in check")
        #expect(boards[0].warning?.label(at: 6) == "")
        #expect(boards[1].warning == nil)
        #expect(boards[2].warning?.square == 63)
        #expect(boards[2].warning?.mate == true)
        #expect(boards[2].warning?.label(at: 63) == ", checkmate")
        #expect(boards[2].warning?.winner == 6)
        #expect(boards[2].warning?.label(at: 6) == ", winner by checkmate")
        #expect(boards[2].warning?.label(at: 53) == "")
        #expect(ChessBoard(position: frames[2].position, side: side, showsCheck: false).warning == nil)
    }

    @Test func onlyBlockAndStalemateAreNotMate() throws {
        let block = try Position(fen: "R6k/6pp/7n/8/8/8/8/K7 b - - 0 1")
        #expect(block.legalMoves.map(\.uci) == ["h6g8"])
        #expect(KingWarning(block)?.mate == false)
        let stalemate = try Position(fen: "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1")
        #expect(stalemate.legalMoves.isEmpty)
        #expect(KingWarning(stalemate) == nil)
        #expect(KingWarning(nil) == nil)
    }

    @Test func whiteKingInMateWithNoMoveHistory() throws {
        let board = try Position(fen: "rnb1kbnr/pppp1ppp/8/4p3/6Pq/5P2/PPPPP2P/RNBQKBNR w KQkq - 1 3")
        #expect(KingWarning(board)?.square == 4)
        #expect(KingWarning(board)?.mate == true)
        #expect(KingWarning(board)?.winner == 60)
    }
}
