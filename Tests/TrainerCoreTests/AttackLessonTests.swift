import Foundation
import Testing
@testable import TrainerCore

struct AttackLessonTests {
    @Test func reviewNeedsAgreementOnTheReplyAndCannotInferIntent() throws {
        let pgn = """
        [SetUp "1"]
        [FEN "r2qr1k1/1p3ppp/p1p2nb1/8/4P3/1P5P/PBQN1PP1/R3R1K1 w - - 1 17"]

        17.Qc4 Qxd2 0-1
        """
        let item = LibraryGame(game: try #require(PGN.parse(Data(pgn.utf8)).games.first),
                               side: .white, imported: .distantPast)
        let decision = try #require(Decision(.game(item.id, 0), library: [item]))
        var result = Assessment(best: "c2c3", bestLine: ["c2c3"], playedLine: ["c2c4", "d8d2"],
                                verdict: "Fixture", detail: "", stable: true, grade: .miss)
        #expect(result.exchangeLesson(for: decision) == nil)
        result.witness = SearchWitness(discovery: result.best, best: result.bestLine, played: ["c2c4", "d8d7"])
        #expect(result.exchangeLesson(for: decision) == nil)
        result.witness = SearchWitness(discovery: result.best, best: result.bestLine, played: result.playedLine)
        #expect(result.exchangeLesson(for: decision)?.kind == .abandonedDefender)
        result.grade = .sound
        #expect(result.exchangeLesson(for: decision) == nil)
    }

    // Public CC0 Lichess puzzles used in the detector research. Only the
    // setup and first reply belong to the local exchange comparison.
    @Test func defenderOnC2WasTheOnlyRecapture() throws {
        // 069il
        let board = try Position(fen: "r2qr1k1/1p3ppp/p1p2nb1/8/4P3/1P5P/PBQN1PP1/R3R1K1 w - - 1 17")
        let lesson = try #require(AttackLesson(position: board, line: ["c2c4", "d8d2", "b2f6", "g7f6"]))
        #expect(lesson.kind == .abandonedDefender)
        #expect(lesson.recapture?.uci == "c2d2")
        #expect(lesson.capture.uci == "d8d2")
        #expect(lesson.detail.contains("Qc4") && lesson.detail.contains("Qxd2"))
        // Qc3 still guards d2.
        #expect(AttackLesson(position: board, line: ["c2c3", "d8d2"]) == nil)
    }

    @Test func existingExchangeNeedsNoClaimAboutWhenItStarted() throws {
        // cWlcD
        let board = try Position(fen: "8/p4p2/2p2Pk1/1p1p2pp/1P4P1/2P4P/2r2R2/5K2 b - - 1 40")
        let lesson = try #require(AttackLesson(position: board, line: ["h5g4", "f2c2"]))
        #expect(lesson.kind == .existingThreat && lesson.recapture == nil)
        #expect(lesson.detail.contains("hxg4") && lesson.detail.contains("f2"))
    }

    @Test func aPieceLandingOnTheSquareIsNotAnIgnoredAttack() throws {
        // YJNLD and yXCrM. The setup can itself be a capture or a check.
        let knight = try Position(fen: "2B2k2/pp5p/2p5/2n1p3/1PPbPp1q/P6P/4Q1P1/3N3K b - - 0 28")
        let queen = try Position(fen: "2r3k1/5ppp/bq2p3/p2pPnP1/5PR1/NP3NbP/P2Q4/2BK4 b - - 0 27")
        #expect(AttackLesson(position: knight, line: ["c5e4", "e2e4"])?.kind == .movedIntoDanger)
        #expect(AttackLesson(position: queen, line: ["b6g1", "f3g1"])?.kind == .movedIntoDanger)
    }

    @Test func newlyPinnedDefenderChangesProfitWithoutAddingAnAttacker() throws {
        let before = try Position(fen: "kr1r4/8/8/8/8/2QN4/P7/2K5 b - - 0 1")
        let board = before.playing(try #require(before.parse("Rbc8")))
        let line = ["a2a3", "d8d3"]
        let lesson = try #require(AttackLesson(position: board, previous: before, line: line))
        #expect(lesson.kind == .newlyProfitable && lesson.detail.contains("Rbc8"))
        #expect(!board.newTargets(after: before).contains(lesson.target))
        #expect(AttackLesson(position: board, line: line)?.kind == .existingThreat)
        // A geometrically defending queen cannot recapture when pinned.
        #expect(AttackLesson(position: board, line: ["c3c5", "d8d3"])?.kind == .existingThreat)
    }

    @Test func aNewLegalAttackerPreventsTheSameAttackersLabel() throws {
        let before = try Position(fen: "1krr4/8/8/8/8/2QN4/P7/6K1 b - - 0 1")
        let board = before.playing(try #require(before.parse("Rxc3")))
        let lesson = try #require(AttackLesson(position: board, previous: before, line: ["a2a3", "d8d3"]))
        #expect(lesson.kind == .existingThreat)
        #expect(lesson.capture.uci == "d8d3")
    }

    @Test func insufficientEvidenceStaysSeparateFromRefutedOrInvalidLines() throws {
        let pinned = try Position(fen: "4k3/4n3/8/5Q2/8/8/8/K3R3 w - - 1 2")
        #expect(AttackLesson(position: pinned, line: ["e1f1", "e7f5"])?.kind == .unknown)
        #expect(AttackLesson(position: pinned, line: ["e1f1"]) == nil)
        #expect(AttackLesson(position: pinned, line: ["e1f1", "e7f6"]) == nil)
        // The bounded exchange search cannot settle this dense d4 position.
        let dense = try Position(fen: "6k1/B7/1B3B2/2BrBNK1/3R4/2b3P1/1b1r1b2/b5q1 w - - 0 1")
        #expect(AttackLesson(position: dense, line: ["g3g4", "c3d4"])?.kind == .unknown)
    }
}
