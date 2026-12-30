import Testing
@testable import TrainerCore

struct ThreatMapTests {
    @Test(arguments: [
        ("6k1/4b3/3q1n2/6B1/7Q/8/8/6K1 w - - 0 1", false),
        ("k5r1/4b3/3q1n2/6B1/7Q/8/8/6K1 w - - 0 1", true),
        ("6K1/4B3/3Q1N2/6b1/7q/8/8/6k1 b - - 0 1", false),
        ("K5R1/4B3/3Q1N2/6b1/7q/8/8/6k1 b - - 0 1", true)
    ])
    func queenBehindBishopRequiresALegalFirstCapture(_ fen: String, pinned: Bool) throws {
        let map = try ThreatMap(Position(fen: fen))
        let info = try #require(map.inspect(45)) // f6
        #expect(info.attackers == (pinned ? [] : [38]))
        #expect(info.defenders == [43, 52])
        #expect(info.pinned.contains(38) == pinned)
        #expect(info.supportingAttackers.map(\.square) == (pinned ? [] : [31]))
        #expect(info.supportingAttackers.map(\.front) == (pinned ? [] : [38]))
        #expect(info.supportingDefenders.isEmpty)
        #expect(!map.candidates.contains { $0.target == 45 && $0.move.from == 31 })
    }

    @Test func successiveRooksCanJoinBothSidesOfTheExchange() throws {
        let map = try ThreatMap(Position(fen: "k7/8/r2r1n2/8/5R2/8/5R2/5Q1K b - - 0 1"))
        let info = try #require(map.inspect(45))
        #expect(info.attackers == [29]) // f4
        #expect(info.defenders == [43]) // d6
        #expect(info.supportingAttackers.map(\.square) == [5, 13]) // f1, f2
        #expect(info.supportingAttackers.map(\.front) == [13, 29])
        #expect(info.supportingDefenders.map(\.square) == [40]) // a6
        #expect(info.supportingDefenders.map(\.front) == [43])
    }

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

    @Test func aDefenderCanRecaptureOnlyWhenTheAttackerClearsItsDiagonal() throws {
        let board = try Position(fen: "7k/8/2B2n2/3b4/4P3/8/8/K7 b - - 0 1")
        let bishop = try #require(board.parse("Bxe4"))
        let knight = try #require(board.parse("Nxe4"))
        // Both attacks take e4, but only Bxe4 clears d5 for the bishop on c6.
        #expect(ThreatMap(board).inspect(bishop.to)?.defenders == [42])
        #expect(board.captureFact(bishop)?.recapturers == [42])
        #expect(board.captureFact(knight)?.recapturers == [])
    }

    @Test func noHypotheticalCaptureThroughCheck() throws {
        let map = try ThreatMap(Position(fen: "7k/8/8/8/3p4/2R5/4r3/4K3 w - - 0 1"))
        #expect(map.hypothetical == nil)
        #expect(map.threats.map(\.move.uci) == ["e1e2"])
        #expect(map.inspect(18)?.attackers == [])
        #expect(map.inspect(4)?.attackers == [12])
    }

    @Test func mateOrderAndNoveltyFollowEachSideToMove() throws {
        let before = try Position(fen: "7k/6pp/8/2r5/8/3R4/PP6/K7 w - - 0 1")
        let after = before.playing(try #require(before.parse("Rd4")))
        let map = ThreatMap(after, previous: before)
        #expect(map.threats.map(\.mateSAN) == ["Rc1#", "Rd8#"])
        #expect(map.threats.map(\.target) == [0, 63])
        #expect(map.threats.map(\.isNew) == [false, true])
    }

    @Test func matingEnPassantKeepsBothKingAndPawnTargets() throws {
        let board = try Position(fen: "8/8/7p/R4pPk/7p/8/8/K5R1 w - f6 0 2")
        let map = ThreatMap(board)
        let mate = try #require(map.threats.first)
        #expect(mate.mateSAN == "gxf6#" && mate.target == 39)
        #expect(map.candidates.first { $0.move == mate.move }?.target == 37)
        #expect(map.capturesToCheck.map(\.move.uci) == ["h6g5"])
    }

    @Test func matingCaptureTargetsTheKingAndSurvivesMaterialFiltering() throws {
        let line = ["e2e4", "e7e5", "f1c4", "a7a6", "d1h5", "g8f6"]
        let board = try #require(Position().replay(line)?.last?.position)
        let mate = try #require(board.parse("Qxf7#"))
        let map = ThreatMap(board)
        #expect(map.checkmates == [mate])
        #expect(map.threats.first?.move == mate)
        #expect(map.threats.first?.target == 60) // The king is on e8.
        #expect(map.keeping([]).threats.map(\.move) == [mate])
    }

    @Test func quietMateKeepsMaterialGainsForTheOtherSide() throws {
        // Rd8# supersedes Rxc4. Black still threatens to take the knight on b3.
        let map = try ThreatMap(Position(fen: "7k/6pp/8/8/2pR4/1N6/8/K7 w - - 0 1"))
        #expect(map.threats.map(\.move.uci) == ["d4d8", "c4b3"])
        #expect(map.threats.map(\.target) == [63, 17])
        #expect(map.keeping([]).threats.map(\.move.uci) == ["d4d8"])
    }

    @Test(arguments: [
        ("7k/6pp/8/2r5/3R4/8/PP6/K7 w - - 0 1", ["c5c1", "d4d8"]), // Both sides can mate.
        ("7k/6pp/R7/1R6/8/8/8/K7 w - - 0 1", ["a6a8", "b5b8"]), // Same king, different rooks.
        ("7k/1P4pp/8/8/8/8/8/K7 w - - 0 1", ["b7b8q", "b7b8r"]), // Same destination.
        ("r3R3/1Pk5/2B5/2K5/8/8/8/8 w - - 0 1", ["b7a8n"]), // Only the knight mates.
        ("4rkr1/4p1p1/8/8/8/8/8/4K2R w K - 0 1", ["e1g1", "h1f1"]), // O-O# or Rf1#.
        ("8/8/7p/R4pPk/7p/8/8/K5R1 w - f6 0 2", ["g5f6"]) // En passant uncovers the rook.
    ])
    func keepsEveryMatingMove(_ fen: String, _ expected: [String]) throws {
        let map = try ThreatMap(Position(fen: fen))
        #expect(map.checkmates.map(\.uci).sorted() == expected)
        #expect(map.keeping([]).threats.map(\.move.uci).sorted() == expected)
    }

    @Test func checkAndStalematePreventHypotheticalMate() throws {
        let quiet = try ThreatMap(Position(fen: "7k/8/8/r7/8/8/5PPP/6K1 w - - 0 1"))
        #expect(quiet.checkmates.map(\.uci) == ["a5a1"])
        let checked = try ThreatMap(Position(fen: "7k/8/8/r7/8/8/4nPPP/6K1 w - - 0 1"))
        #expect(checked.hypothetical == nil)
        #expect(checked.checkmates.isEmpty)
        let stalemate = try ThreatMap(Position(fen: "4R3/P1k5/2B5/2K5/8/8/8/8 b - - 0 1"))
        #expect(stalemate.hypothetical == nil)
        #expect(stalemate.threats.isEmpty)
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
