import Foundation
import Testing
@testable import TrainerCore

struct ReviewActionTests {
    private func game(_ pgn: String, fen: String? = nil) throws -> Game {
        let setup = fen.map { "[SetUp \"1\"]\n[FEN \"\($0)\"]\n\n" } ?? ""
        return try #require(PGN.parse(Data((setup + pgn).utf8)).games.first)
    }

    private func analyzed(_ game: Game, at index: Int, line: String, refuted: Set<Move> = [],
                          score: String = "cp 7 wdl 24 959 17") throws -> String {
        let entry = LibraryGame(game: game, side: game.positions[index].turn, imported: .distantPast)
        let search = try #require(SearchLine("info depth 18 score \(score) pv \(line)"))
        let pair = Comparison(best: search, played: search, practiceTolerance: false)
        var result = pair.assessment(earlier: pair)
        result.witness = SearchWitness(discovery: search.root, best: search.moves, played: search.moves)
        result.scores = MatchedScores(earlyBest: search.expected, earlyPlayed: search.expected,
                                      best: search.expected, played: search.expected, agreed: true)
        let standing = ReviewStanding(pair)
        result.reviewEvidence = .init(early: standing, late: standing, playedWasBest: true)
        var job = GameAnalysis(entry)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .distantPast), at: index, in: entry)
        return game.reviewAction(at: index, analysis: job, refuted: refuted)
    }

    @Test func unscoredBoardEventsAndPriority() throws {
        let opening = try game("1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 4.d3 Nf6 5.O-O O-O 6.c3 d6 7.b4 Bb6 8.a4 a5 1/2-1/2")
        #expect(opening.reviewAction(at: 0, analysis: nil) == "e4 gives the bishop on f1 a path to c4 or b5. The pawn also controls d5 and f5.")
        #expect(opening.reviewAction(at: 2, analysis: nil) == "Nf3 develops the knight with an attack on the undefended pawn on e5.")
        #expect(opening.reviewAction(at: 3, analysis: nil) == "Nc6 protects e5 while developing a knight. The knight and the e5 pawn both control d4.")
        #expect(opening.reviewAction(at: 8, analysis: nil) == "Castles kingside.")
        #expect(opening.reviewAction(at: 12, analysis: nil) == "Attacks the bishop on c5.")
        let take = try #require(opening.positions[13].afterPass?.parse("bxc5"))
        #expect(opening.reviewAction(at: 12, analysis: nil, refuted: [take]) == "A quiet move.")
        #expect(opening.reviewAction(at: 13, analysis: nil) == "Moves the bishop away from the b4 pawn.")
        let long = try game("1.O-O-O 1/2-1/2", fen: "4k3/8/8/8/8/8/8/R3K3 w Q - 0 1")
        #expect(long.reviewAction(at: 0, analysis: nil) == "Castles queenside.")
        let check = try game("1.Rc8+ 1-0", fen: "7k/8/8/8/8/8/2R5/4K3 w - - 0 1")
        #expect(check.reviewAction(at: 0, analysis: nil) == "Gives check.")
        let mate = try game("1.f3 e5 2.g4 Qh4# 0-1")
        #expect(mate.reviewAction(at: 3, analysis: nil).contains("Qh4#"))
    }

    @Test func capturesAndSpecialMoves() throws {
        let trade = try game("1.e4 d5 2.exd5 Qxd5 1/2-1/2")
        #expect(trade.reviewAction(at: 2, analysis: nil) == "Trades pawns.")
        #expect(try analyzed(trade, at: 2, line: "e4d5 d8d5") == "Trades pawns.")
        #expect(trade.reviewAction(at: 3, analysis: nil) == "Qxd5 takes the pawn and lets White develop the knight and attack the queen with Nc3.")
        let ep = try game("1.e4 a6 2.e5 d5 3.exd6 1/2-1/2")
        #expect(ep.reviewAction(at: 4, analysis: nil) == "Takes the pawn en passant.")
        let promotion = try game("1.a8=Q+ 1-0", fen: "7k/P7/8/8/8/8/8/4K3 w - - 0 1")
        #expect(promotion.reviewAction(at: 0, analysis: nil) == "Promotes to a queen.")
        let capture = try game("1.axb8=N 1/2-1/2", fen: "1r5k/P7/8/8/8/8/8/4K3 w - - 0 1")
        #expect(capture.reviewAction(at: 0, analysis: nil) ==
                "axb8=N takes the rook and promotes to a knight. Neither side has enough material to mate.")
    }

    @Test func aQuietMateThreatComesBeforeTheHangingBishop() throws {
        let trapped = try game("1...Qc3 0-1", fen: "k7/8/8/8/8/q7/1P1PPP2/2B1K3 b - - 0 1")
        #expect(trapped.reviewAction(at: 0, analysis: nil) == "Threatens mate with Qxc1#.")
        let entry = try game("1.Rd4 h6 1/2-1/2", fen: "7k/6pp/8/8/2p3R1/8/3b4/K7 w - - 0 1")
        let map = ThreatMap(entry.positions[1], previous: entry.positions[0])
        try #require(map.candidates.contains { $0.isNew && $0.move.uci == "d4d2" })
        #expect(entry.reviewAction(at: 0, analysis: nil) == "Threatens mate with Rd8#.")
        let text = try analyzed(entry, at: 0, line: "g4d4 h7h6")
        #expect(text.contains("Rd8#") && !text.contains("bishop"))
        let forced = try game("1.Qg1 h6 2.Qg7# 1-0", fen: "7k/7p/5K2/8/8/P2P4/5Q2/8 w - - 0 1")
        #expect(try analyzed(forced, at: 0, line: "f2g1 h7h6 g1g7", score: "mate 2 wdl 1000 0 0")
                == "Threatens mate with Qg7#.")
    }

    @Test func aDefenseCanConfirmAThreatUnlessTheCaptureWasRefuted() throws {
        let opening = try game("1.d3 e5 2.Nf3 Nc6 1/2-1/2")
        let take = try #require(opening.positions[3].afterPass?.parse("Nxe5"))
        #expect(try analyzed(opening, at: 2, line: "g1f3 b8c6") == "Threatens the pawn on e5.")
        #expect(try analyzed(opening, at: 2, line: "g1f3 b8c6", refuted: [take]) == "Develops the knight.")
    }

    @Test func offSquareRefundRulesOutBothThreatAndWin() throws {
        let fen = "r5k1/7p/8/3n4/8/8/1N5P/1R4K1 w - - 0 1"
        let trap = try game("1.Rd1 Rb8 2.Rxd5 Rxb2 1/2-1/2", fen: fen)
        let map = ThreatMap(trap.positions[1], previous: trap.positions[0])
        try #require(map.threats.contains { $0.isNew && $0.move.uci == "d1d5" })
        #expect(try analyzed(trap, at: 0, line: "b1d1 a8b8 d1d5 b8b2") == "Rd1 puts the rook on the open d-file.")
        #expect(try analyzed(trap, at: 2, line: "d1d5 b8b2") == "Takes the knight.")
        let win = try game("1.Rd1 h6 2.Rxd5 Kf7 1-0", fen: fen)
        #expect(try analyzed(win, at: 0, line: "b1d1 h7h6 d1d5 g8f7") == "Rd1 attacks the knight on d5. After h6, Rxd5 takes it.")
        #expect(try analyzed(win, at: 2, line: "d1d5 g8f7") == "Wins a knight.")
    }

    @Test func boardFactsSurviveAnIncompleteSearch() throws {
        let opera = try game("1.e4 e5 2.Nf3 d6 3.d4 Bg4 4.dxe5 Bxf3 5.Qxf3 dxe5 6.Bc4 Nf6 7.Qb3 Qe7 8.Nc3 c6 9.Bg5 1-0")
        for (ply, target) in [(5, "knight on f3 to the queen on d1"), (16, "knight on f6 to the queen on e7")] {
            #expect(opera.reviewExplanation(at: ply, analysis: nil)?.contains("pins the \(target)") == true)
        }
        #expect(opera.reviewAction(at: 10, analysis: nil) == "Threatens mate with Qxf7#.")
        let entry = LibraryGame(game: opera, side: .white, imported: .distantPast)
        var job = GameAnalysis(entry)
        let result = Assessment(best: "f1c4", bestLine: ["f1c4"], playedLine: ["f1c4"],
                                verdict: "", detail: "", stable: false)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .distantPast), at: 10, in: entry)
        #expect(opera.reviewExplanation(at: 10, analysis: job)?.contains("Qxf7#") == true)
        let blocked = try game("1.e4 e5 2.Nf3 Nf6 3.Be2 d6 4.d4 Bg4 5.O-O 1-0")
        #expect(blocked.reviewExplanation(at: 7, analysis: nil)?.contains("pins") == false)
        #expect(blocked.reviewExplanation(at: 5, analysis: nil)?.contains("pins") == false)
    }

    @Test func filesAndPawnContactNeedTheRightStructure() throws {
        let game = try game("1.e4 d5 2.exd5 e6 1/2-1/2")
        #expect(game.reviewAction(at: 0, analysis: nil).contains("controls d5"))
        #expect(game.reviewAction(at: 1, analysis: nil) == "Attacks the pawn on e4.")
        #expect(game.reviewAction(at: 2, analysis: nil).contains("half-open for White"))
        #expect(!game.reviewAction(at: 3, analysis: nil).contains("file"))
    }

    @Test func aRealTradeOutranksAnIncidentalPinAndEdgeKnightsAreNotCentral() throws {
        let trade = try game("1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 4.d3 Nf6 5.O-O O-O 6.c3 d6 7.b4 Bb6 8.a4 a5 9.b5 Ne7 10.Nbd2 Ng6 11.Re1 Be6 12.Bxe6 fxe6 1/2-1/2")
        #expect(trade.reviewAction(at: 22, analysis: nil) == "Trades bishops.")
        let rim = try game("1.Nh3 Na6 1/2-1/2")
        for index in [0, 1] {
            #expect(!rim.reviewAction(at: index, analysis: nil).contains("center"))
        }
    }
}
