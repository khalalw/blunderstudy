import Foundation
import Testing
@testable import TrainerCore

struct ConversionBalanceTests {
    private func decision(_ early: (String, String), _ late: (String, String),
                          scores: MatchedScores? = nil) throws -> ConversionBalance.Decision {
        let item = try GameReportTests().example(side: .black)
        func check(_ pair: (String, String)) throws -> ReviewStanding {
            let best = try #require(SearchLine("info depth 18 score \(pair.0) wdl 950 50 0 pv c7c5"))
            let played = try #require(SearchLine("info depth 18 score \(pair.1) wdl 0 900 100 pv e7e5"))
            return ReviewStanding(Comparison(best: best, played: played, practiceTolerance: false))
        }
        var result = GameReportTests().move(played: "e7e5", best: "c7c5", before: 1950, after: 900).assessment
        result.reviewEvidence = try ReviewEvidence(early: check(early), late: check(late), playedWasBest: false)
        if let scores { result.scores = scores }
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 1, in: item)
        return ConversionBalance.decision(in: item, analysis: job, ply: 1, verified: false)
    }

    @Test func blackScoresUseTheRootPerspectiveAndRequireMatchingBands() throws {
        let swing = try decision(("cp 300", "cp -300"), ("cp 340", "cp -303"))
        #expect(swing.before == .winning && swing.after == .losing)
        let edges = try decision(("cp 299", "cp -50"), ("cp 125", "cp -100"))
        #expect(edges.before == .edge && edges.after == .worse)
        let split = try decision(("cp 299", "cp 49"), ("cp 300", "cp -49"))
        #expect(split.before == nil && split.after == .equal)
        let opposite = try decision(("cp 50", "cp -299"), ("cp -50", "cp -300"))
        #expect(opposite.before == nil && opposite.after == nil)
    }

    @Test func thePlayedMoveCannotDecideWhetherAWinWasAvailable() throws {
        let split = MatchedScores(earlyBest: 1950, earlyPlayed: 1900, best: 1980, played: 1000, agreed: false)
        let result = try decision(("cp 330", "cp 60"), ("cp 400", "cp 70"), scores: split)
        #expect(result.before == .winning && result.after == nil)
        let mate = try decision(("mate 3", "mate -3"), ("mate 4", "mate -1"))
        #expect(mate.before == .winning && mate.after == .losing)
        let uncertain = try decision(("mate 2", "mate 3"), ("cp 310", "mate -2"))
        #expect(uncertain.before == nil && uncertain.after == nil)
    }

    @Test func legacyScoresRequireAgreementAndThePlayersOwnUndisputedMove() throws {
        let fixture = MaterialTests()
        let item = try fixture.item("Nc3 Nxh5")
        var job = GameAnalysis(item)
        func balance() -> ConversionBalance.Decision {
            ConversionBalance.decision(in: item, analysis: job, ply: 4, verified: false)
        }
        #expect(balance().before == nil)
        let split = GameReportTests().move(played: "b1c3", best: "h5e5", before: 1900, after: 100, agreed: false)
        try job.record(split, at: 4, in: item)
        #expect(balance().before == nil && balance().after == nil)
        var result = fixture.search(fixture.neglected, loss: true).assessment
        result.scores = .init(earlyBest: 1900, earlyPlayed: 100, best: 1950, played: 90, agreed: true)
        result.material = MaterialReview([39], .exposed, "Fixture",
                                       example: MaterialExample(neglect: fixture.neglected, defense: fixture.defended))
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 4, in: item)
        #expect(balance().before == .winning && balance().after == .losing)
        let opponent = LibraryGame(game: item.game, side: .black, imported: item.imported)
        #expect(ConversionBalance.decision(in: opponent, analysis: job, ply: 4, verified: false).before == nil)
        job.toggleDispute(4)
        #expect(balance().before == nil && balance().after == nil)
    }

    @Test func aVerifiedPlayedCaptureDoesNotRequireAnExactRootBand() throws {
        let pgn = "[SetUp \"1\"]\n[FEN \"k7/8/8/8/8/2n5/6n1/1N4NK w - - 0 1\"]\n\n1.Kxg2 1/2-1/2"
        let item = LibraryGame(game: try #require(PGN.parse(Data(pgn.utf8)).games.first), side: .white, imported: .now)
        var move = GameReportTests().move(played: "h1g2", best: "b1c3", before: 1100, after: 900).assessment
        move.scores = MatchedScores(earlyBest: 1100, earlyPlayed: 900, best: 1200, played: 900, agreed: true)
        let review = ReviewedMove(assessment: move, engine: "Fixture", checked: .now)
        for best in [nil, EndgameOutcome.draw, .loss] {
            var job = GameAnalysis(item)
            try job.record(review, at: 0, in: item)
            job.add(.init(rules: EndingReview.version, catalog: EndgameTables.catalog, reviewed: review.checked,
                          checked: .now, before: nil, best: best, played: .draw), at: 0)
            let checked = ConversionBalance.decision(in: item, analysis: job, ply: 0, verified: true)
            #expect(checked.before == nil)
            #expect(checked.winningForRecovery == (best == .loss ? nil : false))
            #expect(ConversionBalance.decision(in: item, analysis: job, ply: 0, verified: false).winningForRecovery == nil)
        }
    }

    @Test func verifiedTablesSupersedeEstimatesAndFlipOnlyThePlayedBoard() throws {
        let pgn = "[SetUp \"1\"]\n[FEN \"k7/8/1K6/8/8/8/8/7R w - - 0 1\"]\n\n1.Rh8# 1-0"
        let item = LibraryGame(game: try #require(PGN.parse(Data(pgn.utf8)).games.first), side: .white, imported: .now)
        var review = GameReportTests().move(played: "h1h8", best: "h1h8", before: 1000, after: 1000)
        func balance(_ root: EndgameOutcome?, _ child: EndgameOutcome?,
                     verified: Bool) throws -> ConversionBalance.Decision {
            var job = GameAnalysis(item)
            try job.record(review, at: 0, in: item)
            job.add(.init(rules: EndingReview.version, catalog: EndgameTables.catalog, reviewed: review.checked,
                          checked: .now, before: root, best: nil, played: child), at: 0)
            return ConversionBalance.decision(in: item, analysis: job, ply: 0, verified: verified)
        }
        let exact = try balance(.win, .loss, verified: true)
        #expect(exact.before == .winning && exact.after == .winning && exact.winningForRecovery == true)
        let cached = try balance(.win, .loss, verified: false)
        #expect(cached.before == nil && cached.after == nil && cached.winningForRecovery == nil)
        let partial = try balance(.win, nil, verified: true)
        #expect(partial.before == .winning && partial.after == nil)
        let capture = try balance(nil, .loss, verified: true)
        #expect(capture.before == nil && capture.after == .winning)
        review = GameReportTests().move(played: "h1h8", best: "h1h8", before: 1990, after: 1990)
        let contradicted = try balance(nil, .draw, verified: true)
        #expect(contradicted.before == nil && contradicted.after == .equal && contradicted.winningForRecovery == nil)
    }
}
