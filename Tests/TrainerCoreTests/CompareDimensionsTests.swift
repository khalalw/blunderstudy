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
        let a = CompareInsights.Filter(phase: .end, endgameType: .rook, material: .behind, opponent: .higher)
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

    @Test func materialSettlesTheExchangeBeforeThePlayersDecision() throws {
        // Classify the board before the last move, even when the player declines the recapture.
        let cases: [(String, BoardPerspective, CompareInsights.Material)] = [
            ("1.e4 d5 2.exd5 Nf6", .black, .even),
            ("1.d4 e5 2.Nf3 exd4 3.Nxd4", .white, .even),
            ("1.e4 e5 2.Nf3 Nc6 3.d4 exd4 4.Nxd4 Nxd4 5.Qxd4", .white, .even),
            ("1.e4 e5 2.Nf3 Nf6 3.Nc3 d5 4.exd5 Nxd5 5.Nxd5 Qxd5", .black, .even),
            ("1.d4 d6 2.e4 e5 3.dxe5 dxe5 4.Qxd8+ Kxd8", .black, .even),
            ("1.d4 d6 2.e4 e5 3.dxe5 dxe5 4.Nf3 Qxd1+ 5.Kxd1", .white, .even),
            ("1.e4 a6 2.e5 d5 3.exd6 cxd6", .black, .even), // En passant lands on d6.
            ("1.d4 e5 2.Nf3 e4 3.Ne5 d6 4.Nc3 dxe5 5.dxe5", .white, .behind),
            ("1.e4 d5 2.e5 Nf6 3.d4 Ne4 4.f3 Nc6 5.fxe4 dxe4", .black, .behind),
            ("1.e4 e5 2.Ba6 bxa6 3.Nf3", .white, .behind), // No recapture.
            ("1.e4 e5 2.Nf3 Ba3 3.bxa3 Nc6", .black, .behind),
            ("1.e4 d5 2.Nc3 h6 3.exd5 Nf6", .black, .behind), // Qxd5 loses the queen to Nxd5.
            ("1.e4 e5 2.d4 Qg5 3.Nf3 Qxc1 4.Qxc1", .white, .ahead)
        ]
        for (moves, side, expected) in cases {
            let item = try InsightsTests().game(moves, id: 1, side: side)
            let moment = GameMoment(item: item, ply: item.game.moves.count - 1)
            #expect(CompareInsights.Material.allCases.filter { $0.includes(moment) } == [expected], "\(moves)")
        }
    }

    @Test func incompleteExchangeKeepsTheCurrentBoardCount() throws {
        // The same dense d4 exchange as ExchangeEvidenceTests exceeds the search limit.
        let pgn = """
        [SetUp "1"]
        [FEN "8/7k/2N1n3/1N3n2/3R4/1N3n2/2N1n3/7K b - - 1 1"]

        1...N6xd4 1/2-1/2
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let move = try #require(game.moves.first)
        let capture = try #require(game.positions[0].captureFact(move))
        #expect(!capture.recapturers.isEmpty && capture.gain == nil)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        #expect(CompareInsights.Material.even.includes(GameMoment(item: item, ply: 1)))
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

    private func review(_ played: String, best: String, before: Int, after: Int) throws -> ReviewedMove {
        let a = try #require(SearchLine("info depth 18 score cp \(before) wdl 0 1000 0 pv \(best)"))
        let b = try #require(SearchLine("info depth 18 score cp \(after) wdl 0 1000 0 pv \(played)"))
        let pair = ReviewStanding(Comparison(best: a, played: b, practiceTolerance: false))
        var result = GameReportTests().move(played: played, best: best, before: 1000 + before,
                                            after: 1000 + after).assessment
        result.reviewEvidence = ReviewEvidence(early: pair, late: pair, playedWasBest: best == played)
        return ReviewedMove(assessment: result, engine: "Fixture", checked: .now)
    }

    @Test func everyPositionMeasureUsesTheSettledMaterialAtThePlayersTurn() async throws {
        let games = try (1...3).map {
            try InsightsTests().game($0 == 3 ? "1.e4 d5 2.exd5" : "1.e4 d5 2.exd5 Qxd5", id: $0, side: .black)
        }
        let mistake = try review("e4d5", best: "e4e5", before: 0, after: -400)
        let reply = try review("d8d5", best: "d8d5", before: 400, after: 400)
        var jobs = [String: GameAnalysis]()
        for item in games {
            var job = GameAnalysis(item)
            try job.recordReply(mistake, at: 2, in: item)
            if item.id == games[0].id { try job.record(reply, at: 3, in: item) }
            jobs[item.id] = job
        }
        let pool = MaterialPool(games[0])
        for metric in [CompareInsights.Metric.misses, .loss, .conversion, .tactics] {
            let report = await CompareInsights(items: games, analyses: jobs, practice: Practice(), pool: pool,
                                               metric: metric, a: .init(material: .even), b: .init(material: .behind))
            #expect(report.a.examples.map(\.id) == [.game(games[0].id, 3)] && report.b.examples.isEmpty, "\(metric)")
        }
        let tactics = await TacticalInsights(items: games, analyses: jobs, practice: Practice(), pool: pool, material: .even)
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

    @Test func endgameTypeRequiresAnExplicitEndgamePhase() {
        for phase: Skill? in [nil, .opening, .middle] {
            let plain = CompareInsights.Filter(phase: phase)
            #expect(CompareInsights.Filter(phase: phase, endgameType: .pawn) == plain)
            var filter = CompareInsights.Filter(phase: .end, endgameType: .rook)
            filter.phase = phase
            #expect(filter == plain)
            filter.endgameType = .queen
            filter.phase = .end
            #expect(filter.endgameType == nil)
        }
    }

    func changingEndgame(_ id: Int) throws -> LibraryGame {
        // Mixed pieces at entry, a rook just before White recaptures, then only pawns.
        let pgn = """
        [White "Student"]
        [Black "Guest \(id)"]
        [EndDate "2026.10.10"]
        [EndTime "12:00:00"]
        [Timezone "UTC"]
        [SetUp "1"]
        [FEN "3r3k/1p5p/8/3B4/4P3/8/PP6/7K b - - 0 1"]

        1...Rxd5 2.exd5 h6 3.a3 1-0
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        return LibraryGame(game: game, side: .white, imported: .distantPast)
    }

    @Test func endgameTypeUsesTheActualBoardBeforeThePlayersMove() async throws {
        let item = try changingEndgame(1)
        var job = GameAnalysis(item)
        try job.recordReply(review("d8d5", best: "d8d7", before: 0, after: -400), at: 0, in: item)
        try job.record(review("e4d5", best: "e4d5", before: 400, after: 400), at: 1, in: item)
        try job.record(review("a2a3", best: "a2a3", before: 400, after: 400), at: 3, in: item)
        let jobs = [item.id: job], practice = Practice()
        for metric in [CompareInsights.Metric.misses, .loss, .conversion, .tactics] {
            let report = await CompareInsights(items: [item], analyses: jobs, practice: practice,
                                               pool: MaterialPool(item), metric: metric,
                                               a: .init(phase: .end, endgameType: .rook, material: .ahead),
                                               b: .init(phase: .end, endgameType: .pawn, material: .ahead))
            #expect(!report.sameSamples && report.sharedGames == 1)
            #expect(report.a.examples.map(\.id) == [.game(item.id, 1)], "\(metric)")
            let queue = practice.insightItems(report.a.examples.map(\.moment), games: [item], analyses: jobs)
            #expect(queue == [.game(item.id, 1)])
            // A later win in the pawn ending cannot replace the first win or the reply.
            let later = metric == .misses || metric == .loss
            #expect(report.b.examples.map(\.moment.ply) == (later ? [3] : []), "\(metric)")
        }
    }
}
