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

    @MainActor @Test func liveAndResumedAnswersShareSavedEvidenceAndRejectStaleChecks() async throws {
        let game = try item("1.f3 e5 2.g4 Qh4# 0-1", side: .white)
        let key = Exercise.game(game.id, 0)
        let decision = try #require(Decision(key, library: [game]))
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([game])
        let engine = LocalEngine()
        // Simulate a saved answer committed before the game's evidence arrived.
        try #require(library.edit {
            $0.start(items: [key], minutes: 5, games: [game])
            $0.submit(decision.example, library: [game])
        })
        let answer = try #require(library.practice.answer)
        try #require(answer.assessment == nil)
        var job = GameAnalysis(game)
        try record(assessment("f2f3", "e2e4"), at: 0, in: game, job: &job)
        library.checkpoint([job])
        var run = PuzzleRun(line: ["e2e4"])
        _ = run.accept(decision.example)

        let stale = PracticeAnswerCheck(library: library, engine: engine, decision: decision, connection: UUID())
        try await stale.record(answer, retry: false, unscored: false)
        #expect(library.practice.answer?.assessment == nil)
        await #expect(throws: CancellationError.self) { try await stale.puzzle(run, personal: true) }

        let current = PracticeAnswerCheck(library: library, engine: engine, decision: decision, connection: nil)
        let cancelled = Task { @MainActor in
            try await current.record(answer, retry: false, unscored: false)
        }
        cancelled.cancel()
        try await cancelled.value
        #expect(library.practice.answer?.assessment == nil)

        let result = try await current.puzzle(run, personal: true)
        #expect(result.grade == .miss)
        try await current.record(answer, retry: false, unscored: false)
        #expect(library.practice.answer?.assessment == result)
        #expect(library.practice.attempts.count == 1)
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

    @Test(arguments: [BoardPerspective.white, .black])
    func onlyAnAgreedPairOfMistakesCreditsThePreviousMove(player: BoardPerspective) throws {
        let entry = try item("1.a3 c5 1/2-1/2", side: player)
        var job = GameAnalysis(entry)
        let game = entry.game
        let miss = try assessment("c7c5", "e7e5", before: "cp 300", after: "cp 49")
        try record(miss, at: 1, in: entry, job: &job)
        #expect(game.missedChance(at: 1, analysis: job) == .win)
        #expect(game.reviewExplanation(at: 1, analysis: job)?.contains("gave") == false)
        let earlier = try assessment("a2a3", "d2d4", before: "cp 0", after: "cp -300")
        try record(earlier, at: 0, in: entry, job: &job)
        let note = player == .black ? "With a3, your opponent gave you a winning position." :
            "With a3, you gave your opponent a winning position."
        for report in [false, true] {
            let text = try #require(game.reviewNote(at: 1, analysis: job, inReport: report)?.text)
            #expect(text.contains(note) && text.contains("e5"))
        }
        #expect(job.grade(at: 1) == .miss && job.reportMove(at: 1)?.assessment == miss)
        #expect(game.quality(at: 1, analysis: job) == .missed)
        #expect(game.missedChance(at: 0, analysis: job) == nil)
        #expect(game.missedChance(at: 2, analysis: job) == nil)

        let alreadyLosing = try assessment("a2a3", "d2d4", before: "cp -300", after: "cp -800")
        try record(alreadyLosing, at: 0, in: entry, job: &job)
        #expect(game.reviewExplanation(at: 1, analysis: job)?.contains("gave") == false)

        var unconfirmed = miss
        unconfirmed.witness = nil
        for result in [unconfirmed, try assessment("c7c5", "e7e5", early: "cp 299"),
                       try assessment("c7c5", "e7e5", after: "cp 50"),
                       try assessment("c7c5", "e7e5", after: "cp 310")] {
            try record(result, at: 1, in: entry, job: &job)
            #expect(game.missedChance(at: 1, analysis: job) == nil)
        }
    }

    @Test func aDrawNeedsALegalResourceEvenWhenTheScoreWasEqual() throws {
        let entry = try item("1.Nf3 Nf6 2.Ng1 Ng8 3.Nf3 Nf6 4.Ng1 e5 0-1", side: .black)
        var job = GameAnalysis(entry)
        try record(assessment("f6g8", "e7e5", before: "cp 0", after: "cp -400"), at: 3, in: entry, job: &job)
        #expect(entry.game.missedChance(at: 3, analysis: job) == nil)
        try record(assessment("e7e5", "f6g8", before: "cp 0", after: "cp -400"), at: 7, in: entry, job: &job)
        #expect(entry.game.missedChance(at: 7, analysis: job) == .draw)
        #expect(entry.game.reviewExplanation(at: 7, analysis: job) == "A draw claim was available here.")
        try record(assessment("e7e5", "f6g8"), at: 7, in: entry, job: &job)
        #expect(entry.game.missedChance(at: 7, analysis: job) == nil)
    }

    @Test func aStalemateCanMissAnImmediateMate() throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "k7/2Q5/2K5/8/8/8/5PPP/8 w - - 0 1"]

        1.Qb6 1/2-1/2
        """, side: .black)
        var job = GameAnalysis(entry)
        try record(assessment("c7b6", "c7b7", before: "mate 1"), at: 0, in: entry, job: &job)
        #expect(entry.game.missedChance(at: 0, analysis: job) == .mate)
        #expect(entry.game.reviewExplanation(at: 0, analysis: job) == "Qb6 stalemates. Qb7# was checkmate.")
        try record(assessment("c7b6", "c7b7", before: "mate 1", early: "cp 0"), at: 0, in: entry, job: &job)
        #expect(entry.game.missedChance(at: 0, analysis: job) != .mate)
    }

    @Test func aCaptureCanSecureAnImmediateDraw() throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "7k/8/8/8/8/8/4r3/4K3 w - - 0 1"]

        1.Kd1 0-1
        """, side: .white)
        var job = GameAnalysis(entry)
        try record(assessment("e1d1", "e1e2", before: "cp 0", after: "cp -400"), at: 0, in: entry, job: &job)
        #expect(entry.game.missedChance(at: 0, analysis: job) == .draw)
        #expect(entry.game.reviewExplanation(at: 0, analysis: job) == "Kxe2 would have drawn immediately.")
    }

    @Test func countedMissWithoutABadgeNamesTheQuietAlternativeAndAgreedReply() throws {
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
                #expect(text == "After \(side == .white ? "c4" : "g5"), your opponent can play \(side == .white ? "g5" : "c4"). \(alternative) was better.")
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
            (0, -40, .good, .sound, "Develops the knight."),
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
            #expect(note.text == "d4 was better, but \(who) still winning.")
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
                let action = ply == 1 ? "c5 controls d4. " : ""
                #expect(note.text == "\(action)\(better) was better, but \(who) still winning.")
            }
        }
    }

    @Test func recheckedMoveUsesTheCurrentAlternativeWithThePreservedBadge() throws {
        let entry = try item("1.a3 c5 1/2-1/2", side: .white)
        for (old, mark, best, score, expected) in [
            ("cp -40", MoveQuality.good, "e2e4", "cp -80", "e4 was better."),
            ("cp -180", .mistake, "a2a3", "cp 0", "A quiet move. The position stays about even.")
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
            #expect(note.text == "The better move, dxe5, takes back the knight. The position was equal, but now you’re worse.")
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
            "The better move, Bxa6, takes the knight. You were winning, but now the position is equal.")
        result.witness = .init(discovery: result.best, best: result.bestLine, played: result.playedLine)
        try record(result, at: 0, in: entry, job: &job)
        #expect(entry.game.reviewExplanation(at: 0, analysis: job) ==
            "The better move, Bxa6, wins a knight. You were winning, but now the position is equal.")
    }

    @Test func betterMoveNamesThePinnedPieceThatCannotCapture() throws {
        let entry = try item("""
        [SetUp "1"]
        [FEN "4k2r/5ppp/3p4/4p3/8/8/5PPP/4R1K1 w k - 0 1"]

        1.h3 O-O 1/2-1/2
        """, side: .white)
        var job = GameAnalysis(entry)
        // Both searches identify the miss but disagree on the size of White's advantage.
        let result = try assessment("h2h3 e8g8", "f2f4 e8g8", before: "cp 250", early: "cp 350")
        try record(result, at: 0, in: entry, job: &job)
        try #require(job.grade(at: 0) == .miss)
        for inReport in [false, true] {
            let note = try #require(entry.game.reviewNote(at: 0, analysis: job, inReport: inReport))
            #expect(note.text == "f4 was better. It attacks the e5 pawn. That pawn can’t take on f4 because the rook on e1 pins it to the king.")
        }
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
            let parts = action.split(separator: " ", maxSplits: 1)
            let who = game.positions[index].turn == .black ? "You were" : "Your opponent was"
            #expect(game.reviewExplanation(at: index, analysis: job) ==
                "The better move, \(parts[0]), \(parts[1]) \(who) winning, but now the position is equal.")
        }
    }

    @Test func thePlayedReplyCannotConfirmAnAlternativeThreat() throws {
        let entry = try item("1.e4 e5 2.h3 Nc6 1/2-1/2", side: .white)
        var result = try assessment("h2h3 b8c6", "g1f3 b8c6")
        result.witness = .init(discovery: result.best, best: ["g1f3", "d7d6"], played: result.playedLine)
        var job = GameAnalysis(entry)
        try record(result, at: 2, in: entry, job: &job)
        #expect(entry.game.reviewExplanation(at: 2, analysis: job) ==
            "The better move, Nf3, develops the knight. You were winning, but now the position is equal.")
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
        let who = player == .white ? "your opponent" : "you"
        for inReport in [false, true] {
            let note = try #require(entry.game.reviewNote(at: 0, analysis: job, inReport: inReport))
            #expect(note.text == "After a3, \(who) can play e5. d4 was better.")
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
        #expect(entry.game.reviewExplanation(at: 1, analysis: job) == "This leaves the openings the app knows.")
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
            let expected = played.hasSuffix("f8e8") ?
                "After Re8 Rxe8+, Black can take back with Kxe8. Kg7 was better." :
                "Kg7 was better. You were winning, but now the position is equal."
            #expect(note.text == expected)
            #expect(note.exchangeLesson == nil)
        }
    }

    @Test func nameThePieceGivenUpOnlyAfterTheExchangeIsProved() throws {
        for (fen, played, best, san, reply, solution) in [
            ("1nN3k1/4q1pp/8/2b5/8/8/7P/7K b - - 0 1", "b8a6 c8e7 c5e7", "e7d7", "Na6", "Nxe7+", "Qd7"),
            ("7k/7p/8/8/2B5/8/4Q1PP/1Nn3K1 w - - 0 1", "b1a3 c1e2 c4e2", "e2d2", "Na3", "Nxe2+", "Qd2")
        ] {
            let board = try Position(fen: fen)
            let entry = try item("[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(san) 1/2-1/2", side: board.turn)
            var job = GameAnalysis(entry)
            var checked = try assessment(played, best, after: "cp -300")
            try record(checked, at: 0, in: entry, job: &job)
            #expect(entry.game.reviewExplanation(at: 0, analysis: job) ==
                    "\(san) allows \(reply), winning the queen for a knight. \(solution) was better.")

            // An agreed first capture is insufficient if only one line continues.
            checked.witness = .init(discovery: best, best: [best], played: Array(checked.playedLine.prefix(2)))
            try record(checked, at: 0, in: entry, job: &job)
            let uncertain = try #require(entry.game.reviewExplanation(at: 0, analysis: job))
            #expect(uncertain.contains(solution) && uncertain.contains("better"))
            #expect(!uncertain.contains(reply) && !uncertain.contains("queen for"))
            #expect(uncertain.hasSuffix("You were winning, but now you’re worse."))
        }
    }

    @Test func anEqualKnightTradeIncludesTheRecapture() throws {
        for (fen, played, best, move, reply, recapture, color) in [
            ("6k1/7p/2n5/8/3P4/5N2/7P/6K1 w - - 0 1", "f3e5 c6e5 d4e5", "h2h3", "Ne5", "Nxe5", "dxe5", "White"),
            ("6k1/7p/5n2/3p4/8/2N5/7P/6K1 b - - 0 1", "f6e4 c3e4 d5e4", "h7h6", "Ne4", "Nxe4", "dxe4", "Black")
        ] {
            let entry = try item("[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(move) 1/2-1/2", side: .white)
            var job = GameAnalysis(entry)
            try record(assessment(played, best), at: 0, in: entry, job: &job)
            let note = try #require(entry.game.reviewExplanation(at: 0, analysis: job))
            #expect(note.hasPrefix("After \(move) \(reply), \(color) can take back with \(recapture)."))
            #expect(!note.contains("losing") && !note.contains("winning"))
        }
    }

    @Test func forcedMateRequiresTheScoreAndTheReplyRequiresAgreement() throws {
        for (fen, played, best, move, reply) in [
            ("r3k3/8/8/8/8/8/5PPP/3R2K1 w - - 0 1", "d1d2 a8a1 d2d1 a1d1", "h2h3", "Rd2", "Ra1+"),
            ("3r2k1/5ppp/8/8/8/8/8/R3K3 b - - 0 1", "d8d7 a1a8 d7d8 a8d8", "h7h6", "Rd7", "Ra8+")
        ] {
            let entry = try item("[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(move) 1/2-1/2", side: .white)
            var job = GameAnalysis(entry)
            var result = try assessment(played, best, after: "mate -2")
            try record(result, at: 0, in: entry, job: &job)
            let forced = try #require(entry.game.reviewExplanation(at: 0, analysis: job))
            #expect(forced.hasPrefix("\(move) allows forced mate starting with \(reply)."))
            result.witness = .init(discovery: best, best: [best], played: Array(result.playedLine.prefix(1)))
            try record(result, at: 0, in: entry, job: &job)
            let short = try #require(entry.game.reviewExplanation(at: 0, analysis: job))
            #expect(short.hasPrefix("\(move) allows forced mate.") && !short.contains(reply))

            try record(assessment(played, best), at: 0, in: entry, job: &job)
            let line = try #require(entry.game.reviewExplanation(at: 0, analysis: job))
            #expect(line.hasPrefix("\(move) allows a mating line starting with \(reply)."))
        }
    }

    @Test func aDiscoveryNamesThePieceInTwoSentences() throws {
        for (fen, played, best, message) in [
            ("8/8/5p2/2pkp1p1/1p4P1/1P1PK3/r1P1RP2/8 w - - 0 41", "f2f3 a2a1", "c2c4 b4c3 e2a2",
             "c4+ was better because it clears c2. After bxc3, the rook on e2 can play Rxa2."),
            ("8/7p/7k/6p1/1R4pr/8/5K2/5B2 b - - 1 57", "h4h2 f1g2", "g4g3 f2g3 h4b4",
             "g3+ was better because it clears g4. After Kxg3, the rook on h4 can play Rxb4.")
        ] {
            let history = try LabLine(start: Position(fen: fen))
            var result = try assessment(played, best)
            #expect(MoveExplanation(history: history, assessment: result)?.mistakeReason == message)
            result.witness = .init(discovery: result.best, best: Array(result.bestLine.prefix(2)), played: result.playedLine)
            #expect(MoveExplanation(history: history, assessment: result)?.mistakeReason?.contains("clears") != true)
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
        #expect(game.reviewExplanation(at: 13, analysis: job) == "Moves the bishop away from the b4 pawn.")
        #expect(job.reportMove(at: 13)?.reviewDetails.contains("18 win-chance points") == true)
        #expect(game.reviewExplanation(at: 0, analysis: job) == "e4 gives the bishop on f1 a path to c4 or b5. The pawn also controls d5 and f5.")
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
        #expect(note.text == "Ne7+ was better because it forks the queen on c8 and the king on g8. " +
                "Your opponent was clearly better, but now the position is equal.")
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
            #expect(entry.game.missedChance(at: index + 1, analysis: job) == .mate)
        }
    }

    @Test func omitDisputesAndKeepBoardObservationsSeparateFromTables() throws {
        let entry = try item("1.e4 e5 2.Bc4 a6 3.Nc3 Bb4 4.Qh5 Nf6 5.Qxf7# 1-0", side: .white)
        var job = GameAnalysis(entry)
        var result = try assessment("d1h5 d8e7", "g1f3")
        result.material = MaterialReview([18], .uncertain, "Knight on c3")
        try record(result, at: 6, in: entry, job: &job)
        #expect(entry.game.reviewExplanation(at: 6, analysis: job) != nil)
        job.toggleDispute(6)
        #expect(entry.game.missedChance(at: 6, analysis: job) == nil)
        #expect(entry.game.reviewExplanation(at: 6, analysis: job) == nil)
        #expect(entry.game.reviewNote(at: 6, analysis: job, inReport: true) == nil)
        #expect(job.grade(at: 6) == nil && GameMoment(item: entry, ply: 6).grade(in: [entry.id: job]) == nil)
        let disputed = GameReport(item: entry, analysis: job)
        #expect(disputed.turningPoints.isEmpty && !disputed.canPractice(6, item: entry))
        #expect(job.keyMomentCount(in: entry) == 0)
        job.toggleDispute(6)
        #expect(GameReport(item: entry, analysis: job).turningPoints == [6])
        #expect(job.keyMomentCount(in: entry) == 1)
        let uncertain = Assessment(best: "g1f3", bestLine: ["g1f3"], playedLine: ["d1h5"], verdict: "",
                                   detail: "", stable: false, scores: result.scores, reviewEvidence: result.reviewEvidence)
        try record(uncertain, at: 6, in: entry, job: &job)
        #expect(uncertain.trainingGrade == .miss)
        #expect(entry.game.reviewExplanation(at: 6, analysis: job) == "The better move, Nf3, develops the knight. You were winning, but now the position is equal.")

        let ending = try item("""
        [SetUp "1"]
        [FEN "7k/8/6p1/8/8/2P5/8/K7 w - - 0 1"]

        c4 1/2-1/2
        """, side: .white)
        var end = GameAnalysis(ending)
        try record(assessment("c3c4", "a1b2"), at: 0, in: ending, job: &end)
        end.add(EndingReview(rules: EndingReview.version, catalog: EndgameTables.catalog, reviewed: .distantPast,
                             checked: .distantPast, before: .draw, best: .draw, played: .draw), at: 0)
        #expect(ending.game.reviewExplanation(at: 0, analysis: end)?.contains("passed pawn") == true)
        #expect(ending.game.missedChance(at: 0, analysis: end) == nil)
        #expect(end.grade(at: 0) == .sound && GameReport(item: ending, analysis: end).turningPoints.isEmpty)
        #expect(end.keyMomentCount(in: ending) == 0)
    }

    @Test func aDevelopmentComparisonKeepsThePawnMovesPurpose() throws {
        let game = try item("1.d4 d5 2.c4 e6 3.Nc3 Nf6 4.Bg5 Be7 5.e3 O-O 6.Nf3 h6 7.Bh4 b6 8.cxd5 Nxd5 1-0", side: .black)
        var job = GameAnalysis(game)
        try record(assessment("b7b6 c4d5 f6d5", "b8d7 a1c1 c7c6"), at: 13, in: game, job: &job)
        #expect(game.game.reviewExplanation(at: 13, analysis: job) ==
                "b6 opens a diagonal for the bishop on c8. Nbd7 was better, bringing the knight into play immediately.")
    }
}
