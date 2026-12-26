import Foundation
import Testing
@testable import TrainerCore

struct MistakeCommentTests {
    /// Simulate two budgets on a completed game. Both count a miss, but
    /// the severity changes between them.
    private func note(_ pgn: String, at ply: Int = 0, best: String, played: String,
                      early: String? = nil) throws -> String {
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        var job = GameAnalysis(item)
        func trial(_ first: String, _ last: String, solution: Bool) throws -> MixedTrial {
            let a = solution ? "200 wdl 950 50 0" : "0 wdl 0 900 100"
            let b = solution ? "250 wdl 950 50 0" : "0 wdl 0 900 100"
            let low = try #require(SearchLine("info depth 16 score cp \(a) pv \(first)"))
            let high = try #require(SearchLine("info depth 20 score cp \(b) pv \(last)"))
            let move = try #require(game.positions[ply].parse(high.root))
            return MixedTrial(move: move, early: low, late: high)
        }
        let good = try trial(best, best, solution: true)
        let other = try trial(early ?? played, played, solution: false)
        let result = other.assessment(against: good)
        let review = ReviewedMove(assessment: result, engine: "Simulated", checked: .distantPast)
        if game.positions[ply].turn == item.side {
            try job.record(review, at: ply, in: item)
        } else {
            try job.recordReply(review, at: ply, in: item)
        }
        try #require(job.grade(at: ply) == .miss)
        let text = try #require(game.reviewExplanation(at: ply, analysis: job))
        #expect(game.reviewNote(at: ply, analysis: job, inReport: true)?.text == text)
        #expect(!text.localizedCaseInsensitiveContains("mistake"))
        return text
    }

    @Test func quietMovesNameOnlyTheAgreedReplyForEitherSide() throws {
        let pgn = """
        [SetUp "1"]
        [FEN "1n4k1/1p5p/8/8/8/8/1P5P/1N4K1 w - - 0 1"]

        1.h3 h6 2.Kh2 Kh7 1/2-1/2
        """
        for (ply, best, played, early, choice, reply, other) in [
            (0, "b2b4", "h2h3 b8c6", "h2h3 b8a6", "b4", "Nc6", "Na6"),
            (1, "b7b5", "h7h6 b1c3", "h7h6 b1a3", "b5", "Nc3", "Na3")
        ] {
            let agreed = try note(pgn, at: ply, best: best, played: played)
            #expect(agreed.contains(choice) && agreed.contains("better") && agreed.contains(reply))
            let split = try note(pgn, at: ply, best: best, played: played, early: early)
            #expect(split.contains(choice) && split.contains("better"))
            #expect(!split.contains(reply) && !split.contains(other))
        }
    }

    @Test func queenForRookIsALossButAQueenTradeIsNot() throws {
        let lost = try note("1.b3 d6 2.f4 a5 3.Bb2 g5 4.e4 gxf4 5.c3 Kd7 6.Qe2 e5 7.Qa6 Rxa6 0-1",
                            at: 12, best: "d2d4 e5d4 c3d4", played: "e2a6 a8a6 f1a6 b7a6")
        #expect(lost.contains("Rxa6") && lost.contains("queen"))
        let trade = try note("""
        [SetUp "1"]
        [FEN "q5k1/5ppp/8/8/8/8/4Q2P/R5K1 w - - 0 1"]

        1.Qa6 Qxa6 2.Rxa6 1/2-1/2
        """, best: "e2e3", played: "e2a6 a8a6 a1a6")
        #expect(!trade.contains("loses") && !trade.contains("wins") && !trade.contains("costs"))
    }

    @Test func aLatePawnDoesNotCancelAQueenLossButRecoveringMostOfItDoes() throws {
        // The knight takes on b6 (b3 for Black) beyond the first trade window.
        // Change only the victim. A rook or queen recovers most or all of the loss.
        for (victim, lost) in [("p", true), ("r", false), ("q", false)] {
            for (fen, san, best, trade, later, expected) in [
                ("7k/p7/1\(victim)6/8/8/3pN3/P3Q3/3KR3 w - - 0 1", "Rf1", "e2d3",
                 "e1f1 d3e2 d1e2", "h8g8 a2a3 a7a5 a3a4 g8h7 e2d3 h7g6 e3c4 g6h5 c4b6",
                 "Rf1 allows dxe2+, winning the queen for a pawn. Qxd3 was better."),
                ("3kr3/p3q3/3Pn3/8/8/1\(victim.uppercased())6/P7/7K b - - 0 1", "Rf8", "e7d6",
                 "e8f8 d6e7 d8e7", "h1g1 a7a6 a2a4 a6a5 g1h2 e7d6 h2g3 e6c5 g3h4 c5b3",
                 "Rf8 allows dxe7+, winning the queen for a pawn. Qxd6 was better.")
            ] {
                let pgn = "[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(san) 1/2-1/2"
                let continued = trade + " " + later
                for (early, late) in [(trade, continued), (continued, trade)] {
                    let text = try note(pgn, best: best, played: late, early: early)
                    if lost {
                        #expect(text == expected)
                    } else {
                        #expect(!text.contains("winning the queen") && !text.contains("losing the queen"))
                    }
                }
            }
        }
    }

    @Test func anInterveningTradeOrCheckStillRequiresTheActualRecapture() throws {
        for (fen, san, best, start, take, trade, check, expected) in [
            ("4k3/1p6/n7/8/6b1/5N2/8/2KR1B2 w - - 0 1", "Nd2", "f1g2",
             "f3d2 g4d1", "c1d1", "f1a6 b7a6", "f1b5 e8f8",
             "Nd2 allows Bxd1, winning the rook for a bishop. Bg2 was better."),
            ("2kr1b2/8/5n2/6B1/8/N7/1P6/4K3 b - - 0 1", "Nd7", "f8g7",
             "f6d7 g5d8", "c8d8", "f8a3 b2a3", "f8b4 e1f1",
             "Nd7 allows Bxd8, winning the rook for a bishop. Bg7 was better.")
        ] {
            let pgn = "[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(san) 1/2-1/2"
            for between in [trade, check] {
                let early = "\(start) \(take)"
                let pending = "\(start) \(between)"
                #expect(try note(pgn, best: best, played: "\(pending) \(take)", early: early) == expected)
                #expect(try !note(pgn, best: best, played: pending, early: early).contains("for a bishop"))
            }
        }
    }

    @Test func distinguishWhosePawnPushAndNeverPriceAnUnseenRefund() throws {
        let race = try note("""
        [SetUp "1"]
        [FEN "8/8/p1p2pp1/1k1p3p/5PPP/5P2/2K5/8 w - - 1 52"]

        52.Kd3 f5 1/2-1/2
        """, best: "f4f5", played: "c2d3 f6f5")
        #expect(race.contains("first was better for White"))
        let board = try Position(fen: "3r4/Qpk2ppp/2p1Bn2/8/P3r3/6PP/3q1P2/1R4K1 w - - 1 28")
        let early = ["b1b7", "c7d6", "b7f7", "e4e6", "a7c7", "d6c5"]
        let late = ["b1b7", "c7d6", "b7f7", "e4e1", "g1h2", "e1e6", "a7c7", "d6c5"]
        let line = try #require(VerifiedVariation(history: LabLine(start: board), early: early, late: late, played: true))
        #expect(line.shared.count == 3 && line.shared.last?.change == 2)
        #expect(line.price == nil)
    }
}
