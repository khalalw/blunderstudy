import Foundation
import Testing
@testable import TrainerCore

struct GamePhasesTests {
    private func parse(_ pgn: String) throws -> Game {
        let report = PGN.parse(Data(pgn.utf8))
        #expect(report.errors.isEmpty)
        return try #require(report.games.first)
    }

    @Test func quietPlayCanRemainInTheOpeningPastMoveTen() throws {
        let game = try parse("""
        1.Nf3 Nf6 2.Ng1 Ng8 3.Nc3 Nc6 4.Nb1 Nb8 5.a3 a6
        6.Nf3 Nf6 7.Ng1 Ng8 8.Nc3 Nc6 9.Nb1 Nb8 10.h3 h6 11.Nf3 Nf6 1/2-1/2
        """)
        #expect(game.phases.middlegameStart == nil)
        #expect(game.phases.endgameStart == nil)
        #expect(game.phases.at(22) == .opening)
    }

    @Test func mixednessMustExceed150AndIncludesTheFinalBoard() throws {
        // All pieces remain. The score is 150 after 3...f5 and 151 after 4.e5.
        let game = try parse("1.e4 b5 2.d3 h5 3.g4 f5 4.e5 1-0")
        #expect(game.phases.middlegameStart == 7)
        #expect(game.phases.endgameStart == nil)
        #expect(game.phases.at(6) == .opening)
        #expect(game.phases.at(7) == .middle)
        let prefix = GamePhases(Array(game.positions.dropLast()))
        #expect(prefix.middlegameStart == nil)
        #expect(PGN.parse(game.raw).games.first?.phases == game.phases)
    }

    @Test func captureLeavesTenPiecesFromABlackToMoveStart() throws {
        let game = try parse("""
        [SetUp "1"]
        [FEN "r2qk2r/pppppppp/8/8/8/2n5/PPP1PPPP/RNBQKBNR b KQkq - 0 41"]

        41...Nxd1 0-1
        """)
        #expect(game.phases.at(0) == .opening)
        #expect(game.phases.middlegameStart == 1)
        #expect(game.phases.at(1) == .middle)
    }

    @Test func developingFromFourToThreeOnTheBackRankPersistsAfterRetreat() throws {
        let game = try parse("""
        [SetUp "1"]
        [FEN "rnbqkbnr/pppppppp/8/8/8/4B3/PPP1PPPP/RN2K2R w KQkq - 0 1"]

        1.Na3 h6 2.Nb1 1-0
        """)
        #expect(game.phases.middlegameStart == 1)
        #expect(game.phases.at(3) == .middle)
        #expect(GamePhases([game.positions[3]]).at(0) == .opening)
    }

    @Test func blackBackRankExcludesAnInvadingWhiteKnight() throws {
        let game = try parse("""
        [SetUp "1"]
        [FEN "rn1Nk2r/ppp1pppp/4b3/8/8/8/PPPPPPPP/R1BQKBNR b KQkq - 0 1"]

        1...Na6 0-1
        """)
        #expect(game.phases.middlegameStart == 1)
    }

    @Test func queenAndTwoRooksEachStayInTheMiddlegameUntilARookIsCaptured() throws {
        let game = try parse("""
        [SetUp "1"]
        [FEN "r2qk2r/1ppppppp/8/8/8/8/1PPPPPPP/R2QK2R w KQkq - 0 1"]

        1.e4 e5 2.Rxa8 Qxa8 1-0
        """)
        #expect(game.phases.middlegameStart == 0)
        #expect(game.phases.endgameStart == 3)
        #expect(game.phases.at(2) == .middle)
        #expect(game.phases.at(3) == .end)
        #expect(GamePhases(game.positions, rule: .sixPieces).endgameStart == 0)
    }

    @Test(arguments: [
        "r2qkb2/pppppppp/8/8/8/8/PPPPPPPP/R2QK2R", // A bishop replaces a rook.
        "rr1qk2r/ppppppp1/8/8/8/8/PPPPPPPP/R2QK3", // Three black rooks and one white rook.
        "r3k2r/pppppppp/8/8/8/8/PPPPPPP1/R1QQK2R"  // Both queens belong to White.
    ])
    func otherSixPiecePositionsStillStartInTheEndgame(placement: String) throws {
        let board = try Position(fen: "\(placement) w - - 0 1")
        let phases = GamePhases([board])
        #expect(phases.middlegameStart == nil)
        #expect(phases.endgameStart == 0)
        #expect(phases.at(0) == .end)
    }

    @Test func promotionRestoringASecondRookDoesNotReopenTheMiddlegame() throws {
        let game = try parse("""
        [SetUp "1"]
        [FEN "r2qk2r/1P6/8/8/8/8/8/R2QK3 w Qkq - 0 29"]

        29.b8=R 1-0
        """)
        #expect(game.phases.endgameStart == 0)
        #expect(game.phases.at(1) == .end)
        #expect(GamePhases([game.positions[1]]).at(0) == .middle)
    }

    @Test func promotionToASeventhPieceDoesNotReopenTheMiddlegame() throws {
        let game = try parse("""
        [SetUp "1"]
        [FEN "r2qk2r/1P6/8/8/8/8/8/R2QK1NR b KQkq - 0 29"]

        29...Rxa1 30.b8=Q 1-0
        """)
        #expect(game.phases.middlegameStart == 0)
        #expect(game.phases.endgameStart == 1)
        #expect(game.phases.at(0) == .middle)
        #expect(game.phases.at(1) == .end)
        #expect(game.phases.at(2) == .end)
        #expect(GamePhases([game.positions[2]]).at(0) == .middle)
    }
}
