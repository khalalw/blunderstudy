import Foundation
import Testing
@testable import TrainerCore

struct PGNTests {
    @Test func canceledReadNeverVisitsAPartialRecordAndCanRestart() async throws {
        let game = Data("1.e4 e5 2.Nf3 1-0".utf8)
        let check = Task {
            #if os(macOS)
            var reads = 0
            do {
                try PGN.stream(read: {
                    reads += 1
                    if reads > 1 { return nil }
                    withUnsafeCurrentTask { $0?.cancel() }
                    return game
                }, visit: { _ in Issue.record("A cancelled import published a replay") })
                Issue.record("Expected cancellation")
            } catch is CancellationError {}
            #else
            withUnsafeCurrentTask { $0?.cancel() }
            #endif
            let report = PGN.parse(Data())
            #expect(report.games.isEmpty && report.errors == ["Import canceled."])
        }
        try await check.value
        let restarted = PGN.parse(game)
        #expect(restarted.games.map(\.raw) == [game] && restarted.errors.isEmpty)
    }

    @Test func preservesSourceAndIgnoresAnnotatedVariations() throws {
        let pgn = #"""
        [Event "A \"quoted\" \\ game"]
        [White "Zoë"]
        [Black "Another"]
        [Result "1-0"]
        [EndDate "2025.01.02"]
        [EndTime "00:00:00"]
        [Timezone "UTC"]
        [UnrecognizedTag "retained"]

        1.e4!?$6 {A comment [%clk 0:09:55.1]} (1.d4 {[%clk 0:00:01]} (1.c4) d5)
        1...e5 {[%clk 0:09:53]} 2.Nf3 ; 2...invalid
        Nc6 3.Bc4 Bc5 4.O-O 1-0
        """#
        let raw = Data(("\u{feff}" + pgn.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n").utf8)
        let report = PGN.parse(raw)
        #expect(report.errors.isEmpty)
        let game = try #require(report.games.first)
        #expect(game.raw == raw)
        #expect(game.tags["Event"] == "A \"quoted\" \\ game")
        #expect(game.tags["White"] == "Zoë")
        #expect(game.tags["UnrecognizedTag"] == "retained")
        #expect(game.clocks == ["0:09:55.1", "0:09:53", nil, nil, nil, nil, nil])
        #expect(game.san == ["e4", "e5", "Nf3", "Nc6", "Bc4", "Bc5", "O-O"])
        #expect(game.moves.last?.uci == "e1g1")
        #expect(game.positions.count == 8)
        #expect(game.positions.last?.fen == "r1bqk1nr/pppp1ppp/2n5/2b1p3/2B1P3/5N2/PPPP1PPP/RNBQ1RK1 b kq - 5 4")
        #expect(game.finishedAt == Date(timeIntervalSince1970: 1735776000))
    }

    @Test func recoversAfterErrorsAndKeepsSeparateGameBytes() throws {
        let first = "[Event \"One\"]\n\n1. e4 1-0\n\n"
        let invalid = "[Event \"Two\"]\n\n1. e4 Na1 0-1\n\n[Event \"Three\"]\n\n1. e3 *\n\n"
        let last = "[Event \"Four\"]\n[UTCDate \"2024.05.04\"]\n[UTCTime \"03:00:00\"]\n\n1.d4 1/2-1/2"
        let report = PGN.parse(Data((first + invalid + last).utf8))
        #expect(report.errors.count == 2)
        #expect(report.games.map(\.raw) == [Data(first.utf8), Data(last.utf8)])
        #expect(report.games.allSatisfy { $0.finishedAt == nil })
        #expect(report.games.last?.tags["Result"] == "1/2-1/2")
        #expect(PGN.parse(Data(first.utf8)).games.first?.id == report.games.first?.id)
    }

    @Test func malformedCommentDoesNotAbsorbFollowingGame() throws {
        let broken = "[Event \"First\"]\n\n1.e4 { Missing brace\n\n"
        let complete = "[Event \"Second\"]\n\n1.d4 {[%clk 0:09:59]} d5 0-1"
        let report = PGN.parse(Data((broken + complete).utf8))
        #expect(report.errors.count == 1)
        #expect(report.games.map(\.raw) == [Data(complete.utf8)])
    }

    @Test func latin1AndLocalEndTime() throws {
        var data = Data("[Black \"Ren".utf8)
        data.append(0xe9)
        data.append(Data("\"]\n[EndDate \"2025.05.04\"]\n[EndTime \"12:00:00\"]\n[Timezone \"EST\"]\n1.c4 Nf6 0-1".utf8))
        let game = try #require(PGN.parse(data).games.first)
        #expect(game.raw == data)
        #expect(game.tags["Black"] == "René")
        #expect(game.finishedAt == nil)
    }

    @Test(arguments: [
        "in_progress", "incomplete", "In-Progress", "adjourned", "game suspended", "postponed",
        "ongoing", "not_started", "active", "pending", "paused", "Canceled", "interrupted"
    ])
    func rejectsNonterminalStatusEvenWhenResultMatches(_ status: String) {
        for tag in ["Status", "Termination", "GameStatus"] {
            let pgn = "[\(tag) \"\(status)\"]\n[Result \"1-0\"]\n1.e4 e5 1-0"
            let report = PGN.parse(Data(pgn.utf8))
            #expect(report.games.isEmpty)
            #expect(report.errors.count == 1)
        }
    }

    @Test func explicitTimezoneRequiredForFinishDate() throws {
        func finish(_ headers: String) throws -> Date? {
            let pgn = """
            [Site "Chess.com"]
            [Link "https://www.chess.com/game/live/12345"]
            [Termination "Example won by resignation"]
            [Status "finished"]
            [EndDate "2024.01.02"]
            [EndTime "13:45:06"]
            \(headers)

            1.e4 e5 1-0
            """
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            return game.finishedAt
        }
        let expected = Date(timeIntervalSince1970: 1704203106)
        #expect(try finish("[Timezone \"UTC\"]") == expected)
        #expect(try finish("[TimeZone \"gmt\"]") == expected)
        #expect(try finish("") == nil)
        #expect(try finish("[Timezone \"?\"]") == nil)
        #expect(try finish("[Timezone \"UTC\"]\n[TimeZone \"EST\"]") == nil)
    }

    @Test func customStartUnderpromotionAndStalemate() throws {
        let header = "[SetUp \"1\"]\n[FEN \"8/k1P5/2K5/8/8/8/8/8 w - - 0 1\"]\n\n"
        let report = PGN.parse(Data((header + "1.c8=R 1-0").utf8))
        #expect(report.errors.isEmpty)
        let game = try #require(report.games.first)
        #expect(game.moves.first?.uci == "c7c8r")
        #expect(game.positions.last?.fen == "2R5/k7/2K5/8/8/8/8/8 b - - 0 1")
        #expect(PGN.parse(Data((header + "1.c8=Q 1/2-1/2").utf8)).games.count == 1)
        #expect(PGN.parse(Data((header + "1.c8=Q 1-0").utf8)).games.isEmpty)
    }

    @Test func recognizesCanonicalSitesAndKeepsDistinctSources() throws {
        func identity(_ url: String) throws -> String {
            let data = Data("[Site \"\(url)\"]\n\n1.e4 e5 1-0".utf8)
            return try #require(PGN.parse(data).games.first?.id)
        }
        #expect(try identity("https://lichess.org/game/AbCd1234") == "lichess-AbCd1234")
        #expect(try identity("https://lichess.org/game/AbCd1234/white") == "lichess-AbCd1234")
        #expect(try identity("https://lichess.org/AbCd1234/black") == "lichess-AbCd1234")
        #expect(try identity("https://www.chess.com/game/live/12345?x=1") == "chesscom-live-12345")
        #expect(try identity("https://chess.com/game/daily/12345") == "chesscom-daily-12345")
        #expect(try identity("https://chess.com.example.com/game/live/12345").hasPrefix("pgn-"))
        #expect(try identity("City A") != identity("City B"))
    }

    @Test func headerlessCollection() {
        let data = Data("1.f3 e5 2.g4 Qh4# 0-1\n\n1.d4 Nf6 1-0".utf8)
        let report = PGN.parse(data)
        #expect(report.errors.isEmpty)
        #expect(report.games.count == 2)
        #expect(report.games.first?.san.last == "Qh4#")
    }

    @Test(arguments: [
        "", "1. e4 *", "1.e4 e5", "1.e4 1-0 0-1", "1.f3 e5 2.g4 Qh4# 1-0",
        "1.e4 1...e5 2.a9 1-0", "1.e4 {broken 1-0", "1.e4 (1.d4 1-0",
        "[Result \"*\"]\n1. e4 1-0", "[Result \"1-0\"]\n1. e4 0-1", "[Termination \"aborted\"]\n1. e4 0-1",
        "[SetUp \"1\"]\n1. e4 1-0", "[FEN \"wrong\"]\n1.e4 0-1", "[Variant \"Chess960\"]\n1.e4 1-0",
        "[Broken \"abc\\", "[Status \"started\"]\n1.e4 1-0"
    ])
    func rejectsUnsafeRecords(_ source: String) {
        let report = PGN.parse(Data(source.utf8))
        #expect(report.games.isEmpty)
        #expect(report.errors.count == 1)
    }
}
