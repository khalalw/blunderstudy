import Testing
import TrainerCore

struct ThreatMapTests {
    @Test func noThreatsOnStartingBoardOrEvenTrades() throws {
        let start = ThreatMap(Position())
        #expect(start.threats.isEmpty)
        #expect(!start.incomplete)
        #expect(start.hypothetical == .black)
        #expect(start.inspect(-1) == nil)
        #expect(start.inspect(64) == nil)
        #expect(start.inspect(32) == nil)
        #expect(start.inspect(12)?.defenders == [3, 4, 5, 6])

        let equal = try ThreatMap(Position(fen: "7k/8/4p3/3p4/2P5/1P6/8/4K3 w - - 0 1"))
        #expect(equal.threats.isEmpty)
        #expect(equal.inspect(35)?.attackers == [26])
        #expect(equal.inspect(35)?.defenders == [44])
    }

    @Test func discoveredWinComparesBothSidesAndRanksByGain() throws {
        let before = try Position(fen: "6k1/q7/8/8/8/N5p1/7R/R6K w - - 0 1")
        let move = try #require(before.parse("Nc4"))
        let after = before.playing(move)
        let map = ThreatMap(after, previous: before)
        #expect(map.hypothetical == .white)
        #expect(map.threats.map(\.move.uci) == ["a1a7", "a7a1", "g3h2"])
        #expect(map.threats.map(\.gain) == [9, 5, 4])
        #expect(map.threats.map(\.isNew) == [true, true, false])
        #expect(!ThreatMap(after).threats.contains { $0.isNew })
    }

    @Test func newPawnWinPrecedesAnExistingQueenWinEvenAfterVerification() throws {
        let before = try Position(fen: "4k3/7q/1p1p1p2/8/1RR2R1R/8/8/K7 w - - 0 1")
        let move = try #require(before.parse("c4d4"))
        let map = ThreatMap(before.playing(move), previous: before)
        #expect(map.threats.map(\.move.uci) == ["d4d6", "h4h7", "b4b6", "f4f6"])
        #expect(map.threats.map(\.isNew) == [true, false, false, false])
        #expect(map.threats.map(\.gain) == [1, 9, 1, 1])
        #expect(map.keeping(Array(map.candidates.reversed())).threats == map.threats)
    }

    @Test func anotherCaptureOfTheSameVictimSurvivesARejectedFirstChoice() throws {
        let map = try ThreatMap(Position(fen: "7k/8/4p3/3q4/2P5/8/7K/3R4 w - - 0 1"))
        let alternatives = map.candidates.filter { $0.target == 35 }
        #expect(alternatives.map(\.move.uci) == ["c4d5", "d1d5"])
        #expect(map.threats.filter { $0.target == 35 }.map(\.move.uci) == ["c4d5"])
        let second = try #require(alternatives.last)
        #expect(map.keeping([second, second]).threats == [second])
        #expect(map.keeping([]).threats.isEmpty)
    }

    @Test func pinnedDefenderIsIdentifiedAndCannotRecapture() throws {
        let map = try ThreatMap(Position(fen: "k3r3/8/8/8/3p4/2R5/4N3/4K3 b - - 0 1"))
        let info = try #require(map.inspect(18))
        #expect(info.pinned == [12])
        #expect(info.attackers == [27])
        #expect(info.defenders.isEmpty)
        #expect(map.threats.map(\.move.uci) == ["d4c3"])
        #expect(map.threats.first?.gain == 5)
    }

    @Test func noHypotheticalCaptureThroughCheck() throws {
        let map = try ThreatMap(Position(fen: "7k/8/8/8/3p4/2R5/4r3/4K3 w - - 0 1"))
        #expect(map.hypothetical == nil)
        #expect(map.threats.map(\.move.uci) == ["e1e2"])
        #expect(map.inspect(18)?.attackers == [])
        #expect(map.inspect(4)?.attackers == [12])
    }

    @Test func enPassantDistinguishesLandingAndVictimAndPromotionPicksBest() throws {
        let ep = try ThreatMap(Position(fen: "7k/8/8/3pP3/8/8/8/4K3 w - d6 0 2"))
        #expect(ep.threats.map(\.move.uci) == ["e5d6"])
        #expect(ep.threats.first?.target == 35)
        #expect(ep.inspect(35)?.attackers == [36])
        let promo = try ThreatMap(Position(fen: "1r5k/P7/8/8/8/8/8/4K3 w - - 0 1"))
        #expect(promo.candidates.map(\.move.uci) == ["a7b8q", "a7b8r", "a7b8b", "a7b8n"])
        #expect(promo.threats.map(\.move.uci) == ["a7b8q"])
        #expect(promo.threats.first?.gain == 13)
    }

    @Test func budgetExhaustionIsNotEvidenceOfNoThreats() throws {
        let map = try ThreatMap(Position(fen: "8/7k/2N1n3/1N3n2/3R4/1N3n2/2N1n3/7K b - - 1 1"))
        #expect(map.incomplete)
        #expect(!map.threats.contains { $0.target == 27 })
    }
}
