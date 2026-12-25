import Testing
import TrainerCore
@testable import Blunderstudy

struct ChessnutDiagramTests {
    @Test func studyPreviewCorrectsInvertedMiddlegameWithoutEditingHistory() throws {
        let pieces = try Position(fen: "1KR4R/PPP3PP/2N2P2/8/8/2n2p2/ppp3pp/1kr4r w - - 0 1").pieces
        let raw = try #require(ChessnutPlacement(pieces: Array(pieces)))
        let preview = ChessnutDiagram(raw, draft: [], manual: nil, reversed: false)
        #expect(preview.layout == .black)
        #expect(preview.kings == "White king on g1  ·  Black king on g8")
        let draft = try PositionDraft(diagram: preview.placement.pieces)
        #expect(draft.possibleCastling.isEmpty)
        #expect(draft.castling.isEmpty)
        #expect(draft.enPassant == "-")
        let manual = ChessnutDiagram(raw, draft: [], manual: .white, reversed: true)
        #expect(manual.placement == raw)
        let match = ChessnutDiagram(raw, draft: raw.pieces, manual: nil, reversed: true)
        #expect(match.layout == .white)
    }

    @Test func sparseDiagramsRespectTheFallback() throws {
        let position = try Position(fen: "4k2r/8/8/8/8/8/8/R3K3 b Qk - 17 31")
        let reading = try #require(ChessnutPlacement(pieces: Array(position.pieces)))
        let preview = ChessnutDiagram(reading.oriented(.black), draft: [], manual: nil, reversed: true)
        #expect(preview.placement == reading)
        var draft = try PositionDraft(diagram: preview.placement.pieces)
        #expect(draft.possibleCastling == Set("Qk"))
        #expect(draft.castling.isEmpty)
        draft.castling = draft.possibleCastling
        draft.place(" ", at: 0)
        #expect(draft.possibleCastling == Set("k"))
        #expect(draft.castling == Set("k"))
        draft.place("R", at: 0)
        #expect(draft.castling == Set("k"))
        #expect(PositionDraft(Position()).possibleCastling == Set("KQkq"))
    }
}
