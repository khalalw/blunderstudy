import Testing
@testable import TrainerCore

struct AttackCommentTests {
    private func observation(_ fen: String, _ uci: String) throws -> MoveComment {
        let board = try Position(fen: fen)
        let move = try #require(board.parse(uci))
        return MoveComment(before: board, move: move, after: board.playing(move))
    }

    private func comment(_ fen: String, _ uci: String) throws -> String? {
        try observation(fen, uci).doubleAttack
    }

    @Test(arguments: [
        // The queen already sees g4, but Qxg4 would lose to the c8 bishop.
        ("2b3k1/7p/7p/4P3/3B2n1/8/7P/3Q1RK1", ", which has no safe square."),
        // Nxe5 wins a rook even though the knight can be taken.
        ("2b5/1k5p/7p/4R3/3B2n1/8/7P/3Q1RK1", ". If it moves anywhere except e5, White can win material by taking it."),
        // With the king on g8 the immediate threat of Re8# takes priority.
        ("2b3k1/7p/7p/4R3/3B2n1/8/7P/3Q1RK1", "."),
        // The g7 bishop can recapture on e5. No one attacks h6.
        ("2b3k1/6bp/8/4P3/3B2n1/8/7P/3Q1RK1", ". If it moves anywhere except e5 or h6, White can win material by taking it."),
        // With e3 available as well, keep the short attack note.
        ("2b3k1/6bp/8/4P3/6n1/8/7P/3Q1RK1", ".")
    ])
    func aPawnAttackCanLeaveTheKnightFewExits(_ setup: String, _ detail: String) throws {
        let board = try Position(fen: "\(setup) w - - 0 1")
        #expect(PracticeLesson.line(from: board, moves: ["h2h3"]) == "h3 attacks the knight on g4\(detail)")
    }

    @Test(arguments: [
        ("4k3/8/8/4p3/8/8/5P2/4R1K1 w - - 0 1", "f2f4", "e5", "e1"),
        ("4r1k1/5p2/8/8/4P3/8/8/4K3 b - - 0 1", "f7f5", "e4", "e8"),
        ("4k3/8/8/4n3/8/8/8/4R1NK w - - 0 1", "g1f3", "e5", "e1"),
        ("8/8/7B/Q3b2k/8/8/8/6K1 w - - 0 1", "h6f4", "e5", "a5"),
        ("7k/8/8/4r3/R7/8/8/B5K1 w - - 0 1", "a4a5", "e5", "a1"),
        ("4k3/8/8/4q3/2Q5/8/8/4R1K1 w - - 0 1", "c4c5", "e5", "e1"),
        // A capture can require promotion in either direction.
        ("R3b2k/8/5P2/8/8/8/8/6K1 w - - 0 1", "f6f7", "e8", "a8"),
        ("4k3/8/8/8/8/7B/4p3/4R1K1 w - - 0 1", "h3f1", "e2", "e1")
    ])
    func newAttackExploitsAnExistingPin(_ fen: String, move: String, target: String, pinner: String) throws {
        let note = try observation(fen, move)
        let pin = try #require(note.exploitedPins.first)
        #expect(squareName(pin.target) == target)
        #expect(squareName(pin.pinner) == pinner)
    }

    @Test(arguments: [
        ("4q2k/8/8/4p3/8/8/5P2/4R1K1 w - - 0 1", "f2f4"),   // A pin to the queen still permits exf4.
        ("4k3/8/8/4n3/8/8/5P2/4R1K1 w - - 0 1", "f2f4"),    // The knight never attacks f4.
        ("7k/8/8/2B1b3/8/8/8/B5K1 w - - 0 1", "c5d4"),      // Bxd4 stays on the pin line.
        ("4kr2/8/8/4p3/8/6P1/5P2/4RK2 w - - 0 1", "f2f4"),  // White's own pawn is pinned.
        ("4k3/8/8/4b3/8/6B1/8/4R1K1 w - - 0 1", "g3f4"),    // Bxe5 was already legal.
        ("4k3/8/8/4n3/8/4N3/8/4R1K1 w - - 0 1", "e3c4"),    // Nc4 creates the pin.
        ("4k3/8/8/4p1p1/8/8/5P2/4R1K1 w - - 0 1", "f2f4"),  // g5 can take instead.
        ("4k3/8/8/4p3/6p1/8/5P2/4R1K1 w - - 0 1", "f2f4"),  // g4 can take en passant.
        ("8/8/8/R3b1k1/8/6P1/5P2/6K1 w - - 0 1", "f2f4"),   // f4 gives check.
        ("3B4/4bP2/5k2/8/8/8/8/6K1 w - - 0 1", "f7f8b")     // The attacker promotes.
    ])
    func pinAloneCannotExplainTheAttack(_ fen: String, move: String) throws {
        let note = try observation(fen, move)
        #expect(note.exploitedPins.isEmpty)
    }

    @Test func anEvenEnPassantExchangeStillLeavesThePinWorthExplaining() throws {
        let note = try observation("4k3/8/8/4p3/6p1/8/5PP1/4R1K1 w - - 0 1", "f2f4")
        let after = note.after
        // e5 attacks f4 geometrically, but only the g4 pawn can capture the pawn on f4.
        #expect(after.attackers(to: note.move.to, by: .black) == [36])
        #expect(after.pinner(of: 36) == 4) // e1
        let reply = try #require(after.parse("gxf3"))
        let fact = try #require(after.captureFact(reply))
        #expect(fact.target == note.move.to)
        #expect(fact.recapturers == [14]) // g2 can take back on f3.
        #expect(fact.gain == 0)
        #expect(note.exploitedPins.map(\.target) == [36])
    }

    @Test func operaGameChecksAndAttacksTheQueenWithoutPromisingAWin() throws {
        let fen = "4kb1r/p2r1ppp/4qn2/1B2p1B1/4P3/1Q6/PPP2PPP/2KR4 w k - 2 15"
        #expect(try comment(fen, "b5d7") == "Bxd7+ forks the king on e8 and the queen on e6.")
    }

    @Test func directAndUncoveredSkewers() throws {
        #expect(try comment("8/8/4R3/8/8/4K3/8/5r1k b - - 0 1", "f1e1") ==
                "Re1+ skewers the king on e3 with the rook on e6 behind it.")
        #expect(try comment("q7/8/k7/8/8/8/N6K/R7 w - - 0 1", "a2c3") ==
                "After Nc3+, the rook on a1 skewers the king on a6 with the queen on a8 behind it.")
    }

    @Test func quietForkNeedsTwoLegalCapturesAndASafeAttacker() throws {
        #expect(try comment("7k/8/3r1q2/8/8/6N1/K7/8 w - - 0 1", "g3e4") ==
                "Ne4 forks the rook on d6 and the queen on f6.")
        #expect(try comment("7k/8/3r1q2/5p2/8/6N1/K7/8 w - - 0 1", "g3e4") == nil)
        // The knight can take the queen, but the e8 rook pins it to the king.
        #expect(try comment("4r2k/8/3r1q2/8/4q3/5PN1/8/4K3 w - - 0 1", "g3e4") == nil)
    }
}
