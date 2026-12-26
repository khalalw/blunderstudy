import Testing
@testable import TrainerCore

struct MoveExplanationTests {
    private func facts(_ fen: String, _ best: String, _ played: String, previous: String = "",
                       flip: Bool = false, shortened: Bool = false) throws -> MoveExplanation {
        // Reflect ranks and swap colors so each line is exercised from both seats.
        func moves(_ line: String) -> [String] {
            line.split(separator: " ").map { move in
                String(move.map { c in
                    if flip, let rank = c.wholeNumberValue { return Character(String(9 - rank)) }
                    return c
                })
            }
        }
        var start = fen
        if flip {
            let ranks = fen.split(separator: " ")[0].split(separator: "/").reversed().joined(separator: "/")
            start = ranks.map { $0.isUppercase ? $0.lowercased() : $0.uppercased() }.joined() +
                (fen.contains(" w ") ? " b" : " w") + " - - 0 1"
        }
        let line = try LabLine(initialFEN: start, prefix: moves(previous))
        let a = moves(best), b = moves(played)
        let witness = SearchWitness(discovery: a[0], best: a, played: shortened ? [b[0]] : b)
        let result = Assessment(best: a[0], bestLine: a, playedLine: b, verdict: "", detail: "",
                                stable: true, grade: .miss, witness: witness)
        return try #require(MoveExplanation(history: line, assessment: result))
    }

    @Test(arguments: [false, true])
    func knightForksWithAndWithoutCheck(flip: Bool) throws {
        let quiet = try facts("7k/8/6n1/8/8/3Q1R2/7P/K7 w - - 0 1",
                              "f3f4 h8g8", "h2h3 g6e5 d3d2 e5f3", flip: flip)
        let check = try facts("7k/8/6n1/8/8/3K1R2/7P/8 w - - 0 1",
                              "f3f4 h8g8", "h2h3 g6e5 d3c3 e5f3", flip: flip)
        let advance = flip ? "h6 allows Ne4" : "h3 allows Ne5"
        let rank = flip ? 6 : 3
        #expect(quiet.allowedFork?.reason == "\(advance), forking the queen on d\(rank) and the rook on f\(rank).")
        #expect(check.allowedFork?.reason == "\(advance)+, forking the king on d\(rank) and the rook on f\(rank).")
        for result in [quiet, check] {
            let tried = try #require(result.played)
            let reply = try #require(tried.reply)
            let note = MoveComment(before: tried.first.position, move: reply.move, after: reply.position)
            #expect(note.doubleAttack?.contains("forks") == true)
        }
    }

    @Test(arguments: [false, true])
    func temptingMovesNeedAConfirmedDifference(flip: Bool) throws {
        let rook = "6k1/7p/8/3n4/8/8/P6P/3R2K1 w - - 0 1"
        let examples: [(MoveExplanation.Failure, String, String, String, String)] = [
            (.tempo, "r2qk2r/ppp3pp/4bn2/2bpQ3/8/1n1P4/PP3PPP/RNB1K1NR w - - 0 13",
             "e5e6 d8e7", "a2b3 c5f2", ""),
            (.badTrade, "7k/8/4p3/3p4/2Q5/8/7P/4K3 w - - 0 1", "c4c3 h8g8", "c4d5 e6d5", ""),
            (.failedRecapture, "7k/8/2p1p3/3P4/2Q5/8/7P/4K3 b - - 0 1", "c4c3 h8g8", "c4d5 e6d5", "c6d5"),
            (.wrongPiece, "7k/8/4p3/3p4/2Q1B3/8/7P/4K3 w - - 0 1", "e4d5 e6d5 c4d5", "c4d5 e6d5 e4d5", ""),
            (.wrongOrder, "4r1k1/3Q2p1/2p2qp1/2b5/2P2p2/1P3P2/P5PP/3r1R1K w - - 0 41",
             "d7e8 g8h7 f1d1", "f1d1 f6e5", ""),
            (.ignored, "3r2k1/p5pp/8/8/8/8/P2N3P/6K1 w - - 0 1", "d2f3 g7g6", "a2a3 d8d2", ""),
            (.allowed, "3r2k1/p5pp/8/8/8/5N2/P6P/6K1 w - - 0 1", "a2a3 g7g6", "f3d2 d8d2", ""),
            (.escape, rook, "d1d5 h7h6", "a2a3 d5f6", ""),
            (.defense, "6k1/4p2p/8/3n4/8/8/P6P/3R2K1 w - - 0 1", "d1d5 h7h6", "a2a3 e7e6", ""),
            (.poisonedCapture, "3r2k1/p5pp/8/8/4p3/5P2/P2N3P/6K1 w - - 0 1", "d2b3 e4e3", "f3e4 d8d2", ""),
            (.counterattack, "6k1/7p/8/3n4/8/8/P5KP/3R4 w - - 0 1", "d1d5 h7h6", "a2a3 d5f4 g2f2", ""),
            (.emptyCheck, "6k1/7p/8/3n4/8/8/P6P/3R3K w - - 0 1", "d1d5 h7h6", "d1g1 g8f7", ""),
            (.emptyCapture, "6k1/7p/8/3n4/8/8/1b4K1/r2R4 w - - 0 1", "d1d5 a1a3", "d1a1 b2a1", "")
        ]
        for (type, fen, best, played, prefix) in examples {
            let pair = try facts(fen, best, played, previous: prefix, flip: flip)
            #expect(pair.failure == type, "\(type.rawValue) in \(fen)")
            let text = try #require(pair.comparison, "\(type.rawValue)")
            #expect(text.contains(pair.best.first.san) && text.contains(pair.played!.first.san))
            #expect(text.split(separator: ".").count <= 2)
            #expect(pair.review != nil)
            let split = try facts(fen, best, played, previous: prefix, flip: flip, shortened: true)
            #expect(split.failure == nil)
        }
        let incidental = try facts(rook, "d1d5 h7h6 a2a3", "a2a3 d5f6", flip: flip)
        #expect(incidental.failure != .wrongOrder)
    }

    @Test(arguments: [false, true])
    func sameSkewerButDifferentPiecesAreTakenBack(flip: Bool) throws {
        let start = "3r4/pkq2p2/2p1p1p1/1p4Pp/4r2P/1P1P4/RPP5/2K3Q1 w - - 0 37"
        let rook = "a2a7 b7b8 a7c7 b8c7"
        let queen = "g1a7 b7c8 a7c7 c8c7"
        let pair = try facts(start, rook, queen, flip: flip)
        #expect(pair.failure == .wrongPiece)
        #expect(pair.comparison?.contains("trades queens") == true)
        #expect(pair.comparison?.contains("gives up a rook for the queen") == true)
        let partial = try facts(start, rook, "g1a7 b7c8 a7c7", flip: flip)
        #expect(partial.followUpTrade == nil)
        let reversed = try facts(start, queen, rook, flip: flip)
        #expect(reversed.followUpTrade == nil)
    }

    @Test(arguments: [false, true])
    func threatsNeedAnActualPayoff(flip: Bool) throws {
        let start = "6k1/7p/8/3n4/8/8/P6P/R5K1 w - - 0 1"
        let created = try facts(start, "a1d1 h7h6 d1d5", "a2a3 d5f6", flip: flip)
        #expect(created.created?.isNew == true)
        #expect(created.puzzle?.contains("knight") == true)
        let escape = try facts(start, "a1d1 d5f6", "a2a3 d5f6", flip: flip)
        #expect(escape.created == nil)
        let same = try facts("6k1/7p/8/3n4/8/8/P6P/3R2K1 w - - 0 1", "a2a3 h7h6 d1d5", "a2a4 d5f6", flip: flip)
        #expect(same.created == nil)
        let opposition = try facts("8/4k3/8/8/4K3/3P4/8/8 w - - 0 1", "e4e5 e7d7", "e4d5 e7d7", flip: flip)
        #expect(opposition.puzzle?.contains("opposition") == true)
        #expect(opposition.comparison?.contains("opposition") == true)
    }

    @Test func doNotQuoteUnsettledOrConflictingAmounts() throws {
        let root = try Position(fen: "6k1/p6p/8/2p5/1P6/8/5PP1/6KQ w - - 0 1")
        let history = try LabLine(start: root)
        let trade = ["b4c5", "a7a6", "h1h7"]
        let partial = try #require(VerifiedVariation(history: history, early: trade, late: trade))
        #expect(partial.material == nil)
        let disagreed = try #require(VerifiedVariation(history: history, early: Array(trade.prefix(2)),
                                                      late: trade + ["g8h7"]))
        #expect(disagreed.material == nil)
        let unknown = try facts("8/7k/2N1n3/1N3n2/3R4/1N3n2/2N1n3/7K b - - 1 1", "e6d4", "h7h8")
        #expect(unknown.created == nil && unknown.failure == nil)
    }

    @Test func trapMustMatchTheVisiblePositionAndCapture() throws {
        let board = try Position(fen: "3r2k1/p5pp/8/8/8/8/P2N3P/6K1 w - - 0 1")
        let moves = ["a2a3", "d8d2"]
        let steps = try #require(board.replay(moves))
        let refuted: Set<Move> = [steps[1].move]
        #expect(steps[0].position.conflicts(with: refuted, from: board, lines: [moves]))
        #expect(!steps[1].position.conflicts(with: refuted, from: board, lines: [moves]))
        #expect(!steps[0].position.conflicts(with: [], from: board, lines: [moves]))
    }
}
