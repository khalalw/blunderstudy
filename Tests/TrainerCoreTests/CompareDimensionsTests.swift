import Foundation
import Testing
@testable import TrainerCore

struct CompareDimensionsTests {
    private func rated(_ id: Int, side: BoardPerspective = .white, white: String?, black: String?) throws -> LibraryGame {
        let tags = [
            "[Link \"https://www.chess.com/game/live/\(id)\"]",
            "[White \"\(side == .white ? "Student" : "Guest")\"]",
            "[Black \"\(side == .black ? "Student" : "Guest")\"]",
            "[TimeControl \"600+0\"]",
            white.map { "[WhiteElo \"\($0)\"]" },
            black.map { "[BlackElo \"\($0)\"]" }
        ].compactMap { $0 }.joined(separator: "\n")
        let game = try #require(PGN.parse(Data("\(tags)\n\n1.e4 e5 1-0".utf8)).games.first)
        return LibraryGame(game: game, side: side, imported: .distantPast)
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func opponentUsesTheOriginalRatingScaleAndBothTags(side: BoardPerspective) throws {
        let cases: [(String?, CompareInsights.Opponent)] = [
            ("1399", .lower), ("1400", .similar), ("1600", .similar), ("1601", .higher),
            (nil, .unknown), ("?", .unknown), ("0", .unknown), ("+1500", .unknown), ("4001", .unknown)
        ]
        for (rating, expected) in cases {
            let item = try rated(1, side: side, white: side == .white ? "1500" : rating,
                                 black: side == .black ? "1500" : rating)
            #expect(CompareInsights.Opponent.allCases.filter { $0.includes(item) } == [expected])
        }
    }

    @Test func scoreFiltersGamesByOpponentAndIgnoresPositionMaterial() async throws {
        let items = try [rated(1, white: "1500", black: "1601"),
                         rated(2, side: .black, white: "1701", black: "1600"),
                         rated(3, white: nil, black: "1601"), rated(4, white: "1500", black: "1500")]
        let a = CompareInsights.Filter(material: .behind, opponent: .higher)
        func score(_ other: CompareInsights.Filter) async -> CompareInsights {
            await CompareInsights(items: items + [items[0]], analyses: [:], practice: Practice(),
                                  pool: MaterialPool(items[0]), metric: .score, a: a, b: other)
        }
        let report = await score(.init(material: .behind, opponent: .unknown))
        #expect(!report.sameSamples && report.sharedGames == 0)
        #expect(Set(report.a.examples.map(\.moment.item.id)) == Set(items.prefix(2).map(\.id)))
        #expect(report.b.examples.map(\.moment.item.id) == [items[2].id])
        let same = await score(.init(material: .even, opponent: .higher))
        #expect(same.sameSamples && same.sharedGames == 2)
    }

    @Test(arguments: ["B", "N"])
    func evenMaterialUsesPieceValues(_ minor: String) throws {
        // A rook, minor piece and pawn balance a queen.
        let text = "[SetUp \"1\"]\n[FEN \"k7/7q/8/8/8/8/5P2/KR\(minor)5 w - - 0 1\"]\n\n1.Ka2 1/2-1/2"
        let game = try #require(PGN.parse(Data(text.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        #expect(CompareInsights.Material.even.includes(GameMoment(item: item, ply: 0)))
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func choicesUseTheBoardBeforeTheMoveFromThePlayersSide(side: BoardPerspective) async throws {
        let item = try InsightsTests().game("1.e4 d5 2.exd5 Nf6 3.Nc3 Nxd5 4.Nf3", id: 1, side: side)
        let even = side == .white ? 2 : 1
        let uneven = side == .white ? 4 : 5
        var job = GameAnalysis(item)
        for ply in [even, uneven] {
            let move = item.game.moves[ply].uci
            let line = try #require(SearchLine("info depth 18 score cp 0 wdl 0 1000 0 pv \(move)"))
            let pair = ReviewStanding(Comparison(best: line, played: line, practiceTolerance: false))
            var result = GameReportTests().move(played: move, best: move, before: 1000, after: 1000).assessment
            result.reviewEvidence = ReviewEvidence(early: pair, late: pair, playedWasBest: true)
            try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: ply, in: item)
        }
        for metric in [CompareInsights.Metric.misses, .loss] {
            let report = await CompareInsights(items: [item], analyses: [item.id: job], practice: Practice(),
                                               pool: MaterialPool(item), metric: metric, a: .init(material: .even),
                                               b: .init(material: side == .white ? .ahead : .behind))
            #expect(!report.sameSamples && report.sharedGames == 1)
            #expect(report.a.examples.map(\.moment.ply) == [even])
            #expect(report.b.examples.map(\.moment.ply) == [uneven])
        }
    }

    @Test func firstWinningTurnIsFixedBeforeFilteringMaterial() async throws {
        let item = try InsightsTests().game("1.e4 d5 2.exd5 Nf6 3.Nc3 Nxd5 4.Nf3", id: 1)
        var job = GameAnalysis(item)
        for ply in [2, 4, 6] {
            let move = item.game.moves[ply].uci
            let review = GameReportTests().move(played: move, best: ply == 4 ? "d2d4" : move,
                                                before: 1900, after: ply == 4 ? 1000 : 1900)
            try job.record(review, at: ply, in: item)
        }
        let pool = MaterialPool(item)
        let report = await CompareInsights(items: [item], analyses: [item.id: job], practice: Practice(),
                                           pool: pool, metric: .conversion, a: .init(material: .even), b: .init(material: .ahead))
        #expect(report.a.examples.map(\.moment.ply) == [2] && report.b.examples.isEmpty)
        let conversion = await ConversionInsights(items: [item], analyses: [item.id: job], practice: Practice(),
                                                  pool: pool, material: .ahead)
        let recovery = try #require(conversion.rows.first { $0.id == .recovery }?.examples.first)
        #expect(recovery.moment.ply == 4 && recovery.regained?.ply == 6)
    }

    @Test func tacticalMaterialFollowsThePlayerEvenWhenTheReplyIsUnclearOrAbsent() async throws {
        let games = try (1...3).map {
            try InsightsTests().game($0 == 3 ? "1.e4 d5 2.exd5" : "1.e4 d5 2.exd5 Qxd5", id: $0, side: .black)
        }
        let mistake = GameReportTests().move(played: "e4d5", best: "e4e5", before: 1300, after: 700)
        let reply = GameReportTests().move(played: "d8d5", best: "d8d5", before: 1300, after: 1300)
        var jobs = [String: GameAnalysis]()
        for item in games {
            var job = GameAnalysis(item)
            try job.recordReply(mistake, at: 2, in: item)
            if item.id == games[0].id { try job.record(reply, at: 3, in: item) }
            jobs[item.id] = job
        }
        let pool = MaterialPool(games[0])
        let report = await CompareInsights(items: games, analyses: jobs, practice: Practice(), pool: pool,
                                           metric: .tactics, a: .init(material: .behind), b: .init(material: .even))
        #expect(report.a.examples.map(\.id) == [.game(games[0].id, 3)] && report.b.examples.isEmpty)
        let tactics = await TacticalInsights(items: games, analyses: jobs, practice: Practice(), pool: pool, material: .behind)
        #expect(tactics.yourReplies.full == 1 && tactics.yourReplies.unknown == 1 && tactics.yourReplies.absent == 1)

        // As White the decision is the mistake itself, before taking the pawn.
        let white = LibraryGame(game: games[0].game, side: .white, imported: .distantPast)
        var job = GameAnalysis(white)
        try job.record(mistake, at: 2, in: white)
        try job.recordReply(reply, at: 3, in: white)
        let theirs = await TacticalInsights(items: [white], analyses: [white.id: job], practice: Practice(),
                                           pool: MaterialPool(white), material: .even)
        #expect(theirs.theirReplies.full == 1)
    }
}
