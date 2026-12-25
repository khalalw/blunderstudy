import Testing
@testable import TrainerCore

struct ExchangeEvidenceTests {
    @Test func thresholdIncludesLegalRecaptures() throws {
        let position = try Position(fen: "6k1/8/8/4p3/3B4/4P3/8/4K3 b - - 0 1")
        let take = try #require(position.parse("exd4"))
        #expect(position.exchangeResult(take, minimum: 2) == .proved)
        #expect(position.exchangeResult(take) == .disproved)
        #expect(position.winsExchange(take, minimum: 2))
        #expect(!position.winsExchange(take))
    }

    @Test func exhaustedSearchIsNotARejectedCapture() throws {
        // Four knights per side can all recapture on d4. The rook is worth
        // two points net, but that proof would exceed the 256-node limit.
        let board = try Position(fen: "8/7k/2N1n3/1N3n2/3R4/1N3n2/2N1n3/7K b - - 1 1")
        let move = try #require(board.parse("e6d4"))
        #expect(board.exchangeResult(move, minimum: 2) == .incomplete)
        #expect(board.exchangeResult(move, minimum: 3) == .incomplete)
        #expect(!board.winsExchange(move, minimum: 2))
    }

    @Test func unsupportedAndCancelledInputsCarryNoEvidence() async throws {
        let board = try Position(fen: "4k3/8/8/8/8/8/4r3/4K3 w - - 1 2")
        #expect(board.inCheck && board.afterPass == nil)
        let move = try #require(board.parse("Kxe2"))
        #expect(board.exchangeResult(move) == .proved)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return board.exchangeResult(move)
        }.value
        #expect(cancelled == .incomplete)
        let ep = try Position(fen: "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 2")
        let passed = try #require(ep.parse("exd6"))
        #expect(ep.exchangeResult(passed, minimum: 1) == .incomplete)
        #expect(Position().exchangeResult(move) == .incomplete)
    }
}
