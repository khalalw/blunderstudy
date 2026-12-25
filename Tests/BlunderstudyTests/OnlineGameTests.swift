import Testing
import TrainerCore
@testable import Blunderstudy

struct OnlineGameTests {
    private func frame(_ moves: String, white: String? = nil, black: String? = nil,
                       status: String = "started", winner: String? = nil, expiration: Int? = nil) -> LichessBoardUpdate {
        LichessBoardUpdate(whiteID: white, blackID: black, moves: moves, status: status, winner: winner,
                           wtime: 3_000, btime: 6_000, winc: 0, binc: 0, expirationMS: expiration)
    }

    private func started(_ moves: String = "") throws -> OnlineGame {
        var game = OnlineGame(id: "test0001", account: "synthetic")
        try game.receive(frame(moves, white: "synthetic", black: "other"), at: .zero)
        return game
    }

    @Test func bothCastlingEncodingsReplayTheSameLegalLine() throws {
        let opening = "e2e4 e7e5 g1f3 b8c6 f1c4 g8f6 d2d3 f8c5"
        var game = try started(opening)
        try game.receive(frame(opening + " e1h1 e8h8"), at: .seconds(1))
        #expect(game.moves.suffix(2).map(\.uci) == ["e1g1", "e8g8"])
        #expect(game.lastSAN == "O-O")
        let castled = game.position
        try game.receive(frame(opening + " e1g1 e8g8"), at: .seconds(2))
        #expect(game.position == castled)
        #expect(game.moves.count == 10)

        // A rook moving across the same squares has no alternate castle encoding.
        let prefix = "e2e4 a7a6 e1e2 b7b6 e2d3 c7c6 g2g3 d7d6 f1g2 e7e6 g1f3 f7f6 h1e1 g7g6"
        var rook = try started(prefix + " e1g1")
        #expect(throws: LichessBoardError.invalid) {
            try rook.receive(frame(prefix + " e1h1"), at: .seconds(1))
        }
    }

    @Test func invalidEventsLeaveIdentityPositionAndClockIntact() throws {
        var game = try started("e2e4 e7e5")
        let original = game.position
        for invalid in [
            frame("e2e4"), frame("d2d4 d7d5"), frame("e2e4 e7e5 g1f3 e5e2"),
            frame("e2e4 e7e5", white: "other", black: "synthetic"),
            frame("e2e4 e7e5", white: "synthetic", black: "changed"),
            frame("e2e4 e7e5", status: "unexpected")
        ] {
            #expect(throws: LichessBoardError.invalid) {
                try game.receive(invalid, at: .seconds(1))
            }
            #expect(game.position == original && game.moves.count == 2)
            #expect(game.side == .white && game.opponent == "other")
            #expect(game.received == .zero && game.myTurn && !game.finished)
        }
    }

    @Test func onlyConfirmedHumanMovesDetermineInput() throws {
        var game = try started()
        let e4 = try #require(game.position.parse("e4"))
        let submitted = game.request(.move(e4, .chessnut))
        #expect(submitted && game.input == nil)
        try game.receive(frame("e2e4 e7e5"), at: .seconds(1))
        #expect(game.input == .chessnut)

        var resumed = try started("e2e4 e7e5")
        let knight = try #require(game.position.parse("Nf3"))
        let move = OnlineGame.Command.move(knight, .screen)
        let sent = game.request(move)
        let resumedSent = resumed.request(move)
        #expect(sent && resumedSent && game.input == .chessnut)
        let reply = frame("e2e4 e7e5 g1f3")
        try game.receive(reply, at: .seconds(2))
        try resumed.receive(reply, at: .seconds(2))
        #expect(game.input == .mixed)
        #expect(resumed.input == nil)
    }

    @Test func countdownNeverDecidesTheResult() throws {
        var game = try started()
        try game.receive(frame("e2e4", expiration: 1_500), at: .seconds(1))
        #expect(game.firstMove(at: .seconds(2)) == 500)
        #expect(game.remaining(.black, at: .seconds(2)) == 6_000)
        let running = frame("e2e4 e7e5")
        try game.receive(running, at: .seconds(2))
        try game.receive(running, at: .seconds(3))
        #expect(game.remaining(.white, at: .milliseconds(3_500)) == 1_500)
        #expect(game.remaining(.white, at: .seconds(6)) == 0)
        #expect(game.remaining(.black, at: .seconds(6)) == 6_000)
        #expect(!game.finished && game.result == nil)
        try game.receive(frame("e2e4 e7e5", status: "outoftime", winner: "black"), at: .seconds(7))
        #expect(game.finished && !game.myTurn && game.result == "0-1")
        #expect(throws: LichessBoardError.invalid) {
            try game.receive(running, at: .seconds(8))
        }
    }

    @Test func clockRoundsUpAndWarnsAtOneMinuteWithoutCallingAFlag() {
        for (ms, text, low) in [(600_000, "10:00", false), (60_001, "1:01", false),
                                (60_000, "1:00", true), (10_000, "0:10", true),
                                (9_999, "0:10", true), (9_900, "0:09.9", true),
                                (1, "0:00.1", true), (0, "0:00", true)] {
            let reading = OnlineClockReading(milliseconds: ms)
            #expect(reading.display == text)
            #expect(reading.low == low)
        }
        #expect(OnlineClockReading(milliseconds: 1).spoken == "0.1 seconds")
        #expect(OnlineClockReading(milliseconds: 0).spoken == "0 seconds")
    }

    @Test func clockFollowsTheAssignedSideAndServerIncrementOnResume() throws {
        let snapshot = LichessBoardUpdate(whiteID: "other", blackID: "synthetic",
            moves: "e2e4 e7e5 g1f3", status: "started", wtime: 90_000, btime: 61_000, winc: 10_000, binc: 0)
        var game = OnlineGame(id: "test0001", account: "synthetic")
        try game.receive(snapshot, at: .zero)
        let side = try #require(game.side)
        #expect(OnlineClockReading.increment(snapshot, for: side) == "No increment")
        #expect(OnlineClockReading.increment(snapshot, for: .white) == "+\(10.0.formatted())s per move")
        #expect(OnlineClockReading(milliseconds: game.remaining(side, at: .seconds(1))).low)
        #expect(!OnlineClockReading(milliseconds: game.remaining(.white, at: .seconds(1))).low)
    }
}
