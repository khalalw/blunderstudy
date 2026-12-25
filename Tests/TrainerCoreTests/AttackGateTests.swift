import Testing
@testable import TrainerCore

struct AttackGateTests {
    private func probe(_ fen: String) throws -> MaterialProbe {
        let start = try Position(fen: fen)
        let board = start.playing(try #require(start.parse("h6g7")))
        let probe = MaterialProbe(position: board, previous: start)
        #expect(probe.targets == [27]) // d4
        return probe
    }

    @Test func soleRecapturerCanLeaveButTheOriginalExchangeIsEqual() async throws {
        let fen = "1k6/8/7b/8/3B4/2P5/P7/6K1 b - - 0 1"
        let base = try probe(fen)
        let preview = base.forPreview
        #expect(!base.hasAbandonedDefenderExample())
        #expect(preview.hasAbandonedDefenderExample())
        #expect(preview.quietCandidates.isEmpty)
        let frozen = base.confirm(nil)
        let result = try await preview.preview(initialFEN: fen, prefix: ["h6g7"], baseline: frozen,
                                               trials: [:]) { move, deeper in
            #expect(move.uci == "c3c4" && !deeper)
            throw EngineProbe.Failure.timedOut
        }
        #expect(result.outcome == .neutral && result.example == nil)
        #expect(result.previewStop == .defenderMoved)
        #expect(frozen.detector == 2 && frozen.outcome == .neutral && frozen.previewStop == nil)
    }

    @Test func unsafeOrCheckingPawnPushAndSecondRecaptureDoNotQualify() throws {
        // A black pawn attacks c4, the only possible noncapturing pawn move.
        let unsafe = try probe("1k6/8/7b/1p6/3B4/2P5/P7/6K1 b - - 0 1")
        // c4 would check the king on b5.
        let check = try probe("8/8/7b/1k6/3B4/2P5/P7/6K1 b - - 0 1")
        // Either pawn can still recapture after the other leaves.
        let defended = try probe("1k6/8/7b/8/3B4/2P1P3/P7/6K1 b - - 0 1")
        for base in [unsafe, check, defended] {
            #expect(base.forPreview.minimumGain == 2)
            #expect(!base.forPreview.hasAbandonedDefenderExample())
        }
    }

    @Test func quietQueenMoveCountsOnlyAsADiagnostic() throws {
        let base = try probe("1k6/8/7b/8/3B4/4Q3/P7/6K1 b - - 0 1")
        #expect(base.forPreview.hasAbandonedDefenderExample())
        #expect(base.forPreview.neglect == nil)
    }
}
