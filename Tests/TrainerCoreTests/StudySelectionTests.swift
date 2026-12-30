import Foundation
import Testing
@testable import TrainerCore

struct StudySelectionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ side: BoardPerspective, moves: String = "1.e4 e5 2.Nf3 Nc6 1-0",
                      fen: String? = nil) throws -> LibraryGame {
        let setup = fen.map { "[SetUp \"1\"]\n[FEN \"\($0)\"]\n" } ?? ""
        let bytes = Data(("[Event \"Synthetic study\"]\n" + setup + "\n" + moves).utf8)
        return LibraryGame(game: try #require(PGN.parse(bytes).games.first), side: side, imported: .distantPast)
    }

    private func assessment(best: String, played: String, score: Int? = nil) -> Assessment {
        var result = Assessment(best: best, bestLine: [best], playedLine: [played], verdict: "Fixture", detail: "",
                                stable: true, grade: best == played ? .sound : .miss,
                                witness: SearchWitness(discovery: best, best: [best], played: [played]))
        if let score {
            result.scores = MatchedScores(earlyBest: score, earlyPlayed: 0, best: score, played: 1500, agreed: false)
        }
        return result
    }

    private func checkToday(_ practice: Practice, game: LibraryGame, analyses: [String: GameAnalysis],
                            due: [Exercise], excluded: Exercise? = nil) async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let resources = DailyResources(linked: [], range: 1000...1600, store: ReferencePuzzleStore(file: file))
        let badge = await practice.dueReviews(games: [game], analyses: analyses, linked: [],
                                               store: resources.store, now: now)
        #expect(badge.decisions == due && badge.count == due.count)
        for minutes in [10, 0] {
            var shortcut = practice
            let started = shortcut.startDueReviews(minutes: minutes, games: [game], analyses: analyses, now: now)
            #expect(started == !due.isEmpty)
            #expect((shortcut.active?.items ?? []) == due)
            #expect(shortcut.schedule == practice.schedule && shortcut.attempts == practice.attempts)

            let session = DailySession(minutes: minutes, count: 1, samples: false, seed: 1)
            let planner = DailyPlanner(practice: practice, games: [game], analyses: analyses,
                                       resources: resources, now: now, session: session)
            let choices = await planner.choices()
            #expect(choices.filter(\.slot.due).compactMap(\.exercise) == due)
            if let first = due.first { #expect(choices.first?.exercise == first) }
            if let excluded { #expect(!choices.contains { $0.exercise == excluded }) }
        }
    }

    @Test func bestPlayAtBothBudgetsIsIndependentOfTheActualMove() throws {
        var result = assessment(best: "b1c3", played: "g1f3")
        #expect(!result.alreadyLostForStudy)
        func standing(_ best: String, played: String) throws -> ReviewStanding {
            let choice = try #require(SearchLine("info depth 15 score \(best) wdl 0 0 1000 pv b1c3"))
            let actual = try #require(SearchLine("info depth 15 score \(played) wdl 0 0 1000 pv g1f3"))
            return ReviewStanding(Comparison(best: choice, played: actual, practiceTolerance: true))
        }
        for (early, late, lost) in [("cp -673", "cp -500", true), ("mate -7", "mate -8", true),
                                    ("cp -673", "cp -499", false), ("cp 0", "cp 0", false),
                                    ("mate 2", "mate 3", false)] {
            result.reviewEvidence = try ReviewEvidence(early: standing(early, played: "mate -2"),
                                                       late: standing(late, played: "cp -1000"), playedWasBest: false)
            #expect(result.alreadyLostForStudy == lost)
        }
        result.reviewEvidence = nil
        result.scores = MatchedScores(earlyBest: 50, earlyPlayed: 0, best: 5, played: 1500, agreed: false)
        #expect(result.alreadyLostForStudy)
        result.scores = MatchedScores(earlyBest: 51, earlyPlayed: 0, best: 5, played: 0, agreed: true)
        #expect(!result.alreadyLostForStudy)
        result.firstMove = .init(.estimatedLoss)
        #expect(result.alreadyLostForStudy)
        result.firstMove = .exact(.loss, .loss)
        #expect(result.alreadyLostForStudy)
        result.firstMove = .exact(.draw, .loss)
        #expect(!result.alreadyLostForStudy)
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func automaticallyWithheldDuePositionsRemainAvailableForExplicitReview(_ side: BoardPerspective) async throws {
        let game = try item(side)
        let ply = side == .white ? 2 : 3
        let exercise = Exercise.game(game.id, ply)
        let move = game.game.moves[ply].uci
        let result = assessment(best: move, played: move, score: 0)
        var job = GameAnalysis(game)
        try job.record(.init(assessment: result, engine: "Fixture", checked: now), at: ply, in: game)
        let jobs = [game.id: job]
        var practice = Practice()
        practice.scheduleReview(exercise, days: 1, now: now.addingTimeInterval(-86_400))
        let due = practice.dueDate(exercise)
        #expect(!exercise.eligibleForStudy(in: [game], analyses: jobs))
        await checkToday(practice, game: game, analyses: jobs, due: [], excluded: exercise)
        #expect(practice.queue(personal: true, library: [game], minutes: 1, now: now, analyses: jobs).isEmpty)
        #expect(await practice.reviewBatch(.personal, games: [game], analyses: jobs, now: now) == nil)
        #expect(await practice.reviewBatch(.saved, games: [game], analyses: jobs, now: now)?.current == exercise)
        #expect(practice.availableReviews(in: [game], analyses: jobs, now: now, dueOnly: true) == [exercise])
        practice.start(items: [exercise], minutes: 0, games: [game], analyses: jobs, now: now)
        #expect(practice.active?.current == exercise && practice.attempts.isEmpty && practice.dueDate(exercise) == due)
    }

    @Test func unconfirmedReviewsKeepTheirDueDatesUntilPracticeCanOfferAHint() async throws {
        let game = try item(.white)
        let exercise = Exercise.game(game.id, 2)
        var practice = Practice()
        practice.scheduleReview(exercise, days: 1, now: now.addingTimeInterval(-86_400))
        let original = practice
        await checkToday(practice, game: game, analyses: [:], due: [], excluded: exercise)
        #expect(practice.savedReviews(in: [game], analyses: [:], now: now).waiting == [exercise])

        let confirmed = try confirmedPracticeAnalyses([game])
        var result = try #require(confirmed[game.id]?.results[2]?.assessment)
        result.witness = nil
        var unconfirmed = GameAnalysis(game)
        try unconfirmed.record(.init(assessment: result, engine: "Fixture", checked: now), at: 2, in: game)
        let jobs = [game.id: unconfirmed]
        await checkToday(practice, game: game, analyses: jobs, due: [], excluded: exercise)
        let pending = practice.savedReviews(in: [game], analyses: jobs, now: now)
        #expect(pending.waiting == [exercise] && pending.available.isEmpty && pending.dueCount == 0)
        #expect(practice.availableReviews(in: [game], analyses: jobs, now: now).isEmpty)
        #expect(await practice.reviewBatch(.saved, games: [game], analyses: jobs, now: now) == nil)
        #expect(await practice.reviewBatch(.personal, games: [game], analyses: jobs, now: now) == nil)
        #expect(practice.queue(personal: true, library: [game], minutes: 5, now: now, analyses: jobs).isEmpty)
        #expect(practice.dueDate(exercise) == now && practice.reviewList == [exercise])

        await checkToday(practice, game: game, analyses: confirmed, due: [exercise])
        let ready = practice.savedReviews(in: [game], analyses: confirmed, now: now)
        #expect(ready.waiting.isEmpty && ready.available == [exercise] && ready.dueCount == 1)
        #expect(practice.availableReviews(in: [game], analyses: confirmed, now: now, dueOnly: true) == [exercise])
        #expect(practice == original)
    }

    @Test func savedReviewsExcludeHeldAndBlockedDecisionsAndCountOnlyPlayableDueCards() throws {
        let game = try item(.white, moves: "1.e4 e5 2.Nf3 Nc6 3.Bc4 Nf6 4.d3 d6 1-0")
        let jobs = try confirmedPracticeAnalyses([game])
        let ready = Exercise.game(game.id, 2), held = Exercise.game(game.id, 4)
        let waiting = Exercise.game(game.id, 6), blocked = Exercise.punish(game.id, 2)
        let later = Exercise.sample(Sample.all[0].id)
        var practice = Practice()
        for exercise in [ready, held, blocked] {
            practice.scheduleReview(exercise, days: 1, now: now.addingTimeInterval(-86_400))
        }
        practice.scheduleReview(waiting, days: 1, now: now)
        practice.scheduleReview(later, days: 2, now: now)
        let until = now.addingTimeInterval(10)
        practice.reservations = [held: until]
        let original = practice

        let saved = practice.savedReviews(in: [game], analyses: jobs, now: now)
        #expect(saved.available == [ready, later] && saved.waiting == [waiting] && saved.dueCount == 1)
        #expect(saved.available == practice.availableReviews(in: [game], analyses: jobs, now: now))
        let released = practice.savedReviews(in: [game], analyses: jobs, now: until)
        #expect(released.waiting == [held, waiting] && released.dueCount == 1)
        #expect(practice == original)

        practice.scheduleReview(waiting, days: nil)
        let removed = practice.savedReviews(in: [game], analyses: jobs, now: until)
        #expect(removed.waiting == [held] && removed.available == saved.available)
        #expect(practice.dueDate(waiting) == nil && practice.dueDate(held) == original.dueDate(held))
    }

    @Test func todayStartsThePlayableReviewWhileTrainKeepsTheOlderLoss() async throws {
        let game = try item(.white, moves: "1.e4 e5 2.Nf3 Nc6 3.Bc4 Nf6 4.d3 d6 1-0")
        let lost = Exercise.game(game.id, 2)
        let playable = Exercise.game(game.id, 4)
        var job = try confirmedPracticeAnalysis(game, at: 4)
        let loss = assessment(best: "g1f3", played: "g1f3", score: 0)
        try job.record(.init(assessment: loss, engine: "Fixture", checked: now), at: 2, in: game)
        let jobs = [game.id: job]
        var practice = Practice()
        let scheduled = now.addingTimeInterval(-2 * 86_400)
        practice.scheduleReview(lost, days: 1, now: scheduled)
        practice.scheduleReview(playable, days: 2, now: scheduled)
        await checkToday(practice, game: game, analyses: jobs, due: [playable], excluded: lost)
        #expect(practice.availableReviews(in: [game], analyses: jobs, now: now, dueOnly: true) == [lost, playable])
        #expect(practice.dueDate(lost) == now.addingTimeInterval(-86_400) && practice.dueDate(playable) == now)
    }

    @Test func ordinaryForcedMateWithoutAReportStaysOutOfAutomaticRepeatsAndDueReviews() async throws {
        let game = try item(.white)
        let exercise = Exercise.game(game.id, 2)
        let submitted = now.addingTimeInterval(-86_400)
        let line = try #require(SearchLine("info depth 15 score mate -6 wdl 0 0 1000 pv g1f3"))
        let comparison = Comparison(best: line, played: line, practiceTolerance: true)
        let loss = comparison.reviewAnswer(earlier: comparison, saved: nil)
        var practice = Practice()
        practice.start(items: [exercise], minutes: 5, games: [game], now: submitted)
        let submittedFirst = practice.submit(game.game.moves[2], library: [game], now: submitted)
        try #require(submittedFirst)
        let id = try #require(practice.answer?.id)
        practice.record(loss, for: id, library: [game])
        try #require(practice.answer?.assessment?.alreadyLostForStudy == true)
        practice.finish()
        for days: Int? in [nil, 1] {
            practice.scheduleReview(exercise, days: days, now: submitted)
            #expect(practice.queue(personal: true, library: [game], minutes: 5, now: now).isEmpty)
            #expect(await practice.reviewBatch(.personal, games: [game], analyses: [:], now: now) == nil)
            await checkToday(practice, game: game, analyses: [:], due: [], excluded: exercise)
        }
        #expect(practice.dueDate(exercise) == now)
        #expect(await practice.reviewBatch(.saved, games: [game], analyses: [:], now: now) == nil)
        var job = GameAnalysis(game)
        let saved = assessment(best: "g1f3", played: "g1f3", score: 1000)
        try job.record(.init(assessment: saved, engine: "Fixture", checked: now), at: 2, in: game)
        await checkToday(practice, game: game, analyses: [game.id: job], due: [exercise])
        #expect(await practice.reviewBatch(.saved, games: [game], analyses: [game.id: job], now: now)?.current == exercise)
        #expect(practice.queue(personal: true, library: [game], minutes: 5, now: now,
                               analyses: [game.id: job]) == [exercise])
        practice.start(items: [exercise], minutes: 5, games: [game], now: now)
        let submittedAgain = practice.submit(game.game.moves[2], library: [game], now: now)
        try #require(submittedAgain)
        let latest = try #require(practice.answer?.id)
        practice.record(saved, for: latest, library: [game])
        #expect(StudyAttempts(practice.attempts)[exercise] == saved)
        practice.attempts[1].puzzleSet = UUID()
        #expect(StudyAttempts(practice.attempts)[exercise] == loss)
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func uncheckedDeficitNeedsACredibleSave(_ side: BoardPerspective) async throws {
        let fen = side == .white
            ? "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/R1BQKBNR w KQkq - 0 1"
            : "r1bqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
        let game = try item(side, moves: "1.e4 e5 2.Nf3 Nf6 1-0", fen: fen)
        let ply = side == .white ? 2 : 3
        let exercise = Exercise.game(game.id, ply)
        let move = game.game.moves[ply].uci
        #expect(game.game.positions[ply].balance(for: side) == -3)
        #expect(!exercise.eligibleForStudy(in: [game], analyses: [:]))
        #expect(Practice().queue(personal: true, library: [game], minutes: 5, now: now).isEmpty)
        var practice = Practice()
        practice.scheduleReview(exercise, days: 1, now: now.addingTimeInterval(-86_400))
        await checkToday(practice, game: game, analyses: [:], due: [], excluded: exercise)
        #expect(practice.availableReviews(in: [game], analyses: [:], now: now, dueOnly: true).isEmpty)
        #expect(practice.dueDate(exercise) == now)
        var job = GameAnalysis(game)
        for (score, expected) in [(899, false), (900, true)] {
            let result = assessment(best: move, played: move, score: score)
            try job.record(.init(assessment: result, engine: "Fixture", checked: now), at: ply, in: game)
            #expect(exercise.eligibleForStudy(in: [game], analyses: [game.id: job]) == expected)
            #expect(practice.availableReviews(in: [game], analyses: [game.id: job], now: now) == [exercise])
            await checkToday(practice, game: game, analyses: [game.id: job],
                             due: expected ? [exercise] : [], excluded: expected ? nil : exercise)
        }
    }

    @Test func currentTableResultTakesPrecedenceOverAnEngineEstimate() throws {
        let game = try item(.white, moves: "1.Kb4 Ka7 1-0", fen: "1k6/8/8/K7/4P3/8/8/8 w - - 0 1")
        let exercise = Exercise.game(game.id, 0)
        for (outcome, score) in [(EndgameOutcome.draw, 0), (.loss, 1000)] {
            var job = GameAnalysis(game)
            let result = assessment(best: "a5b4", played: "a5b4", score: score)
            try job.record(.init(assessment: result, engine: "Fixture", checked: now), at: 0, in: game)
            job.add(EndingReview(rules: EndingReview.version, catalog: EndgameTables.catalog, reviewed: now, checked: now,
                                 before: outcome, best: nil, played: nil), at: 0)
            #expect(exercise.eligibleForStudy(in: [game], analyses: [game.id: job]) == (outcome == .draw))
        }
    }

    @Test func exactTaskProofOverridesOnlyTheEstimate() throws {
        let game = try item(.white, moves: "1.Kb4 Ka7 1-0", fen: "1k6/8/8/K7/4P3/8/8/8 w - - 0 1")
        let exercise = Exercise.game(game.id, 0)
        let board = game.game.positions[0]
        let leader = try #require(board.parse("a5b6"))
        var outcomes = Dictionary(uniqueKeysWithValues: board.legalMoves.map { ($0, LabOutcome.loss) })
        outcomes[leader] = .draw
        let choices = LabChoices(before: .draw, results: outcomes, principal: leader)
        let mixed = try #require(MixedDetector.exact(board, choices: choices))
        func line(_ move: String) -> EpisodeLine {
            EpisodeLine(moves: [move], earlier: [move], proof: .unique([.table(EndgameTables.catalog)]))
        }
        let pair = MistakeEpisode(id: UUID(), gameID: game.id, ply: 0, prevention: line("a5b6"),
                                  punishment: line("b8c8"), effect: .missed, consequence: "Fixture",
                                  exact: true, checked: now, engine: "Fixture", sourceDate: now)
        let result = assessment(best: "a5b6", played: "a5b4", score: 0)
        var base = GameAnalysis(game)
        try base.record(.init(assessment: result, engine: "Fixture", checked: now), at: 0, in: game)
        #expect(!exercise.eligibleForStudy(in: [game], analyses: [game.id: base]))
        var puzzleJob = base, mixedJob = base, pairJob = base
        try puzzleJob.recordPuzzle(pair.prevention.proof, at: 0, in: game)
        try mixedJob.recordMixed(MixedReview(proof: mixed, original: .miss, engine: "Fixture", checked: now),
                                 at: 0, in: game)
        try pairJob.recordEpisode(EpisodeCheck(episode: pair), at: 0, in: game)
        for var job in [puzzleJob, mixedJob, pairJob] {
            #expect(exercise.eligibleForStudy(in: [game], analyses: [game.id: job]))
            job.add(EndingReview(rules: EndingReview.version, catalog: EndgameTables.catalog, reviewed: now, checked: now,
                                 before: .loss, best: nil, played: nil), at: 0)
            #expect(!exercise.eligibleForStudy(in: [game], analyses: [game.id: job]))
        }
    }

    @Test func previousPlayedChildAlreadyUsesThePunishingSidesPerspective() throws {
        let game = try item(.white, moves: "1.Kb4 Ka7 1-0", fen: "1k6/8/8/K7/4P3/8/8/8 w - - 0 1")
        let reply = Exercise.punish(game.id, 0)
        for outcome in [EndgameOutcome.loss, .win, .draw] {
            var job = GameAnalysis(game)
            let source = assessment(best: "a5b4", played: "a5b4", score: 1000)
            try job.record(.init(assessment: source, engine: "Fixture", checked: now), at: 0, in: game)
            job.add(EndingReview(rules: EndingReview.version, catalog: EndgameTables.catalog, reviewed: now, checked: now,
                                 before: .win, best: nil, played: outcome), at: 0)
            #expect(job.reportMove(at: 1) == nil)
            #expect(reply.eligibleForStudy(in: [game], analyses: [game.id: job]) == (outcome != .loss))
            let answer = assessment(best: "b8a7", played: "b8a7", score: 1000)
            try job.recordReply(.init(assessment: answer, engine: "Fixture", checked: now), at: 1, in: game)
            job.add(EndingReview(rules: EndingReview.version, catalog: EndgameTables.catalog, reviewed: now, checked: now,
                                 before: .loss, best: nil, played: nil), at: 1)
            #expect(!reply.eligibleForStudy(in: [game], analyses: [game.id: job]))
        }
    }

    @Test func punishmentUsesItsOwnRootAndPersonalProofRemainsReadable() throws {
        let game = try item(.white)
        var job = GameAnalysis(game)
        var original = assessment(best: "b1c3", played: "g1f3", score: 0)
        original.material = MaterialReview([], .clear, "Fixture")
        try job.record(.init(assessment: original, engine: "Fixture", checked: now), at: 2, in: game)
        func line(_ best: String, _ other: String) -> EpisodeLine {
            EpisodeLine(moves: [best], earlier: [best], proof: .unique([.engine(gap: 350, runner: [other])]))
        }
        let pair = MistakeEpisode(id: UUID(), gameID: game.id, ply: 2, prevention: line("b1c3", "g1f3"),
                                  punishment: line("g8f6", "b8c6"), effect: .missed, consequence: "Fixture",
                                  exact: false, checked: now, engine: "Fixture", sourceDate: now)
        try job.recordEpisode(EpisodeCheck(episode: pair), at: 2, in: game)
        try job.recordPuzzle(pair.prevention.proof, at: 2, in: game)
        let jobs = [game.id: job]
        #expect(PairDeck(games: [game], analyses: jobs, practice: Practice(), now: now).items == [pair.punish])
        #expect(PairDeck(games: [game], analyses: jobs, practice: Practice(), mode: .attackFirst, now: now).items.isEmpty)
        #expect(PersonalPuzzles(games: [game], analyses: jobs, practice: Practice(), now: now).items.isEmpty)
        #expect(PersonalPuzzles.solution(for: pair.prevent, games: [game], analyses: jobs) != nil)
        let reply = assessment(best: "b8c6", played: "b8c6", score: 0)
        try job.recordReply(.init(assessment: reply, engine: "Fixture", checked: now), at: 3, in: game)
        #expect(PairDeck(games: [game], analyses: [game.id: job], practice: Practice(), now: now).items.isEmpty)
    }
}
