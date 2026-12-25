import Foundation
import Testing
@testable import TrainerCore

struct ReviewChangeTests {
    private func item(_ pgn: String, side: BoardPerspective) throws -> LibraryGame {
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        return LibraryGame(game: game, side: side, imported: .distantPast)
    }

    private func assessment(_ played: String, _ best: String, before: String = "cp 400",
                            after: String = "cp 0", early: String? = nil) throws -> Assessment {
        func pair(_ score: String) throws -> Comparison {
            let top = try #require(SearchLine("info depth 18 score \(score) wdl 950 50 0 pv \(best)"))
            let actual = try #require(SearchLine("info depth 18 score \(after) wdl 0 900 100 pv \(played)"))
            return Comparison(best: top, played: actual, practiceTolerance: false)
        }
        let a = try pair(early ?? before), b = try pair(before)
        var result = b.assessment(earlier: a)
        result.witness = SearchWitness(discovery: a.best.root, best: a.best.moves, played: a.played.moves)
        result.scores = MatchedScores(earlyBest: a.best.expected, earlyPlayed: a.played.expected,
                                      best: b.best.expected, played: b.played.expected, agreed: true)
        result.reviewEvidence = .init(early: ReviewStanding(a), late: ReviewStanding(b), playedWasBest: false)
        return result
    }

    private func record(_ assessment: Assessment, at index: Int, in item: LibraryGame,
                        job: inout GameAnalysis) throws {
        let move = ReviewedMove(assessment: assessment, engine: "Fixture", checked: .distantPast)
        if item.game.positions[index].turn == item.side {
            try job.record(move, at: index, in: item)
        } else {
            try job.recordReply(move, at: index, in: item)
        }
    }

    @Test func bandsIncludeBothEdgesOfEquality() {
        for (cp, expected, band) in [
            (-50, 850, ReviewBalance.worse), (-49, 851, .equal), (49, 1149, .equal), (50, 1150, .slight),
            (124, 1499, .slight), (125, 1500, .clear), (299, 1899, .clear), (300, 1900, .winning)
        ] {
            #expect(ReviewBalance(centipawns: cp) == band)
            #expect(ReviewBalance(expected: expected) == band)
        }
    }

    @Test func eachSearchMustDescribeTheSameChange() throws {
        let same = try assessment("c3c4", "a1b2", after: "cp 350")
        #expect(same.reviewChange(mine: true) == nil)
        var split = try assessment("c3c4", "a1b2", before: "cp 300", early: "cp 299")
        #expect(split.reviewChange(mine: true) == nil)
        split.reviewEvidence = nil
        #expect(split.reviewChange(mine: false) == "Your opponent was winning, but now the position is equal.")
        for (first, last, agreed) in [(1899, 1900, true), (1950, 1950, false), (1599, 1900, true)] {
            split.scores = .init(earlyBest: first, earlyPlayed: 900, best: last, played: 900, agreed: agreed)
            #expect(split.reviewChange(mine: true) == nil)
        }
        let mate = try assessment("g2g4 d8h4", "e2e4", after: "mate -1")
        #expect(mate.reviewChange(mine: true) == nil)
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func reviewedFromEitherSeat(player: BoardPerspective) throws {
        for (color, played, best) in [("w", "c3c4", "a1b2"), ("b", "g6g5", "h8g7")] {
            let entry = try item("""
            [SetUp "1"]
            [FEN "7k/8/6p1/8/8/2P5/8/K7 \(color) - - 0 1"]

            \(color == "w" ? "c4 g5" : "g5 c4") 1/2-1/2
            """, side: player)
            let mine = entry.game.positions[0].turn == player
            var job = GameAnalysis(entry)
            let result = try assessment(played, best, after: "cp 125")
            try record(result, at: 0, in: entry, job: &job)
            let note = try #require(entry.game.reviewExplanation(at: 0, analysis: job))
            let prefix = mine ? "You were winning, but now you’re only clearly better." :
                "Your opponent was winning, but now they’re only clearly better."
            #expect(note.hasPrefix(prefix))
            #expect(note == entry.game.reviewNote(at: 0, analysis: job, inReport: true)?.text)
            #expect(entry.game.reviewNote(at: 0, analysis: job, inReport: true)?.includeNotes == true)
            #expect(job.reportMove(at: 0)?.assessment == result)

            let reply = try assessment(color == "w" ? "g6g5" : "c3c4", color == "w" ? "h8g7" : "a1b2")
            try record(reply, at: 1, in: entry, job: &job)
            #expect(entry.game.quality(at: 1, analysis: job) == .missed)
            let second = try #require(entry.game.reviewExplanation(at: 1, analysis: job))
            let firstMove = entry.game.san[0]
            #expect(second.contains(mine ? "Your opponent missed a chance to punish your \(firstMove)." :
                "You missed a chance to punish \(firstMove)."))
            #expect(second.split(separator: ".").count <= 3)
        }
    }

    @Test func countedMissWithoutABadgeShowsTheAgreedReplyAndChange() throws {
        for (side, played, best, answer) in [
            (BoardPerspective.white, "c3c4 g6g5", "a1b2 g6g5", "g5"),
            (.black, "g6g5 c3c4", "h8g7 c3c4", "c4")
        ] {
            let entry = try item("""
            [SetUp "1"]
            [FEN "7k/8/6p1/8/8/2P5/8/K7 \(side == .white ? "w" : "b") - - 0 1"]

            \(side == .white ? "c4 Kg7" : "g5 Kb2") 1/2-1/2
            """, side: side)
            var job = GameAnalysis(entry)
            // Both checks count a miss, but the badge changes from mistake to blunder.
            let result = try assessment(played, best, before: "cp 250", early: "cp 200")
            try record(result, at: 0, in: entry, job: &job)
            let report = GameReport(item: entry, analysis: job)
            let mistakes = report.mistakes(in: entry, practice: Practice())
            try #require(mistakes == [0] && report.turningPoints == mistakes)
            for index in mistakes {
                #expect(entry.game.quality(at: index, analysis: job) == nil)
                let text = try #require(entry.game.reviewExplanation(at: index, analysis: job))
                #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                #expect(entry.game.reviewNote(at: index, analysis: job, inReport: true)?.text == text)
                #expect(text.contains(answer))
                #expect(!text.contains(entry.game.san[1]))
                #expect(text.hasSuffix("You were clearly better, but now the position is equal."))
            }
        }
    }

    @Test func splitRepliesAndBandsStillAllowTheSmallerScoreLoss() throws {
        let entry = try item("1.a3 e5 1/2-1/2", side: .white)
        var job = GameAnalysis(entry)
        var result = try assessment("a2a3 e7e5", "d2d4 d7d5", before: "cp 250", early: "cp 120")
        result.witness = .init(discovery: result.best, best: result.bestLine, played: ["a2a3", "c7c5"])
        result.scores = .init(earlyBest: 1850, earlyPlayed: 950, best: 1950, played: 900, agreed: true)
        try record(result, at: 0, in: entry, job: &job)
        #expect(entry.game.quality(at: 0, analysis: job) == nil)
        #expect(GameReport(item: entry, analysis: job).mistakes(in: entry, practice: Practice()) == [0])
        #expect(entry.game.reviewExplanation(at: 0, analysis: job) == "Your expected score fell by at least 45 percentage points.")
        let other = try item("1.a3 c5 1/2-1/2", side: .white)
        #expect(other.game.reviewExplanation(at: 0, analysis: job) == nil)
        #expect(entry.game.reviewExplanation(at: -1, analysis: job) == nil)
        result.exactReview = true
        try record(result, at: 0, in: entry, job: &job)
        #expect(entry.game.reviewNote(at: 0, analysis: job, inReport: true) == nil)
        result.exactReview = nil
        result.scores = .init(earlyBest: 1850, earlyPlayed: 950, best: 1950, played: 900, agreed: false)
        try record(result, at: 0, in: entry, job: &job)
        #expect(entry.game.reviewExplanation(at: 0, analysis: job) == nil)
    }

    @Test func concreteReasonPrecedesScoreEvenWhenTheBadgeIsMissing() throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "2q2rk1/pp3ppp/2p5/3N4/8/2P5/PP3PPP/3R2K1 w - - 0 26"]

        26.Nb4 Qe6 0-1
        """, side: .black)
        var job = GameAnalysis(entry)
        let result = try assessment("d5b4 c8e6", "d5e7 g8h8 e7c8 f8c8", before: "cp 250", early: "cp 200")
        try record(result, at: 0, in: entry, job: &job)
        #expect(entry.game.quality(at: 0, analysis: job) == nil)
        let history = try LabLine(start: entry.game.positions[0])
        let reason = try #require(MoveExplanation(history: history, assessment: result)?.review)
        let note = try #require(entry.game.reviewNote(at: 0, analysis: job, inReport: true))
        #expect(note.text == "\(reason) Your opponent was clearly better, but now the position is equal.")
        #expect(!note.includeNotes)
    }

    @Test func matingReplyAndMissedFinishOnEitherSide() throws {
        for (pgn, played, best, finish, san) in [
            ("1.f3 e5 2.g4 Nc6 1/2-1/2", "g2g4", "e2e4", "d8h4", "Qh4#"),
            ("1.e4 f6 2.d4 g5 3.Nc3 1/2-1/2", "g7g5", "d7d5", "d1h5", "Qh5#")
        ] {
            let entry = try item(pgn, side: .black)
            let index = entry.game.moves.count - 2
            var job = GameAnalysis(entry)
            try record(assessment("\(played) \(finish)", best, before: "cp 0", after: "mate -1"),
                       at: index, in: entry, job: &job)
            let allowed = try #require(entry.game.reviewExplanation(at: index, analysis: job))
            #expect(allowed.contains(san) && allowed.contains("allows"))
            let actual = entry.game.moves[index + 1].uci
            try record(assessment(actual, finish, before: "mate 1"), at: index + 1, in: entry, job: &job)
            let missed = try #require(entry.game.reviewExplanation(at: index + 1, analysis: job))
            #expect(missed.contains(san) && missed.contains("misses"))
        }
    }

    @Test func omitUnstableDisputedAndTableCoveredResults() throws {
        let entry = try item("1.e4 e5 2.Bc4 a6 3.Nc3 Bb4 4.Qh5 Nf6 5.Qxf7# 1-0", side: .white)
        var job = GameAnalysis(entry)
        var result = try assessment("d1h5 d8e7", "g1f3")
        result.material = MaterialReview([18], .uncertain, "Knight on c3")
        try record(result, at: 6, in: entry, job: &job)
        #expect(entry.game.reviewExplanation(at: 6, analysis: job) != nil)
        job.toggleDispute(6)
        #expect(entry.game.reviewExplanation(at: 6, analysis: job) == nil)
        job.toggleDispute(6)
        let uncertain = Assessment(best: "g1f3", bestLine: ["g1f3"], playedLine: ["d1h5"], verdict: "",
                                   detail: "", stable: false, scores: result.scores, reviewEvidence: result.reviewEvidence)
        try record(uncertain, at: 6, in: entry, job: &job)
        #expect(entry.game.reviewExplanation(at: 6, analysis: job) == nil)

        let ending = try item("""
        [SetUp "1"]
        [FEN "7k/8/6p1/8/8/2P5/8/K7 w - - 0 1"]

        c4 1/2-1/2
        """, side: .white)
        var end = GameAnalysis(ending)
        try record(assessment("c3c4", "a1b2"), at: 0, in: ending, job: &end)
        end.add(EndingReview(rules: EndingReview.version, catalog: EndgameTables.catalog, reviewed: .distantPast,
                             checked: .distantPast, before: .draw, best: .draw, played: .draw), at: 0)
        #expect(ending.game.reviewExplanation(at: 0, analysis: end) == nil)
    }
}
