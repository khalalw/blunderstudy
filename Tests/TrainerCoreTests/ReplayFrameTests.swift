import Testing
import TrainerCore

struct ReplayFrameTests {
    private func frames(_ board: Position, _ notation: String) throws -> (ReplayFrame, ReplayFrame) {
        let move = try #require(board.parse(notation))
        return (ReplayFrame(position: board, ply: 0, lastMove: nil),
                ReplayFrame(position: board.playing(move), ply: 1, lastMove: move))
    }

    @Test func forwardBackwardAndSkippedMoves() throws {
        let (initial, white) = try frames(Position(), "e4")
        let blackMove = try #require(white.position.parse("c5"))
        let black = ReplayFrame(position: white.position.playing(blackMove), ply: 2, lastMove: blackMove)
        let forward = try #require(white.transition(to: black))
        #expect(forward.slides.count == 1 && forward.slides[0].piece == "p")
        #expect(forward.slides[0].from == 50 && forward.slides[0].to == 34)
        #expect(forward.captured == nil && forward.covers(34))
        let reverse = try #require(black.transition(to: white))
        #expect(reverse.slides[0].from == 34 && reverse.covers(50))
        #expect(!reverse.covers(34))
        #expect(initial.transition(to: black) == nil)
        #expect(black.transition(to: initial) == nil)
        #expect(white.transition(to: white) == nil)
        let (_, other) = try frames(Position(), "d4")
        #expect(other.transition(to: black) == nil)
        #expect(white.transition(to: other) == nil)
        #expect(initial.transition(to: ReplayFrame(position: white.position, ply: 1, lastMove: nil)) == nil)
    }

    @Test func castlingMovesBothPiecesInBothDirections() throws {
        for color in ["w", "b"] {
            let board = try Position(fen: "r3k2r/8/8/8/8/8/8/R3K2R \(color) KQkq - 0 1")
            for castle in ["O-O", "O-O-O"] {
                let (before, after) = try frames(board, castle)
                let forward = try #require(before.transition(to: after))
                let reverse = try #require(after.transition(to: before))
                #expect(forward.slides.count == 2 && reverse.slides.count == 2)
                #expect(forward.captured == nil)
                for slide in forward.slides {
                    #expect(after.position.pieces[slide.to] == slide.piece)
                    #expect(reverse.slides.contains { $0.from == slide.to && $0.to == slide.from })
                    #expect(forward.covers(slide.to) && reverse.covers(slide.from))
                }
            }
        }
    }

    @Test func enPassantRestoresPawnOnItsOwnSquare() throws {
        let board = try Position(fen: "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 2")
        let (before, after) = try frames(board, "exd6")
        let forward = try #require(before.transition(to: after))
        #expect(forward.captured?.piece == "p" && forward.captured?.square == 35)
        #expect(forward.covers(43) && !forward.covers(35))
        let reverse = try #require(after.transition(to: before))
        #expect(reverse.covers(35) && reverse.covers(36) && !reverse.covers(43))
    }

    @Test func promotionCaptureTravelsAsPawn() throws {
        let board = try Position(fen: "1r2k3/P7/8/8/8/8/8/4K3 w - - 0 1")
        for role in ["q", "r", "b", "n"] {
            let (before, after) = try frames(board, "a7b8" + role)
            let forward = try #require(before.transition(to: after))
            #expect(forward.slides[0].piece == "P" && forward.covers(57))
            #expect(forward.captured?.piece == "r" && forward.captured?.square == 57)
            let reverse = try #require(after.transition(to: before))
            #expect(reverse.slides[0].piece == "P" && reverse.covers(48) && reverse.covers(57))
        }
    }
}
