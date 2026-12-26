import Foundation
import Testing
@testable import TrainerCore

struct CaptureCommentTests {
    /// These are complete games, so the note may use the actual reply.
    private func comments(_ pgn: String) throws -> [String] {
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let end = try #require(game.positions.last)
        try #require(end.inCheck && end.legalMoves.isEmpty)
        return try game.moves.indices.map { index in
            let text = try #require(game.reviewExplanation(at: index, analysis: nil))
            #expect(game.reviewNote(at: index, analysis: nil, inReport: true)?.text == text)
            #expect(text.split(separator: ".").count <= 2)
            return text
        }
    }

    @Test func operaGameNamesBothSidesOfTheExchangeAndKeepsTheThreat() throws {
        let notes = try comments("""
        1.e4 e5 2.Nf3 d6 3.d4 Bg4 4.dxe5 Bxf3 5.Qxf3 dxe5 6.Bc4 Nf6 7.Qb3 Qe7 8.Nc3 c6
        9.Bg5 b5 10.Nxb5 cxb5 11.Bxb5+ Nbd7 12.O-O-O Rd8 13.Rxd7 Rxd7 14.Rd1 Qe6
        15.Bxd7+ Nxd7 16.Qb8+ Nxb8 17.Rd8# 1-0
        """)
        #expect(notes[5].hasPrefix("Bg4 pins the knight on f3 to the queen on d1."))
        #expect(notes[7] == "Bxf3 takes the knight. White took the bishop back with Qxf3.")
        #expect(notes[8] == "Takes back the bishop.")
        #expect(notes[9] == "dxe5 takes the pawn and opens the d-file.")
        #expect(notes[10] == "Threatens mate with Qxf7#.")
        #expect(notes[18].hasPrefix("Nxb5 takes the pawn and offers the knight."))
        #expect(notes[18].contains("cxb5 opened the diagonal for Bxb5+"))
        #expect(notes[28] == "Bxd7+ takes the rook and forks the king on e8 and the queen on e6.")
        #expect(notes[30].contains("clearing the d-file for Rd8#"))
    }

    @Test func ruyLopezExchangeCanBeMetByTheSupposedlyPinnedPawn() throws {
        let notes = try comments("""
        1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 4.Bxc6 dxc6 5.O-O Bg4 6.h3 h5 7.hxg4 hxg4 8.Nxe5 Qh4
        9.f4 g3 10.Qh5 Qxh5 11.Rf3 Qh1# 0-1
        """)
        #expect(notes[6] == "Bxc6 takes the knight. Black took the bishop back with dxc6.")
        #expect(notes[7] == "dxc6 takes the bishop and leaves Black with doubled pawns on c7 and c6.")
        #expect(notes[9] == "Bg4 pins the knight on f3 to the queen on d1.")
    }

    @Test func londonDevelopmentAndDirectAimTakePriority() throws {
        let notes = try comments("""
        1.d4 d5 2.Bf4 c5 3.e3 Nc6 4.Nf3 Nf6 5.c3 e6 6.Nbd2 Bd6 7.Bg3 O-O 8.Bd3 b6
        9.Ne5 Bb7 10.h4 Qc7 11.f4 a6 12.Qf3 b5 13.Bf2 c4 14.Bc2 a5 15.g4 b4
        16.g5 Nd7 17.Qh5 g6 18.Qh6 bxc3 19.h5 cxd2+ 20.Kf1 c3 21.hxg6 fxg6 22.Qxh7# 1-0
        """)
        #expect(notes[5] == "Develops the knight.")
        #expect(notes[14] == "Bd3 aims at h7, next to Black’s king.")
        #expect(notes[15] == "b6 opens a diagonal for the bishop on c8.")
        #expect(notes[42].hasPrefix("Qxh7# takes the pawn and delivers checkmate."))
    }

    @Test func centerCapturesAndQuietPushesFromEitherSide() throws {
        for (fen, uci, push) in [
            ("7k/8/8/3p4/4P3/8/8/7K w - - 0 1", "e4d5", "e4e5"),
            ("7k/8/8/4p3/3P4/8/8/7K b - - 0 1", "e5d4", "e5e4")
        ] {
            let board = try Position(fen: fen)
            let capture = try #require(board.parse(uci))
            let san = board.san(capture)
            let text = "[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(san) 1/2-1/2"
            let game = try #require(PGN.parse(Data(text.utf8)).games.first)
            #expect(game.reviewExplanation(at: 0, analysis: nil)?.hasPrefix("\(san) takes the pawn") == true)
            #expect(PracticeLesson.line(from: board, moves: [uci])?.hasPrefix("\(san) takes the pawn") == true)
            #expect(PracticeLesson.line(from: board, moves: [push])?.contains("takes the pawn") != true)
        }
    }

    @Test func takingTheSamePawnNamesItOnceInBothReviewViews() throws {
        for (fen, played, better, other) in [
            ("7k/8/4n3/8/3p1p2/4P3/2N5/K7 w - - 0 1", "Nxd4", "exd4", "exf4"),
            ("k7/2n5/4p3/3P1P2/8/4N3/8/7K b - - 0 1", "Nxd5", "exd5", "exf5")
        ] {
            let text = "[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(played) 1/2-1/2"
            let game = try #require(PGN.parse(Data(text.utf8)).games.first)
            let board = game.positions[0], move = game.moves[0]
            let item = LibraryGame(game: game, side: board.turn, imported: .distantPast)
            var job = GameAnalysis(item)
            for alternative in [better, other] {
                let best = try #require(board.parse(alternative)).uci
                let result = Assessment(best: best, bestLine: [best], playedLine: [move.uci],
                                        verdict: "Miss", detail: "", stable: true, grade: .miss,
                                        witness: .init(discovery: best, best: [best], played: [move.uci]),
                                        scores: .init(earlyBest: 1100, earlyPlayed: 800, best: 1100, played: 800, agreed: true))
                try job.record(.init(assessment: result, engine: "Fixture", checked: .distantPast), at: 0, in: item)
                let note = try #require(game.reviewExplanation(at: 0, analysis: job))
                #expect(note == game.reviewNote(at: 0, analysis: job, inReport: true)?.text)
                if alternative == better {
                    #expect(note == "\(played) takes the pawn, but taking with \(better) was better.")
                } else {
                    #expect(note.hasPrefix("\(played) takes the pawn, but \(other) was better."))
                }
            }
            let observation = MoveComment(before: board, move: move, after: game.positions[1])
            let take = try #require(board.parse(better))
            #expect(observation.alternativeCapture(take, action: "\(better) wins a pawn.") == nil)
            #expect(observation.alternativeCapture(take, action: "\(better) takes back the pawn.") ==
                    "\(played) takes the pawn, but taking with \(better) was better.")
        }
    }

    @Test func enPassantAndAnOrdinaryCaptureCanRemoveTheSamePawn() throws {
        for (fen, rook, pawn) in [
            ("7k/8/8/3pP3/8/8/8/K2R4 w - d6 0 2", "Rxd5", "exd6"),
            ("k2r4/8/8/8/3Pp3/8/8/7K b - d3 0 2", "Rxd4", "exd3")
        ] {
            let board = try Position(fen: fen)
            let direct = try #require(board.parse(rook))
            let ep = try #require(board.parse(pawn))
            let comment = MoveComment(before: board, move: direct, after: board.playing(direct))
            #expect(comment.alternativeCapture(ep, action: "\(pawn) takes the pawn en passant.") ==
                    "\(rook) takes the pawn, but taking with \(pawn) en passant was better.")
            let reverse = MoveComment(before: board, move: ep, after: board.playing(ep))
            #expect(reverse.alternativeCapture(direct, action: "\(rook) takes the pawn.") ==
                    "\(pawn) takes the pawn en passant, but taking with \(rook) was better.")
        }
    }

    @Test func allCapturesInTheSyntheticGamesNameTheVictimFirst() throws {
        let url = try #require(Bundle.module.url(forResource: "reference", withExtension: "pgn", subdirectory: "Fixtures"))
        let games = PGN.parse(try Data(contentsOf: url)).games
        try #require(games.count == 100)
        var count = 0
        for game in games {
            for index in game.moves.indices where game.positions[index].captures(game.moves[index]) {
                let target = game.positions[index].pieces[game.moves[index].to]
                let victim = target == " " ? "pawn" : TacticalOpportunity.role(target)
                let text = try #require(game.reviewExplanation(at: index, analysis: nil))
                let first = try #require(text.split(separator: ".").first?.lowercased())
                #expect(first.contains("takes the \(victim)") || first.contains("takes back the \(victim)") ||
                        first.hasPrefix("trades ") && first.contains(victim))
                count += 1
            }
        }
        #expect(count == 1_174)
    }
}
