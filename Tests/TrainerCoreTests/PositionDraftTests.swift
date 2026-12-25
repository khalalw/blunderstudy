import Testing
@testable import TrainerCore

struct PositionDraftTests {
    @Test func diagramHasNoImpliedHistoryAndCanStartAnalysisAfterEditing() throws {
        let original = try Position(fen: "4k2r/8/8/8/8/8/8/R3K3 b Qk - 17 31")
        var draft = try PositionDraft(diagram: Array(original.pieces))
        #expect(try draft.position().fen == "4k2r/8/8/8/8/8/8/R3K3 w - - 0 1")
        draft.turn = .black
        draft.castling = Set("Qk")
        draft.halfmove = 17
        draft.fullmove = 31
        var analysis = try AnalysisBoard(start: draft.position())
        #expect(analysis.position == original && analysis.ply == 0)
        try analysis.openVariation(["e8g8", "e1c1"])
        #expect(analysis.notation == ["31…O-O"])

        let previous = try Position(fen: "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 11")
        draft = try PositionDraft(diagram: Array(previous.pieces))
        #expect(try draft.position().parse("exd6") == nil)
        draft.enPassant = "d6"
        #expect(try draft.position().parse("exd6") != nil)
    }

    @Test func malformedDiagramsFailAndIllegalPlacementsRemainEditable() throws {
        var squares = Array(Position().pieces)
        #expect(throws: Position.InvalidFEN.self) { try PositionDraft(diagram: Array(squares.dropLast())) }
        #expect(throws: Position.InvalidFEN.self) { try PositionDraft(diagram: squares + [" "]) }
        squares[16] = "?"
        #expect(throws: Position.InvalidFEN.self) { try PositionDraft(diagram: squares) }
        squares[16] = "K"
        var draft = try PositionDraft(diagram: squares)
        #expect(draft.pieces == squares)
        #expect(throws: (any Error).self) { try draft.position() }
        draft.place(" ", at: 16)
        #expect(try draft.position().pieces == Position().pieces)
        draft = try PositionDraft(diagram: Array(repeating: " ", count: 64))
        #expect(throws: (any Error).self) { try draft.position() }
    }

    @Test func emptySetupAndIllegalChecksStayInEditor() throws {
        var draft = PositionDraft()
        #expect(throws: (any Error).self) { try draft.position() }
        draft.place("K", at: 0)
        draft.place("k", at: 9)
        #expect(throws: (any Error).self) { try draft.position() }
        draft.place("k", at: 63)
        #expect(draft.pieces[9] == " ")
        draft.place("P", at: 56)
        #expect(throws: (any Error).self) { try draft.position() }
        draft.place(" ", at: 56)
        draft.place("R", at: 7)
        #expect(throws: (any Error).self) { try draft.position() }
        draft.turn = .black
        #expect(try draft.position().inCheck)
        #expect(draft.fen == "7k/8/8/8/8/8/8/K6R b - - 0 1")
    }

    @Test func unchangedFENRetainsAllFieldsAndBadPasteCannotReplaceDraft() throws {
        var draft = PositionDraft(Position())
        #expect(try draft.position() == Position())
        for fen in ["r3k2r/8/8/8/8/8/8/R3K2R b KQkq - 17 31",
                    "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 11"] {
            try draft.load(fen)
            #expect(draft.fen == fen)
            #expect(throws: Position.InvalidFEN.self) { try draft.load("bad FEN") }
            #expect(try draft.position().fen == fen)
        }
        #expect(try draft.position().parse("exd6") != nil)
        draft.turn = .black
        #expect(draft.enPassant == "-")
        draft.enPassant = "d3"
        #expect(throws: (any Error).self) { try draft.position() }
    }

    @Test func boardEditsInvalidateOnlyApplicableRights() throws {
        var draft = PositionDraft(Position())
        draft.place(" ", at: 7)
        draft.place("R", at: 7)
        #expect(draft.castling == Set("Qkq"))
        draft.place("k", at: 52)
        #expect(draft.castling == Set("Q"))
        try draft.load("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 11")
        draft.place("r", at: 56)
        #expect(draft.enPassant == "-")
        #expect(try draft.position().fullmoveNumber == 11)
    }
}
