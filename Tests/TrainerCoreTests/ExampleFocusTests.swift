import Foundation
import Testing
@testable import TrainerCore

struct ExampleFocusTests {
    @Test func ranksRatesAndUsesTheSummaryMinimum() {
        let focus = ExampleFocus(games: 12, misses: [.pin: 8, .fork: 9, .skewer: 9, .hanging: 12],
                                 chances: [.pin: 10, .fork: 30, .skewer: 9, .hanging: 12, .endgame: 10],
                                 distinctGames: [.pin: 3, .fork: 7, .skewer: 4, .hanging: 2, .endgame: 4])
        #expect(focus.ranked == [.pin, .fork])
        #expect(focus.rates == [.pin: 0.8, .fork: 0.3])
        #expect(focus.reason(for: .pin) == "Picked because you missed 8 of 10 pins in recent games.")
        #expect(focus.reason(for: .skewer) == nil)
        #expect(focus.select(from: [.fork, .pin], ticket: 0) == .pin)
        #expect(focus.select(from: [.fork, .pin], ticket: 9000) == .fork)
        let fallback = (0..<6).compactMap { focus.select(from: [.skewer, .hanging, .endgame], ticket: $0) }
        #expect(fallback == [.skewer, .hanging, .endgame, .skewer, .hanging, .endgame])
        #expect(focus.select(from: []) == nil)
    }

    @Test func threeMissesRequiredEvenWithEnoughChancesAndGames() {
        let focus = ExampleFocus(games: 3, misses: [.pin: 1, .fork: 2, .mate: 3],
                                 chances: [.pin: 10, .fork: 10, .mate: 10],
                                 distinctGames: [.pin: 3, .fork: 3, .mate: 3])
        #expect(focus.misses == [.pin: 1, .fork: 2, .mate: 3])
        #expect(focus.rates == [.mate: 0.3])
        #expect(focus.ranked == [.mate])
        #expect(focus.reason(for: .fork) == nil)
        let fallback = (0..<4).compactMap { focus.select(from: [.pin, .fork], ticket: $0) }
        #expect(fallback == [.pin, .fork, .pin, .fork])
    }

    @Test func importedPGNsRecomputeBothChancesAfterAnalysisAndCorrections() throws {
        var games = [LibraryGame](), analyses = [String: GameAnalysis]()
        var practice = Practice()
        func focus() -> ExampleFocus { ExampleFocus(games: games, analyses: analyses, practice: practice) }
        for i in 0..<11 {
            let date = i == 0 ? "[Date \"2026.??.??\"]" : i == 1
                ? "[UTCDate \"2026.01.01\"]\n[UTCTime \"11:00:00\"]" : "[Date \"2026.01.02\"]"
            let raw = """
            [Event "Example \(i)"]
            \(date)
            [SetUp "1"]
            [FEN "6k1/5ppp/8/8/3r4/8/5PPP/3R2K1 w - - 0 1"]

            1.\(i < 8 ? "Kf1" : "Rxd4") 1-0
            """
            let game = try #require(PGN.parse(Data(raw.utf8)).games.first)
            #expect(game.playedAt == nil)
            let item = LibraryGame(game: game, side: .white, imported: .distantFuture)
            games.append(item)
            var job = GameAnalysis(item)
            let review = GameReportTests().move(played: game.moves[0].uci, best: "d1d4",
                                                before: 1100, after: i < 8 ? 500 : 1100)
            try job.record(review, at: 0, in: item)
            #expect(focus().ranked.isEmpty)
            analyses[item.id] = job
        }
        games.append(games[1])
        let complete = focus()
        #expect(complete.games == 10)
        #expect(complete.chances == [.hanging: 10, .endgame: 10])
        #expect(complete.misses == [.hanging: 7, .endgame: 7])
        practice.attempts.append(Attempt(id: UUID(), exercise: .game(games[1].id, 0), submitted: .now,
                                         uci: "d1d4", san: "Rxd4"))
        #expect(focus().rates == complete.rates)
        practice.toggleFinding(.skill(.end), at: .game(games[1].id, 0))
        #expect(focus().ranked == [.hanging])
        analyses[games[2].id] = nil
        #expect(focus().chances == [.endgame: 8, .hanging: 9])
        #expect(focus().ranked.isEmpty)
    }

    @Test func hangingExcludesRecapturesTradesAndARefundElsewhere() throws {
        let board = try Position(fen: "6k1/5ppp/8/8/3r4/8/5PPP/3R2K1 w - - 0 1")
        let capture = try #require(board.parse("Rxd4"))
        #expect(board.takesHangingPiece(capture, previous: nil))
        let before = try Position(fen: "6k1/5ppp/8/3r4/3B4/8/5PPP/3R2K1 b - - 0 1")
        #expect(!board.takesHangingPiece(capture, previous: before))
        let guarded = try Position(fen: "3r2k1/5ppp/8/8/3r4/8/5PPP/3R2K1 w - - 0 1")
        #expect(!guarded.takesHangingPiece(capture, previous: nil))
        let trade = try Position(fen: "6k1/5ppp/8/7r/3r4/8/5PP1/3R2KR w - - 0 1")
        let result = Assessment(best: "d1d4", bestLine: ["d1d4", "h5h1"], playedLine: ["d1d4"],
                                verdict: "", detail: "", stable: true, grade: .sound,
                                witness: .init(discovery: "d1d4", best: ["d1d4"], played: ["d1d4"]))
        #expect(trade.takesHangingPiece(capture, previous: nil))
        #expect(!result.winsHangingPiece(on: trade, previous: nil))
    }
}
