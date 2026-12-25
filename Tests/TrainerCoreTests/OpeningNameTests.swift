import Foundation
import Testing
@testable import TrainerCore

struct OpeningNameTests {
    private func parse(_ pgn: String) throws -> Game {
        let data = Data(pgn.utf8)
        let game = try #require(PGN.parse(data).games.first)
        #expect(game.raw == data)
        return game
    }

    @Test func lastMatchIncludesTheFinalBoardAndSurvivesUnlistedMoves() throws {
        #expect(OpeningNames.byPosition.count == 3_865)
        let normal = try parse("1.d4 d5 2.c4 1-0")
        let transposed = try parse("""
        [Opening "Recorded name"]
        [ECO "A10"]

        1.c4 {a note} d5 2.d4 (2.Nf3) h6 3.h3 1-0
        """)
        #expect(normal.openingName == "D06 · Queen's Gambit")
        #expect(transposed.openingName == normal.openingName)
        #expect(transposed.tags["Opening"] == "Recorded name")
        #expect(transposed.tags["ECO"] == "A10")
        let item = LibraryGame(game: transposed, side: .black, imported: .distantPast)
        #expect(item.record.raw == transposed.raw)
        #expect(try #require(PGN.parse(item.record.raw).games.first).openingName == normal.openingName)
    }

    @Test func namesRespectThePositionIncludingLegalEnPassant() throws {
        let pieces = "rnbqkbnr/pp1p1ppp/8/2pPp3/8/8/PPP1PPPP/RNBQKBNR"
        func lookup(_ state: String) throws -> String? {
            let board = try Position(fen: "\(pieces) \(state)")
            return OpeningNames.byPosition[board.referenceKey]
        }
        #expect(try lookup("w KQkq e6 0 27") == "A44 · Benoni Defense: Old Benoni")
        #expect(try lookup("w KQkq - 0 27") == nil)
        #expect(try lookup("w KQ e6 0 27") == nil)
        let e4 = "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR"
        let inactive = try Position(fen: "\(e4) b KQkq e3 0 42")
        let otherTurn = try Position(fen: "\(e4) w KQkq - 0 42")
        #expect(OpeningNames.byPosition[inactive.referenceKey] == "B00 · King's Pawn Game")
        #expect(OpeningNames.byPosition[otherTurn.referenceKey] == nil)
    }

    @Test func onlyStandardStartsCanFallBackToTags() throws {
        let tags = ["Opening": "  Custom tag  ", "ECO": "E10"]
        #expect(OpeningNames.last(in: [Position()], tags: tags) == "Custom tag")
        #expect(OpeningNames.last(in: [Position()], tags: ["Opening": "?", "ECO": "E10"]) == "E10")
        #expect(OpeningNames.last(in: [Position()], tags: ["Opening": " ", "ECO": "-"]) == nil)

        let headers = """
        [SetUp "1"]
        [Opening "Recorded name"]
        [ECO "A10"]
        """
        let ending = try parse("""
        \(headers)
        [FEN "7k/8/8/8/8/8/P7/K7 w - - 0 1"]

        1.a3 1-0
        """)
        #expect(ending.openingName == nil)
        let middlegame = try parse("""
        \(headers)
        [FEN "rnbqkbnr/ppp1pppp/8/3p4/2PP4/8/PP2PPPP/RNBQKBNR b KQkq - 1 41"]

        41...h6 0-1
        """)
        #expect(middlegame.openingName == "D06 · Queen's Gambit")
    }

    @Test func explorerNamesOnlyItsOwnPathAndKeepsThePlayedPly() throws {
        let game = try parse("1.d4 d5 2.c4 h6 3.h3 1-0")
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let path = try parse("1.c4 d5 2.d4 h6 1-0").moves
        func explore(_ plies: Int) -> OpeningExplorer {
            OpeningExplorer(games: [item], analyses: [:], pool: MaterialPool(item), side: .white,
                            days: nil, path: Array(path.prefix(plies)))
        }
        #expect(explore(0).openingName == nil)
        #expect(explore(1).openingName == "A10 · English Opening")
        let match = explore(3)
        #expect(match.openingName == game.openingName)
        #expect(match.branches.first?.games.first?.ply == 3)
        #expect(explore(4).openingName == match.openingName)
    }

    @Test func recognizingANameDoesNotExtendTheReviewBookOrChangeGrades() throws {
        let game = try parse("1.c4 d5 2.d4 1-0")
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        var job = GameAnalysis(item)
        #expect(game.openingName == "D06 · Queen's Gambit")
        #expect(game.quality(at: 0, analysis: job) == .book)
        #expect(game.quality(at: 2, analysis: job) == nil)
        let result = Assessment(best: "g1f3", bestLine: ["g1f3"], playedLine: ["d2d4"],
                                verdict: "Miss", detail: "", stable: true, grade: .miss,
                                witness: SearchWitness(discovery: "g1f3", best: ["g1f3"], played: ["d2d4"]),
                                scores: MatchedScores(earlyBest: 1100, earlyPlayed: 800, best: 1100, played: 800, agreed: true))
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 2, in: item)
        #expect(game.quality(at: 2, analysis: job) == .mistake)
        #expect(GameReport(item: item, analysis: job).moves[2]?.assessment.grade == .miss)
    }
}
