import Testing
import TrainerCore

struct BoardInputTests {
    @Test func pressThenClickOrDragAcrossBothSides() throws {
        for sample in Sample.all {
            let position = try Position(fen: sample.fen)
            let input = BoardInput(position)
            let side = position.turn
            let legal = position.legalMoves
            for cell in 0..<64 {
                let origin = side.square(at: cell)
                let source = input.source(pressed: origin, selected: nil)
                let markers = input.targets(from: source)
                let options = legal.filter { $0.from == origin }
                #expect(Set(markers.keys) == Set(options.map(\.to)))
                for move in options {
                    let first = input.release(from: origin, to: origin, selected: nil, dragged: false)
                    #expect(first == .select(origin))
                    #expect(input.source(pressed: move.to, selected: origin) == origin)
                    let click = input.release(from: move.to, to: move.to, selected: origin, dragged: false)
                    let drag = input.release(from: origin, to: move.to, selected: nil, dragged: true)
                    #expect(click == drag)
                    if move.promotion != nil {
                        #expect(click == .promote(options.filter { $0.to == move.to }))
                    } else {
                        #expect(click == .play(move))
                    }
                }
            }
        }
    }

    @Test func switchCancelAndRetry() {
        let input = BoardInput(Position())
        #expect(input.targets(from: nil).isEmpty)
        #expect(input.source(pressed: 6, selected: 1) == 6)
        #expect(input.release(from: 6, to: 6, selected: 1, dragged: false) == .select(6))
        #expect(input.release(from: 6, to: 6, selected: 6, dragged: false) == .select(nil))
        #expect(input.release(from: 6, to: 15, selected: nil, dragged: true) == .select(6))
        #expect(input.release(from: 6, to: nil, selected: 6, dragged: true) == .select(nil))
        #expect(input.release(from: 51, to: 35, selected: nil, dragged: true) == .select(nil))
        #expect(input.targets(from: 6) == [21: .quiet, 23: .quiet])
    }

    @Test func respectsPinsCastlingAndEnPassant() throws {
        let pinned = BoardInput(try Position(fen: "k3r3/8/8/8/8/8/4N3/1N2K3 w - - 0 1"))
        #expect(pinned.targets(from: 12).isEmpty)
        let castle = BoardInput(try Position(fen: "4kr2/8/8/8/8/8/8/R3K2R w KQ - 0 1"))
        #expect(castle.targets(from: 4)[2] == .quiet)
        #expect(castle.targets(from: 4)[6] == nil)
        let ep = BoardInput(try Position(fen: "8/8/8/5pPK/8/8/8/4k3 w - f6 0 50"))
        #expect(ep.targets(from: 38)[45] == .capture)
        let pinnedEP = BoardInput(try Position(fen: "8/8/8/r4pPK/8/8/8/4k3 w - f6 0 50"))
        #expect(pinnedEP.targets(from: 38)[45] == nil)
    }

    @Test func promotionUsesAllFourChoicesAndStaysInsideTheFile() throws {
        for fen in ["7k/P7/8/8/8/8/8/4K3 w - - 0 1", "4k3/8/8/8/8/8/7p/K7 b - - 0 1",
                    "r6k/1P6/8/8/8/8/8/4K3 w - - 0 1", "4k3/8/8/8/8/8/6p1/K6R b - - 0 1"] {
            let board = try Position(fen: fen)
            let input = BoardInput(board)
            let pawn = try #require(board.legalMoves.first(where: { $0.promotion != nil })).from
            for target in input.targets(from: pawn).keys {
                let drag = input.release(from: pawn, to: target, selected: nil, dragged: true)
                let click = input.release(from: target, to: target, selected: pawn, dragged: false)
                #expect(drag == click)
                guard case .promote(let moves) = drag else { Issue.record("Missing choices"); continue }
                for perspective in BoardPerspective.allCases {
                    let strip = try #require(PromotionStrip(moves.shuffled(), side: perspective))
                    let anchor = perspective.cell(for: target)
                    for (i, code) in "qrbn".enumerated() {
                        let cell = anchor + (anchor < 8 ? 8 : -8) * i
                        let move = try #require(strip.move(at: cell))
                        #expect(strip.cell(for: move) == cell && move.promotion == code)
                        let result = board.playing(move)
                        #expect(result.pieces[target] == (board.turn == .white ? Character(code.uppercased()) : code))
                        #expect(result.pieces[pawn] == " ")
                    }
                    #expect(strip.move(at: anchor + 1) == nil)
                    #expect(strip.move(at: anchor < 8 ? anchor + 32 : anchor - 32) == nil)
                }
                #expect(PromotionStrip(Array(moves.dropLast()), side: board.turn) == nil)
            }
        }
    }

    @Test func blackKnightMarkers() throws {
        let sample = try #require(Sample.all.first { $0.id == "sample-10" })
        let position = try Position(fen: sample.fen)
        let input = BoardInput(position)
        let markers = input.targets(from: 45)
        #expect(markers[28] == .capture)
        #expect(markers[62] == nil)
        #expect(position.turn == .black)
        #expect(Set(markers.keys) == [35, 51, 28, 60, 30, 39, 55])
    }
}
