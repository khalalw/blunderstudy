import Testing
@testable import TrainerCore

struct ForkOpportunityTests {
    @Test func kingPawnPromotionAndRevealedForks() throws {
        let examples = [
            // Kc4 escapes check and attacks both knights. Either can be the one saved.
            ("7k/7p/8/pnn5/8/2K5/P6P/5R2 w - - 0 1",
             ["c3c4", "b5d6", "c4c5"], ["c3c4", "c5e4", "c4b5"]),
            ("5r1k/5ppp/3pp3/8/2N1N3/8/P4PPP/6K1 b - - 0 1",
             ["d6d5", "e4g5", "d5c4"], ["d6d5", "c4b6", "d5e4"]),
            ("8/1P1k3p/q7/8/8/8/7P/7K w - - 0 1",
             ["b7b8n", "d7e6", "b8a6"], ["b7b8n", "d7d6", "b8a6"]),
            // En passant clears d5 and e5, exposing both queen rays from d4.
            ("3n4/7p/5k2/2PPp3/3Q1p2/8/7P/6K1 w - e6 0 3",
             ["d5e6", "f6g6", "d4d8"], ["d5e6", "f6e6", "d4d8"])
        ]
        for (fen, early, late) in examples {
            let root = try Position(fen: fen)
            let first = try #require(root.replay(early)?.first?.move)
            #expect(TacticalProbe(root, ply: 0).options[.fork]?.contains(first) == true, "\(fen)")
            #expect(try TacticalOpportunity.confirmed(.fork, history: LabLine(start: root), early: early, late: late) != nil, "\(fen)")
        }
    }

    @Test func countercheckCanDelayTheCapture() throws {
        let root = try Position(fen: "6k1/5p1p/3p4/8/2R1R3/8/7P/7K b - - 0 1")
        let early = ["d6d5", "e4e8", "g8g7", "e8e1", "d5c4"]
        let late = ["d6d5", "c4c8", "g8g7", "c8c1", "d5e4"]
        #expect(try TacticalOpportunity.confirmed(.fork, history: LabLine(start: root), early: early, late: late) != nil)
    }

    @Test func oneAttackerMustCreateTwoQualifyingThreats() throws {
        let examples = [
            // A quiet pawn move leaves the knight's pre-existing attacks unchanged.
            ("3r3k/2b5/4N3/8/8/8/P7/1K6 w - - 0 1", ["a2a3", "h8h7", "e6c7"]),
            // The knight checks while a different piece attacks the rook.
            ("6k1/4r3/8/8/4N3/8/P7/4R1K1 w - - 0 1", ["e4f6", "g8h8", "e1e7"]),
            ("7k/8/1p3p2/8/8/2N5/7P/7K w - - 0 1", ["c3d5", "h8h7", "d5b6"])
        ]
        for (fen, line) in examples {
            let root = try Position(fen: fen)
            let first = try #require(root.replay(line)?.first?.move)
            #expect(TacticalProbe(root, ply: 0).options[.fork]?.contains(first) != true, "\(fen)")
            #expect(try TacticalOpportunity.confirmed(.fork, history: LabLine(start: root), early: line, late: line) == nil, "\(fen)")
        }
    }

    @Test func geometryAloneDoesNotProveAGain() throws {
        let examples = [
            // The pinned pawn cannot capture either knight until the rook volunteers to leave.
            ("3r3k/7p/8/2n1n3/8/3P4/7P/3K4 w - - 0 1", ["d3d4", "d8a8", "d4e5"]),
            // The queen only enters the attack after the fork of the two rooks.
            ("7k/6q1/1r3r2/8/8/2N5/7P/7K w - - 0 1", ["c3d5", "g7e7", "d5e7"]),
            // The rook wins a queen elsewhere, without the knight taking its target.
            ("q2r4/6kp/8/8/3N4/8/1P6/RK6 w - - 0 1", ["d4e6", "g7g6", "a1a8"]),
            // Winning the queen on entry cannot turn Nxd8 Rxd8 into a profitable exchange.
            ("3br3/6kp/4q3/8/3N4/8/PP6/1K6 w - - 0 1", ["d4e6", "g7g6", "e6d8"]),
            // Nxd8 itself is profitable, but the opponent takes our queen in reply.
            ("r2r4/6kp/8/8/3N4/8/Q6P/7K w - - 0 1", ["d4e6", "g7g6", "e6d8", "a8a2"])
        ]
        for (fen, line) in examples {
            let root = try Position(fen: fen)
            let first = try #require(root.replay(line)?.first?.move)
            #expect(TacticalProbe(root, ply: 0).options[.fork]?.contains(first) == true, "\(fen)")
            #expect(try TacticalOpportunity.confirmed(.fork, history: LabLine(start: root), early: line, late: line) == nil, "\(fen)")
        }
    }

    @Test func bothSearchesMustSupportTheSameFork() throws {
        let root = try Position(fen: "3r4/6kp/8/8/3N1N2/8/PP6/1K6 w - - 0 1")
        let main = ["d4e6", "g7h6", "e6d8"]
        let otherKnight = ["f4e6", "g7f7", "e6d8"]
        let noCapture = ["d4e6", "g7h6", "e6c5"]
        try #require(root.replay(noCapture) != nil)
        for line in [main, otherKnight] {
            #expect(try TacticalOpportunity.confirmed(.fork, history: LabLine(start: root), early: line, late: line) != nil)
        }
        for line in [otherKnight, noCapture, Array(main.prefix(2)), main + ["a1a1"]] {
            #expect(try TacticalOpportunity.confirmed(.fork, history: LabLine(start: root), early: main, late: line) == nil)
            #expect(try TacticalOpportunity.confirmed(.fork, history: LabLine(start: root), early: line, late: main) == nil)
        }
    }
}
