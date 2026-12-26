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
            let suffix = mine ? "Your winning position slipped to a clear advantage." :
                "Your opponent’s winning position slipped to a clear advantage."
            #expect(note.hasSuffix(suffix))
            #expect(note == entry.game.reviewNote(at: 0, analysis: job, inReport: true)?.text)
            #expect(job.reportMove(at: 0)?.assessment == result)

            let reply = try assessment(color == "w" ? "g6g5" : "c3c4", color == "w" ? "h8g7" : "a1b2")
            try record(reply, at: 1, in: entry, job: &job)
            #expect(entry.game.quality(at: 1, analysis: job) == .missed)
            let second = try #require(entry.game.reviewExplanation(at: 1, analysis: job))
            #expect(second.contains(mine ? "Your opponent was winning" : "You were winning"))
            #expect(second.split(separator: ".").count <= 2)
        }
    }

    @Test func countedMissWithoutABadgeNamesTheQuietAlternativeInsteadOfAnAgreedReply() throws {
        for (side, played, best, alternative) in [
            (BoardPerspective.white, "c3c4 g6g5", "a1b2 g6g5", "Kb2"),
            (.black, "g6g5 c3c4", "h8g7 c3c4", "Kg7")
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
            let mistakes = report.mistakes(in: entry)
            try #require(mistakes == [0] && report.turningPoints == mistakes)
            for index in mistakes {
                #expect(entry.game.quality(at: index, analysis: job) == nil)
                let text = try #require(entry.game.reviewExplanation(at: index, analysis: job))
                #expect(entry.game.reviewNote(at: index, analysis: job, inReport: true)?.text == text)
                #expect(text == "\(alternative) was better. You were clearly better, but now the position is equal.")
            }
        }
    }

    @Test func historicalMissOnlyExplainsAMistakeWhenItStillCounts() throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "6k1/7p/p7/8/8/4B3/8/K5N1 w - - 0 1"]

        1.Nf3 h6 1/2-1/2
        """, side: .white)
        let cases: [(Int, Int, MoveQuality?, Assessment.Grade?, String)] = [
            (0, -40, .good, .sound, "Develops the knight. A good move."),
            (0, -70, .inaccuracy, .sound, "Develops the knight. Bd4 was slightly better."),
            (-30, -70, nil, .sound, "Develops the knight. Your opponent has a small edge."),
            // Without a badge, only the second of these early drops reaches five points.
            (-100, -150, nil, nil, "Develops the knight. Your opponent has a clear advantage."),
            (-90, -150, nil, nil, "Develops the knight. Bd4 was better."),
            (0, -150, .mistake, .miss, "Bd4 was better. The position was equal, but now you’re worse.")
        ]
        for (early, played, mark, grade, text) in cases {
            let result = try assessment("g1f3", "e3d4", before: "cp 0", after: "cp \(played)", early: "cp \(early)")
            var job = GameAnalysis(entry)
            try record(result, at: 0, in: entry, job: &job)
            try #require(result.grade == .miss && job.grade(at: 0) == grade)
            #expect(entry.game.quality(at: 0, analysis: job) == mark)
            #expect((entry.game.reviewNote(at: 0, analysis: job, inReport: true)?.score != nil) == (grade == .miss))
            for inReport in [false, true] {
                #expect(entry.game.reviewNote(at: 0, analysis: job, inReport: inReport)?.text == text)
            }
        }
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func aBlunderBadgeCannotOverrideTheGradeAndOlderReviewsKeepTheirWording(player: BoardPerspective) throws {
        let entry = try item("1.a3 c5 1/2-1/2", side: player)
        var job = GameAnalysis(entry)
        var result = try assessment("a2a3", "d2d4", before: "cp 900", after: "cp 310")
        try record(result, at: 0, in: entry, job: &job)
        try #require(job.grade(at: 0) == .sound && entry.game.quality(at: 0, analysis: job) == .blunder)
        let who = player == .white ? "you’re" : "they’re"
        for inReport in [false, true] {
            let note = try #require(entry.game.reviewNote(at: 0, analysis: job, inReport: inReport))
            #expect(note.text == "A quiet move. d4 was better, but \(who) still winning.")
            #expect(note.score == nil)
        }

        result.reviewEvidence = nil
        try record(result, at: 0, in: entry, job: &job)
        #expect(job.grade(at: 0) == .miss)
        let start = player == .white ? "You were" : "Your opponent was"
        #expect(entry.game.reviewExplanation(at: 0, analysis: job) ==
            "d4 was better. \(start) winning, but now the position is equal.")

        result.scores = .init(earlyBest: 1950, earlyPlayed: 900, best: 1950, played: 900, agreed: false)
        try record(result, at: 0, in: entry, job: &job)
        let note = try #require(entry.game.reviewNote(at: 0, analysis: job, inReport: true))
        #expect(note.text == "d4 was better." && note.score == nil)
    }

    @Test func winningMovesWithMistakeAndMissedOpportunityBadgesNameTheAlternative() throws {
        let entry = try item("1.a3 c5 1/2-1/2", side: .white)
        var job = GameAnalysis(entry)
        try record(assessment("a2a3", "d2d4", before: "cp 600", after: "cp 310"), at: 0, in: entry, job: &job)
        try record(assessment("c7c5", "e7e5", before: "cp 600", after: "cp 310"), at: 1, in: entry, job: &job)
        for (ply, mark, better, who) in [(0, MoveQuality.mistake, "d4", "you’re"), (1, .missed, "e5", "they’re")] {
            try #require(job.grade(at: ply) == .sound && entry.game.quality(at: ply, analysis: job) == mark)
            for inReport in [false, true] {
                let note = try #require(entry.game.reviewNote(at: ply, analysis: job, inReport: inReport))
                #expect(note.text == "A quiet move. \(better) was better, but \(who) still winning.")
            }
        }
    }

    @Test func recheckedMoveUsesTheCurrentAlternativeWithThePreservedBadge() throws {
        let entry = try item("1.a3 c5 1/2-1/2", side: .white)
        for (old, mark, best, score, expected) in [
            ("cp -40", MoveQuality.good, "e2e4", "cp -80", "A quiet move. e4 was better."),
            ("cp -180", .mistake, "a2a3", "cp 0", "A quiet move. There was a better move.")
        ] {
            var job = GameAnalysis(entry)
            try record(assessment("a2a3", "d2d4", before: "cp 0", after: old), at: 0, in: entry, job: &job)
            var current = try assessment("a2a3", best, before: "cp 0", after: score)
            current.material = MaterialReview([], .clear, "")
            try job.finishWitnessCheck(at: 0, with: .init(assessment: current, engine: "Fixture", checked: .now), in: entry)
            try #require(job.grade(at: 0) == .sound && entry.game.quality(at: 0, analysis: job) == mark)
            #expect(entry.game.reviewExplanation(at: 0, analysis: job) == expected)
        }
    }

    @Test(arguments: [99, 100])
    func anAvailableDrawClaimKeepsTheOriginalComment(clock: Int) throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "6k1/7p/p7/8/8/4B3/8/K5N1 w - - \(clock) 1"]

        1.Nf3 h6 1/2-1/2
        """, side: .white)
        var job = GameAnalysis(entry)
        try record(assessment("g1f3", "e3d4", before: "cp 900", after: "cp 310"), at: 0, in: entry, job: &job)
        try #require(job.grade(at: 0) == .sound && entry.game.quality(at: 0, analysis: job) == .blunder)
        #expect(entry.game.reviewExplanation(at: 0, analysis: job) == "Develops the knight. You’re winning.")
    }

    @Test func betterRecaptureUsesTheMoveBeforeTheMistake() throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "r1b1kb1r/pppqpp1p/2n2np1/4N3/3P4/2N1P3/PP3PPP/R1BQKB1R b KQkq - 1 7"]

        7...Nxe5 8.f4 Nc6 1/2-1/2
        """, side: .white)
        #expect(entry.game.positions[1].fen == "r1b1kb1r/pppqpp1p/5np1/4n3/3P4/2N1P3/PP3PPP/R1BQKB1R w KQkq - 0 8")
        var job = GameAnalysis(entry)
        let result = try assessment("f2f4 e5c6", "d4e5 d7d1", before: "cp 0", after: "cp -150")
        try record(result, at: 1, in: entry, job: &job)
        for inReport in [false, true] {
            let note = try #require(entry.game.reviewNote(at: 1, analysis: job, inReport: inReport))
            #expect(note.text == "dxe5 takes back the knight. The position was equal, but now you’re worse.")
        }
    }

    @Test func betterCaptureNeedsBothLinesToClaimAGain() throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "1r5k/7p/n7/8/2B5/8/1N5P/6K1 w - - 0 1"]

        1.h3 h6 1/2-1/2
        """, side: .white)
        var job = GameAnalysis(entry)
        var result = try assessment("h2h3 h7h6", "c4a6 h7h6")
        // In one saved line Black takes a knight back on a different square.
        result.witness = .init(discovery: result.best, best: ["c4a6", "b8b2"], played: result.playedLine)
        try record(result, at: 0, in: entry, job: &job)
        #expect(entry.game.reviewExplanation(at: 0, analysis: job) ==
            "Bxa6 takes the knight. You were winning, but now the position is equal.")
        result.witness = .init(discovery: result.best, best: result.bestLine, played: result.playedLine)
        try record(result, at: 0, in: entry, job: &job)
        #expect(entry.game.reviewExplanation(at: 0, analysis: job) ==
            "Bxa6 wins a knight. You were winning, but now the position is equal.")
    }

    @Test func betterMoveUsesItsOwnBoardAndSavedDefense() throws {
        for (pgn, best, action) in [
            ("""
            [SetUp "1"]
            [FEN "6k1/7p/4n3/8/3N4/8/7P/6K1 w - - 0 1"]

            1.h3 h6 1/2-1/2
            """, "d4c6", "Nc6 moves the knight away from the e6 knight."),
            ("1.e4 e5 2.Nf3 h6 1/2-1/2", "b8c6", "Nc6 protects the pawn on e5."),
            ("1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 4.h3 h6 1/2-1/2", "e1g1", "O-O castles kingside."),
            ("1.e4 e5 2.h3 h6 1/2-1/2", "g1f3 b8c6", "Nf3 threatens the pawn on e5.")
        ] {
            let entry = try item(pgn, side: .black)
            let game = entry.game
            let index = try #require(game.san.firstIndex { $0 == "h3" || $0 == "h6" })
            let played = game.moves[index...].map(\.uci).joined(separator: " ")
            var job = GameAnalysis(entry)
            try record(assessment(played, best), at: index, in: entry, job: &job)
            let who = game.positions[index].turn == entry.side ? "You were" : "Your opponent was"
            #expect(game.reviewExplanation(at: index, analysis: job) ==
                "\(action) \(who) winning, but now the position is equal.")
        }
    }

    @Test func thePlayedReplyCannotConfirmAnAlternativeThreat() throws {
        let entry = try item("1.e4 e5 2.h3 Nc6 1/2-1/2", side: .white)
        var result = try assessment("h2h3 b8c6", "g1f3 b8c6")
        result.witness = .init(discovery: result.best, best: ["g1f3", "d7d6"], played: result.playedLine)
        var job = GameAnalysis(entry)
        try record(result, at: 2, in: entry, job: &job)
        #expect(entry.game.reviewExplanation(at: 2, analysis: job) ==
            "Nf3 develops the knight. You were winning, but now the position is equal.")
    }

    @Test func splitRepliesAndBandsGiveOnlyTheAlternativeAndPlainChange() throws {
        let entry = try item("1.a3 e5 1/2-1/2", side: .white)
        var job = GameAnalysis(entry)
        var result = try assessment("a2a3 e7e5", "d2d4 d7d5", before: "cp 250", early: "cp 120")
        result.witness = .init(discovery: result.best, best: result.bestLine, played: ["a2a3", "c7c5"])
        result.scores = .init(earlyBest: 1850, earlyPlayed: 950, best: 1950, played: 900, agreed: true)
        try record(result, at: 0, in: entry, job: &job)
        #expect(entry.game.quality(at: 0, analysis: job) == nil)
        #expect(GameReport(item: entry, analysis: job).mistakes(in: entry) == [0])
        #expect(entry.game.reviewExplanation(at: 0, analysis: job) == "d4 was better. This made your position worse.")
        let other = try item("1.a3 c5 1/2-1/2", side: .white)
        #expect(other.game.reviewExplanation(at: 0, analysis: job) == nil)
        #expect(entry.game.reviewExplanation(at: -1, analysis: job) == nil)
        result.exactReview = true
        try record(result, at: 0, in: entry, job: &job)
        #expect(entry.game.reviewNote(at: 0, analysis: job, inReport: true) == nil)
        result.exactReview = nil
        result.scores = .init(earlyBest: 1850, earlyPlayed: 950, best: 1950, played: 900, agreed: false)
        try record(result, at: 0, in: entry, job: &job)
        #expect(entry.game.reviewExplanation(at: 0, analysis: job) == "d4 was better. This made your position worse.")
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func currentMissWithoutHistoricalVerdict(player: BoardPerspective) throws {
        let entry = try item("1.a3 c5 1/2-1/2", side: player)
        let checked = try assessment("a2a3 e7e5", "d2d4 d7d5", before: "cp 0", after: "cp -150")
        // The old WDL verdicts disagree. Both centipawn drops still count.
        let result = Assessment(best: checked.best, bestLine: checked.bestLine, playedLine: checked.playedLine,
                                verdict: "", detail: "", stable: false, witness: checked.witness,
                                scores: .init(earlyBest: 1000, earlyPlayed: 1000, best: 1000, played: 790, agreed: false),
                                reviewEvidence: checked.reviewEvidence)
        try #require(result.trainingGrade == .miss && !result.stable && result.grade == nil)
        var job = GameAnalysis(entry)
        try record(result, at: 0, in: entry, job: &job)
        let report = GameReport(item: entry, analysis: job)
        #expect(report.turningPoints == [0] && report.hasReview)
        #expect(report.moves[0] == nil && report.measured == 0 && report.points[1] == nil)
        #expect(report.mistakes(in: entry) == (player == .white ? [0] : []))
        if player == .white {
            let decision = try #require(Decision(.game(entry.id, 0), library: [entry]))
            #expect(decision.reportRetry(in: job) == result)
            #expect(decision.originalAnswer(decision.example, in: [entry.id: job])?.grade == .miss)
            #expect(!PersonalPuzzles.candidate(decision.exercise, item: entry, job: job))
        }
        let who = player == .white ? "you’re" : "your opponent is"
        for inReport in [false, true] {
            let note = try #require(entry.game.reviewNote(at: 0, analysis: job, inReport: inReport))
            #expect(note.text == "d4 was better. The position was equal, but now \(who) worse.")
        }
        #expect(job.reportMove(at: 0)?.assessment == result)
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func historicalMissKeepsItsScoreButIsNotAKeyMoment(player: BoardPerspective) throws {
        let entry = try item("1.a3 c5 1/2-1/2", side: player)
        let result = try assessment("a2a3", "d2d4", before: "cp 114", after: "cp 56")
        try #require(result.grade == .miss && result.trainingGrade == .sound)
        try #require(result.standalonePuzzleWitness != nil)
        var job = GameAnalysis(entry)
        try record(result, at: 0, in: entry, job: &job)
        let report = GameReport(item: entry, analysis: job)
        #expect(report.measured == 1 && report.moves[0]?.assessment == result)
        #expect(report.turningPoints.isEmpty && report.mistakes(in: entry).isEmpty)
        #expect(entry.game.reviewExplanation(at: 0, analysis: job) == "A quiet move. d4 was slightly better.")
    }

    @Test func quietMoveUsesTheActualBalanceFromEitherSeat() throws {
        let entry = try item("1.a3 h6 1/2-1/2", side: .black)
        var job = GameAnalysis(entry)
        for (score, balance) in [("cp 0", "The position stays about even."),
                                 ("cp 80", "Your opponent has a small edge."),
                                 ("cp -200", "You have a clear advantage."),
                                 ("cp -400", "You’re winning.")] {
            let line = try #require(SearchLine("info depth 12 score \(score) wdl 0 1000 0 pv a2a3"))
            let pair = ReviewStanding(Comparison(best: line, played: line, practiceTolerance: false))
            let result = Assessment(best: line.root, bestLine: line.moves, playedLine: line.moves,
                                    verdict: "", detail: "", stable: true, grade: .sound,
                                    scores: .init(earlyBest: 1000, earlyPlayed: 1000, best: 1000, played: 1000, agreed: true),
                                    reviewEvidence: .init(early: pair, late: pair, playedWasBest: true))
            try record(result, at: 0, in: entry, job: &job)
            #expect(entry.game.reviewExplanation(at: 0, analysis: job) == "A quiet move. \(balance)")
        }
        #expect(entry.game.reviewExplanation(at: 1, analysis: job) == "A quiet move.")
    }

    @Test func cancelledReviewProducesNoNote() async throws {
        let game = try item("1.a3 h6 1/2-1/2", side: .black).game
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return game.reviewExplanation(at: 0, analysis: nil)
        }
        #expect(await task.value == nil)
    }

    @Test func currentMissWithSharedEvidenceKeepsTheTactic() throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "2q2rk1/pp3ppp/2p5/3N4/8/2P5/PP3PPP/3R2K1 w - - 0 26"]

        26.Nb4 Qe6 0-1
        """, side: .white)
        let checked = try assessment("d5b4 c8e6", "d5e7 g8h8 e7c8 f8c8")
        let result = Assessment(best: checked.best, bestLine: checked.bestLine, playedLine: checked.playedLine,
                                verdict: "", detail: "", stable: false, witness: checked.witness,
                                scores: .init(earlyBest: 1000, earlyPlayed: 1000, best: 1000, played: 790, agreed: false),
                                reviewEvidence: checked.reviewEvidence)
        var job = GameAnalysis(entry)
        try record(result, at: 0, in: entry, job: &job)
        let history = try LabLine(start: entry.game.positions[0])
        #expect(MoveExplanation(history: history, assessment: result) == nil)
        let text = try #require(entry.game.reviewExplanation(at: 0, analysis: job))
        #expect(text.contains("forks") && text.contains("Ne7+"))
        #expect(text.split(separator: ".").count <= 2)
    }

    @Test func evenAndUnfinishedExchangesDoNotExplainAMistake() throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "r4k2/p7/8/8/8/8/P7/4R1K1 b - - 0 7"]

        7...Re8 8.Rxe8+ Kxe8 1/2-1/2
        """, side: .black)
        for played in ["a8e8 e1e8 f8e8", "a8e8 e1e8"] {
            var job = GameAnalysis(entry)
            try record(assessment(played, "f8g7 a2a3"), at: 0, in: entry, job: &job)
            let note = try #require(entry.game.reviewNote(at: 0, analysis: job, inReport: true))
            #expect(note.text == "Kg7 was better. You were winning, but now the position is equal.")
            #expect(note.exchangeLesson == nil)
        }
    }

    @Test(arguments: [BoardPerspective.black, .white])
    func bishopRetreatAndEveryPlyFromBothSeats(player: BoardPerspective) throws {
        let entry = try item("1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 4.d3 Nf6 5.O-O O-O 6.c3 d6 7.b4 Bb6 8.a4 a5 1/2-1/2", side: player)
        var job = GameAnalysis(entry)
        let line = try #require(SearchLine("info depth 12 score cp 0 wdl 50 900 50 pv c5b6 a2a4"))
        let pair = Comparison(best: line, played: line, practiceTolerance: false)
        var result = pair.assessment(earlier: pair)
        result.witness = SearchWitness(discovery: line.root, best: line.moves, played: line.moves)
        result.scores = .init(earlyBest: 1000, earlyPlayed: 1000, best: 1000, played: 1000, agreed: true)
        result.reviewEvidence = .init(early: ReviewStanding(pair), late: ReviewStanding(pair), playedWasBest: true)
        result.comparison = .init(gap: 350, floor: 1000, otherLine: ["c5b4", "c3b4"], sacrifice: false, reviewEdge: 18)
        try record(result, at: 13, in: entry, job: &job)
        let game = entry.game
        #expect(game.quality(at: 13, analysis: job) == .great)
        #expect(game.reviewExplanation(at: 13, analysis: job) == "Moves the bishop away from the b4 pawn. Nothing else was as good.")
        #expect(job.reportMove(at: 13)?.reviewDetails.contains("18 win-chance points") == true)
        #expect(game.reviewExplanation(at: 0, analysis: job) == "A quiet move. A known opening move.")
        #expect(game.reviewExplanation(at: 13, analysis: nil) == "Moves the bishop away from the b4 pawn.")
        for analysis in [job, nil] {
            for index in game.moves.indices {
                let text = try #require(game.reviewExplanation(at: index, analysis: analysis))
                #expect(game.reviewNote(at: index, analysis: analysis, inReport: true)?.text == text)
                #expect((1...2).contains(text.split(separator: ".").count))
                for forbidden in ["%", "percentage", "expected score", "win-chance", "both searches", "Stockfish"] {
                    #expect(!text.localizedCaseInsensitiveContains(forbidden))
                }
            }
        }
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
        #expect(reason.contains("forks"))
        #expect(note.text == reason)
        #expect(note.text.split(separator: ".").count <= 2)
        #expect(note.exchangeLesson == nil)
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

    @Test func omitDisputedAndTableCoveredResultsButKeepCurrentMisses() throws {
        let entry = try item("1.e4 e5 2.Bc4 a6 3.Nc3 Bb4 4.Qh5 Nf6 5.Qxf7# 1-0", side: .white)
        var job = GameAnalysis(entry)
        var result = try assessment("d1h5 d8e7", "g1f3")
        result.material = MaterialReview([18], .uncertain, "Knight on c3")
        try record(result, at: 6, in: entry, job: &job)
        #expect(entry.game.reviewExplanation(at: 6, analysis: job) != nil)
        job.toggleDispute(6)
        #expect(entry.game.reviewExplanation(at: 6, analysis: job) == nil)
        #expect(entry.game.reviewNote(at: 6, analysis: job, inReport: true) == nil)
        #expect(job.grade(at: 6) == nil && GameMoment(item: entry, ply: 6).grade(in: [entry.id: job]) == nil)
        let disputed = GameReport(item: entry, analysis: job)
        #expect(disputed.turningPoints.isEmpty && !disputed.canPractice(6, item: entry))
        job.toggleDispute(6)
        #expect(GameReport(item: entry, analysis: job).turningPoints == [6])
        let uncertain = Assessment(best: "g1f3", bestLine: ["g1f3"], playedLine: ["d1h5"], verdict: "",
                                   detail: "", stable: false, scores: result.scores, reviewEvidence: result.reviewEvidence)
        try record(uncertain, at: 6, in: entry, job: &job)
        #expect(uncertain.trainingGrade == .miss)
        #expect(entry.game.reviewExplanation(at: 6, analysis: job) == "Nf3 develops the knight. You were winning, but now the position is equal.")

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
        #expect(end.grade(at: 0) == .sound && GameReport(item: ending, analysis: end).turningPoints.isEmpty)
    }
}
