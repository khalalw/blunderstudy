import Testing
@testable import TrainerCore

struct PinOpportunityTests {
    @Test func directUncoveredCastlingAndPromotionPins() throws {
        let examples = [
            ("4k3/7p/8/4n3/8/8/8/R6K w - - 0 1", ["a1e1", "h7h6", "e1e5"]),
            ("4r2k/8/4b3/8/4N3/8/7P/4K3 b - - 0 1", ["e6f5", "h2h3", "e8e4"]),
            ("5k2/7p/8/5n2/8/8/8/4K2R w K - 0 1", ["e1g1", "h7h6", "f1f5"]),
            ("4n2k/1P5p/8/8/8/8/8/7K w - - 0 1", ["b7b8r", "h7h6", "b8e8"])
        ]
        for (fen, line) in examples {
            let root = try Position(fen: fen)
            let first = try #require(root.replay(line)?.first?.move)
            #expect(TacticalProbe(root, ply: 0).options[.pin]?.contains(first) == true, "\(fen)")
            #expect(try TacticalOpportunity.confirmed(.pin, history: LabLine(start: root), early: line, late: line) != nil, "\(fen)")
        }
    }

    @Test func relativePinCanWinTheExchangeOrTheExposedQueen() throws {
        let root = try Position(fen: "5q1k/7p/8/2r5/8/8/5PPP/2B4K w - - 0 1")
        let pin = try #require(root.parse("Ba3"))
        #expect(TacticalProbe(root, ply: 0).options[.pin]?.contains(pin) == true)
        for line in [["c1a3", "h7h6", "a3c5", "f8c5"], ["c1a3", "c5c3", "a3f8"]] {
            #expect(try TacticalOpportunity.confirmed(.pin, history: LabLine(start: root), early: line, late: line) != nil, "\(line)")
        }
    }

    @Test func releasingThePinCanLeaveTheBlockerHanging() throws {
        let root = try Position(fen: "4k3/7p/8/4n3/8/8/7P/R6K w - - 0 1")
        let history = try LabLine(start: root)
        let immediate = ["a1e1", "e8f8", "e1e5"]
        let delayed = ["a1e1", "e8f8", "h2h3", "h7h6", "e1e5"]
        try #require(root.replay(delayed) != nil)
        #expect(TacticalOpportunity.confirmed(.pin, history: history, early: immediate, late: immediate) != nil)
        #expect(TacticalOpportunity.confirmed(.pin, history: history, early: immediate, late: delayed) == nil)
    }

    @Test func rejectIncidentalRaysAndUnsoundCaptures() throws {
        let examples = [
            // The rear rook vacated h8 during castling, before the intervening pawn moves.
            ("4k2r/5p1p/5n2/8/1B6/8/7P/K7 w k - 0 1", ["b4c3", "e8g8", "h2h3", "h7h6", "c3f6"]),
            // A replacement rook leaving e8 cannot refresh a pin to the departed king.
            ("3rk3/7p/8/4n3/8/8/7P/R6K w - - 0 1", ["a1e1", "e8f8", "h2h3", "d8e8", "h3h4", "e8d8", "e1e5"]),
            // The rook already pinned the knight before moving up the file.
            ("4k3/7p/8/4n3/8/8/8/4R2K w - - 0 1", ["e1e2", "h7h6", "e2e5"]),
            // A second blocker separates the knight from its king.
            ("4k3/7p/4p3/4n3/8/8/8/R6K w - - 0 1", ["a1e1", "h7h6", "e1e5"]),
            // The departing queen was worth more than the rook behind it.
            ("4r2k/8/8/4q3/8/8/8/R6K w - - 0 1", ["a1e1", "e5b5", "e1e8"]),
            // The rook wins an interposing bishop, leaving the pinned knight untouched.
            ("4k3/8/8/3bn3/8/8/7K/R7 w - - 0 1", ["a1e1", "d5e4", "e1e4"]),
            // The king can take the rook even if the line ends before the recapture.
            ("4k3/4n2p/8/8/8/8/8/R6K w - - 0 1", ["a1e1", "h7h6", "e1e7"]),
            // Taking the exposed queen allows the opponent to take ours.
            ("5q1k/8/8/2r5/8/8/2Q2PPP/2B4K w - - 0 1", ["c1a3", "c5c3", "a3f8", "c3c2"])
        ]
        for (fen, line) in examples {
            let root = try Position(fen: fen)
            try #require(root.replay(line) != nil)
            #expect(try TacticalOpportunity.confirmed(.pin, history: LabLine(start: root), early: line, late: line) == nil, "\(fen)")
        }
    }

    @Test func bothSearchesMustShowAGainFromTheSameMove() throws {
        let root = try Position(fen: "4k3/7p/8/4n3/8/8/8/3Q3K w - - 0 1")
        let main = ["d1e1", "h7h6", "e1e5"]
        let otherReply = ["d1e1", "h7h5", "e1e5"]
        let otherPin = ["d1e2", "h7h6", "e2e5"]
        let noGain = ["d1e1", "h7h6", "h1h2"]
        #expect(try TacticalOpportunity.confirmed(.pin, history: LabLine(start: root), early: main, late: otherReply) != nil)
        #expect(try TacticalOpportunity.confirmed(.pin, history: LabLine(start: root), early: otherPin, late: otherPin) != nil)
        #expect(try TacticalOpportunity.confirmed(.pin, history: LabLine(start: root), early: main, late: otherPin) == nil)
        #expect(try TacticalOpportunity.confirmed(.pin, history: LabLine(start: root), early: main, late: noGain) == nil)
        #expect(try TacticalOpportunity.confirmed(.pin, history: LabLine(start: root), early: noGain, late: main) == nil)
    }
}
