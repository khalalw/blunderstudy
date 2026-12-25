import Testing
import TrainerCore

struct ChessnutOrientationTests {
    private func reading(_ position: Position) throws -> ChessnutPlacement {
        try #require(ChessnutPlacement(pieces: Array(position.pieces)))
    }

    @Test func bothLayoutsMatchKnownPositionsRegardlessOfTurn() throws {
        let start = Position()
        let e4 = start.playing(try #require(start.parse("e4")))
        let ending = try Position(fen: "4k3/8/8/8/8/5R2/8/2K5 b - - 0 32")
        for position in [start, e4, ending] {
            for facing in BoardPerspective.allCases {
                let physical = try reading(position).oriented(facing)
                #expect(physical.matchingOrientation(for: position) == facing)
                #expect(physical.diagramOrientation(matching: Array(position.pieces)) == facing)
                if position == start {
                    #expect(physical.diagramOrientation(matching: []) == facing)
                }
            }
        }
    }

    @Test func incompleteOrChangedPlacementCannotSynchronize() throws {
        let start = Position()
        var pieces = Array(start.pieces)
        pieces[12] = " "
        let lifted = try #require(ChessnutPlacement(pieces: pieces))
        #expect(lifted.oriented(.black).matchingOrientation(for: start) == nil)
        pieces[28] = "P"
        let moved = try #require(ChessnutPlacement(pieces: pieces))
        #expect(moved.move(from: start)?.uci == "e2e4")
        #expect(moved.matchingOrientation(for: start) == nil)
        pieces[4] = " "
        let missingKing = try #require(ChessnutPlacement(pieces: pieces))
        #expect(missingKing.diagramOrientation(matching: pieces) == nil)
        #expect(missingKing.diagramOrientation(matching: []) == nil)
        #expect(missingKing.likelyDiagramOrientation == nil)
    }

    @Test func rotatedSpecialMovesRequireTheOriginalPositionAndRights() throws {
        for (fen, uci) in [
            ("r3k2r/8/8/8/8/8/8/R3K2R b KQkq - 0 1", "e8c8"),
            ("8/8/8/5pPK/8/8/8/4k3 w - f6 0 50", "g5f6"),
            ("r6k/1P6/8/8/8/8/8/4K3 w - - 0 1", "b7a8n")
        ] {
            let board = try Position(fen: fen)
            let move = try #require(board.legalMoves.first { $0.uci == uci })
            let before = try reading(board).oriented(.black)
            let facing = try #require(before.matchingOrientation(for: board))
            let after = try reading(board.playing(move)).oriented(.black)
            #expect(after.matchingOrientation(for: board) == nil)
            #expect(after.oriented(facing).move(from: board) == move)
            #expect(after.matchingOrientation(for: board.playing(move)) == facing)
        }
    }

    @Test func ambiguousAndConflictingDiagramsNeedManualOrientation() throws {
        let ending = try reading(Position(fen: "4k3/8/8/8/8/5R2/8/2K5 b - - 0 32"))
        let start = try reading(Position())
        #expect(ending.diagramOrientation(matching: start.pieces) == nil)
        #expect(ending.oriented(.black).diagramOrientation(matching: []) == nil)
        #expect(start.diagramOrientation(matching: start.oriented(.black).pieces) == nil)
        #expect(start.oriented(.black).diagramOrientation(matching: start.oriented(.black).pieces) == nil)
        #expect(start.likelyDiagramOrientation == nil)
        #expect(start.oriented(.black).likelyDiagramOrientation == nil)
    }

    @Test func unfamiliarDiagramCanSuggestARotationWithoutChangingExactMatching() throws {
        let raw = try reading(Position(fen: "1KR4R/PPP3PP/2N2P2/8/8/2n2p2/ppp3pp/1kr4r w - - 0 1"))
        let corrected = raw.oriented(.black)
        #expect(corrected.pieces[6] == "K")
        #expect(corrected.pieces[62] == "k")
        #expect(raw.diagramOrientation(matching: []) == nil)
        #expect(raw.likelyDiagramOrientation == .black)
        #expect(corrected.likelyDiagramOrientation == .white)
        #expect(raw.diagramOrientation(matching: raw.pieces) == .white)
        #expect(raw.matchingOrientation(for: Position()) == nil)
    }

    @Test func openingAndReversedOpeningSuggestOppositeLayouts() throws {
        let start = Position()
        let move = try #require(start.parse("e4"))
        let e4 = try reading(start.playing(move))
        #expect(e4.likelyDiagramOrientation == .white)
        #expect(e4.oriented(.black).likelyDiagramOrientation == .black)
    }

    @Test func sparseAndConflictingCluesDoNotSuggestALayout() throws {
        for placement in [
            "r5k1/ppp5/8/8/8/8/PPP5/R5K1",     // Rook ending
            "rr4k1/PPP5/8/8/8/8/ppp5/RR4K1",   // Pawns point the other way
            "rr6/ppp5/8/6k1/8/8/PPP5/RR4K1",   // Black king has left home
            "rr4k1/ppp5/2PP4/8/8/8/PPP5/RR4K1" // White pawns divided
        ] {
            let raw = try reading(Position(fen: "\(placement) w - - 0 1"))
            #expect(raw.likelyDiagramOrientation == nil)
            #expect(raw.oriented(.black).likelyDiagramOrientation == nil)
        }
    }

    @Test func onlyOneDiagramOrientationAllowsEitherTurn() throws {
        // Black is in check from the rook. Reversing the board puts both
        // kings in check from pawns, which is impossible for either turn.
        let position = try Position(fen: "8/6P1/7k/8/8/K7/1p6/7R b - - 0 1")
        let raw = try reading(position)
        #expect(raw.diagramOrientation(matching: []) == .white)
        #expect(raw.oriented(.black).diagramOrientation(matching: []) == .black)
        #expect(raw.likelyDiagramOrientation == nil)
    }
}
