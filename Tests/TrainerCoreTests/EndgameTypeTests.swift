import Foundation
import Testing
@testable import TrainerCore

struct EndgameTypeTests {
    @Test func typesUseBothArmiesAndAllowPawnsAndPromotedPieces() throws {
        let cases: [(String, EndgameType)] = [
            ("8/8", .pawn), ("8/1rr5", .rook), ("1b6/2N5", .minor),
            ("1n6/8", .minor), ("8/2B5", .minor), ("1q6/1QQ5", .queen),
            ("1q6/2R5", .heavy), ("1r6/2Q5", .heavy),
            ("1b6/2R5", .mixed), ("1q6/2N5", .mixed), ("1r6/1QB5", .mixed)
        ]
        for (ranks, expected) in cases {
            let position = try Position(fen: "6k1/5ppp/8/\(ranks)/8/5PPP/6K1 w - - 0 1")
            #expect(position.endgameType == expected)
        }
    }

    @Test func skillsFollowExchangesAndRecomputeMinimumsForEachType() throws {
        var items = [LibraryGame]()
        var analyses = [String: GameAnalysis]()
        var practice = Practice()
        for index in 0..<3 {
            let pgn = """
            [White "Student"]
            [Black "Opponent \(index)"]
            [SetUp "1"]
            [FEN "r2q2k1/5ppp/8/8/8/8/5PPP/3Q2KR w - - 0 1"]

            1.Qxd8+ Rxd8 2.h3 h6 3.h4 g6 4.g4 Kg7 5.g5 Rd1+ 6.Kh2 Rxh1+ 7.Kxh1 h5 8.Kg2 1/2-1/2
            """
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let item = LibraryGame(game: game, side: .white, imported: .now)
            var job = GameAnalysis(item)
            for ply in item.playerPlies {
                let move = game.moves[ply].uci
                let miss = ply == 2
                let review = GameReportTests().move(played: move, best: miss ? "h2h4" : move,
                                                    before: 1300, after: miss ? 700 : 1300)
                try job.record(review, at: ply, in: item)
            }
            practice.toggleFinding(.skill(.end), at: .game(item.id, 4))
            items.append(item)
            analyses[item.id] = job
        }
        let report = SkillReport(items: items + [items[0]], analyses: analyses, practice: practice)
        let all = try #require(report.groups.first { $0.id == .end })
        let types = report.endgamesByType
        let heavy = try #require(types[.heavy])
        let rook = try #require(types[.rook])
        let pawn = try #require(types[.pawn])
        #expect(heavy.examples.allSatisfy { $0.moment.ply == 0 })
        #expect(heavy.resolved == 3 && heavy.rate == nil)
        #expect(rook.examples.allSatisfy { [2, 6, 8, 10, 12].contains($0.moment.ply) })
        #expect(rook.misses == 3 && rook.distinctGames == 3 && rook.rate != nil)
        #expect(pawn.examples.allSatisfy { $0.moment.ply == 14 })
        #expect(pawn.resolved == 3 && pawn.rate == nil)
        #expect(types.count == 3 && all.distinctGames == 3)
        #expect(types.values.reduce(0) { $0 + $1.resolved } == all.resolved)
        #expect(types.values.reduce(0) { $0 + $1.sound } == all.sound)
        #expect(Set(types.values.flatMap { $0.examples.map(\.id) }) == Set(all.examples.map(\.id)))
        let fewer = SkillReport(items: Array(items.prefix(2)), analyses: analyses, practice: practice)
        #expect(fewer.endgamesByType[.rook]?.rate == nil)
    }
}
