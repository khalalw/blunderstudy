import Foundation
import Testing
@testable import TrainerCore

struct TacticalLineTests {
    private let examples: [(Motif, String, [String])] = [
        (.discovery, "4q1k1/5ppp/8/8/4N3/8/8/4R1K1 w - - 0 1", ["e4f6","g7f6","e1e8"]),
        (.deflection, "3r2k1/5ppp/8/3q4/8/8/6B1/R5K1 w - - 0 1", ["a1a8","d8a8","g2d5"]),
        (.overload, "n2r2k1/1p3ppp/8/3q4/8/8/6B1/R5K1 w - - 0 1", ["a1a8","d8a8","g2d5"]),
        (.decoy, "7k/6pp/8/4N2Q/2B5/8/1K6/R7 w - - 0 1", ["h5h7","h8h7","a1h1"]),
        (.trap, "k6n/5p2/6p1/8/8/8/3B4/6K1 w - - 0 1", ["d2c3","a8b8","c3h8"]),
        (.sacrifice, "5r1k/6pp/4Q2N/8/8/q7/5PPP/6K1 w - - 0 1", ["e6g8","f8g8","h6f7"]),
        (.deflection, "3r2k1/5ppp/8/3n4/8/4B3/6B1/6K1 w - - 0 1", ["e3g5","d8e8","g2d5"]),
        (.overload, "3r2k1/1P3ppp/8/3q4/8/8/6B1/6K1 w - - 0 1", ["b7b8q","d8b8","g2d5"]),
        (.decoy, "7k/6pp/8/4N2Q/2B5/8/1K6/R5Q1 w - - 0 1", ["h5h7","h8h7","g1g6","h7h8","g6h5"]),
        (.discovery, "4r1k1/8/8/4n3/8/8/5PPP/4Q1K1 b - - 0 1", ["e5f3","g2f3","e8e1"])
    ]

    @Test func legalMechanismsAndBothProofs() throws {
        for (motif, fen, moves) in examples {
            let board = try Position(fen: fen)
            let screen = TacticalLine(root: board)
            let steps = try #require(board.replay(moves))
            let facts = screen.facts(moves)
            #expect(facts.contains { $0.motif == motif }, "Missing \(motif)")
            #expect(screen.facts(Array(moves.prefix(2))).isEmpty)
            #expect(screen.facts(moves + ["a1a1"]).isEmpty)

            let body = steps.map(\.san).joined(separator: " ")
            let result = board.turn == .white ? "1-0" : "0-1"
            let data = Data("[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(body) \(result)".utf8)
            let game = try #require(PGN.parse(data).games.first)
            let item = LibraryGame(game: game, side: board.turn, imported: .now)
            let decision = try #require(Decision(.game(item.id, 0), library: [item]))
            let proof = SearchWitness(discovery: moves[0], best: moves, played: moves)
            var saved = Assessment(best: moves[0], bestLine: moves, playedLine: moves, verdict: "", detail: "",
                                   stable: true, grade: .sound, witness: proof, tacticalTrace: moves)
            #expect(!saved.tacticalNotes(for: decision).isEmpty, "Missing \(motif) evidence")
            saved.tacticalTrace = TacticalLine.agreed(moves, [moves[0], "a2a3"])
            #expect(saved.tacticalNotes(for: decision).isEmpty)
            saved.tacticalTrace = moves
            saved.witness = SearchWitness(discovery: moves[0], best: [moves[0]], played: moves)
            #expect(saved.tacticalNotes(for: decision).isEmpty)
        }
    }

    @Test func intermediateRequiresActualCaptureHistory() throws {
        let previous = try Position(fen: "3q1rkr/5ppp/8/3P3N/8/8/6B1/6K1 b - - 0 1")
        let take = try #require(previous.parse("d8d5"))
        let board = previous.playing(take)
        let moves = ["h5f6", "g7f6", "g2d5"]
        let probe = TacticalLine(root: board, previous: previous, previousMove: take)
        #expect(probe.facts(moves).contains { $0.motif == .intermediate })
        #expect(!TacticalLine(root: board).facts(moves).contains { $0.motif == .intermediate })
    }

    @Test func delayedAndDeclinedOffersAreDifferent() throws {
        let board = try Position(fen: "r6k/4n1pp/8/5N2/8/8/5PPP/3R2K1 w - - 0 1")
        let line = ["d1d8","e7g8","f5h6","a8d8","h6f7"]
        let screen = TacticalLine(root: board)
        #expect(board.showsSacrifice(line))
        #expect(screen.facts(line).first { $0.motif == .sacrifice }?.text.contains("Rxd8") == true)
        #expect(!board.showsSacrifice(Array(line.prefix(3))))
        #expect(screen.facts(Array(line.prefix(3))).contains { $0.motif == .offer })
        let result = Assessment(best: line[0], bestLine: line, playedLine: line, verdict: "", detail: "",
                                stable: true, grade: .sound, witness: SearchWitness(discovery: line[0], best: line, played: line))
        let proof = MoveComparison(gap: 201, floor: 1200, otherLine: ["h2h3"], sacrifice: true)
        #expect(proof.valid(for: result, at: board))
        var historical = result
        historical.comparison = MoveComparison(gap: 201, floor: 1200, otherLine: ["h2h3"], sacrifice: false)
        #expect(historical.quality(at: board) == .brilliant)
        var short = historical
        short.witness = SearchWitness(discovery: line[0], best: line, played: Array(line.prefix(3)))
        #expect(short.quality(at: board) == .only)
        #expect(!proof.valid(for: short, at: board))
    }

    @Test func pawnIntermezzoAndRemovedGuard() throws {
        let prior = try Position(fen: "6k1/5pp1/2p5/3P4/8/5B2/8/4R1K1 b - - 0 1")
        let capture = try #require(prior.parse("c6d5"))
        let line = TacticalLine(root: prior.playing(capture), previous: prior, previousMove: capture)
        #expect(line.facts(["e1e8","g8h7","f3d5"]).contains { $0.motif == .intermediate })
        let board = try Position(fen: "3rk3/8/8/3r2B1/8/8/6B1/6K1 w - - 0 1")
        let moves = ["g5d8","e8d8","g2d5"]
        #expect(TacticalLine(root: board).facts(moves).contains { $0.motif == .removal })
        let spare = try Position(fen: "3rk3/8/2p5/3r2B1/8/8/6B1/6K1 w - - 0 1")
        #expect(!TacticalLine(root: spare).facts(moves).contains { $0.motif == .removal })
    }

    @Test func escapesAndRecapturesWithholdFindings() throws {
        let escape = try Position(fen: "k6n/5p2/8/8/8/8/3B4/6K1 w - - 0 1")
        #expect(escape.replay(examples[4].2) != nil)
        #expect(TacticalLine(root: escape).facts(examples[4].2).isEmpty)
        let recapture = try Position(fen: "r3q1k1/5ppp/8/8/4N3/8/8/4R1K1 w - - 0 1")
        #expect(recapture.replay(examples[0].2 + ["a8e8"]) != nil)
        #expect(TacticalLine(root: recapture).facts(examples[0].2).isEmpty)
        let secondGuard = try Position(fen: "n2r2k1/5ppp/8/3q4/8/8/6B1/R5K1 w - - 0 1")
        #expect(secondGuard.replay(["a1a8","d5a8"]) != nil)
        #expect(!TacticalLine(root: secondGuard).facts(examples[2].2).contains { $0.motif == .overload })
        let guardRemains = try Position(fen: "3r2k1/5ppp/2p5/3q4/8/8/6B1/R5K1 w - - 0 1")
        #expect(guardRemains.replay(examples[1].2) != nil)
        #expect(TacticalLine(root: guardRemains).facts(examples[1].2).isEmpty)
    }
}
