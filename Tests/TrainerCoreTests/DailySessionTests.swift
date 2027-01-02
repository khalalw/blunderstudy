import Foundation
import Testing
@testable import TrainerCore

func confirmedPracticeAnalysis(_ item: LibraryGame, at ply: Int = 2) throws -> GameAnalysis {
    let move = item.game.moves[ply].uci
    let review = GameReportTests().move(played: move, best: move, before: 1100, after: 1100)
    var job = GameAnalysis(item)
    try job.record(review, at: ply, in: item)
    return job
}

func confirmedPracticeAnalyses(_ games: [LibraryGame]) throws -> [String: GameAnalysis] {
    try Dictionary(uniqueKeysWithValues: games.map { ($0.id, try confirmedPracticeAnalysis($0)) })
}

@MainActor
struct DailySessionTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("practice.sqlite") }
    private var references: ReferencePuzzleStore { ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles")) }

    private func plan(_ library: Library, minutes: Int = 10, unlimited: Bool = false,
                      samples: Bool = false) async throws -> TodayPlan {
        try #require(await library.todayPlan(minutes: minutes, unlimited: unlimited, samples: samples,
                                             linked: [], range: 1000...1600, store: references))
    }

    private func next(_ library: Library) async throws -> DailySession {
        let session = try #require(library.practice.daily)
        try #require(try await library.nextToday(session, linked: [], range: 1000...1600, store: references))
        return try #require(library.practice.daily)
    }

    private func submit(_ library: Library) throws {
        let current = try #require(library.practice.active?.current)
        let decision = try #require(Decision(current, library: library.gamesByID))
        try #require(library.edit { _ = $0.submit(decision.example, library: library.gamesByID, analyses: library.analyses) })
    }

    @Test func malformedElapsedTimeIsRejectedBeforeBuildingARange() {
        var practice = Practice()
        practice.daily = DailySession(minutes: 10, count: 2, samples: false, seed: 3)
        #expect(practice.validDaily)
        for invalid in [-1.0, .nan, .infinity, Double(Int.max)] {
            practice.daily?.elapsed = invalid
            #expect(!practice.validDaily)
        }
    }

    @Test func earlyMixedSessionDecodesWithoutClockOrReferenceOrigins() throws {
        var session = DailySession(minutes: 5, count: 2, samples: false, seed: 8)
        session.playableSeconds = 27
        session.used = [DailyUse(sources: ["synthetic"])]
        var document = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any])
        #expect(document.removeValue(forKey: "playableSeconds") != nil)
        document["used"] = [[:]] as [[String: Any]]
        let restored = try JSONDecoder().decode(DailySession.self, from: JSONSerialization.data(withJSONObject: document))
        #expect(restored.playableSeconds == 0 && restored.id == session.id)
        #expect(restored.used.count == 1 && restored.used.first?.sources == nil)
    }

    @Test(arguments: [false, true])
    func olderSavedSessionOffersAnUndatedReviewOnce(ungraded: Bool) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let now = Date.now.addingTimeInterval(-60)
        let card = Exercise.sample("sample-01")
        let board = try #require(Decision(card, library: []))
        let use = DailyUse(board: board.position.practiceKey)
        var old = DailySession(minutes: 0, count: 2, samples: false, seed: 1)
        old.used = [use]
        old.results = [DailyResult(kind: .sample, due: false, reason: "", seconds: 10, completed: true)]
        try #require(library.edit {
            $0.scheduleReview(card, days: 1, now: now.addingTimeInterval(-86400))
            $0.daily = old
        })
        let turn = try await next(library)
        try #require(turn.isScheduledReview && library.practice.active?.current == card)
        try #require(library.edit {
            // Simulate resuming a current position saved before selection times were recorded.
            $0.daily?.slot?.use.selectedAt = nil
            if ungraded { _ = $0.submit(board.example, library: [], now: now) }
        })
        try #require(library.advanceToday(turn, seconds: 5, completed: ungraded, now: now))
        let another = try await next(library)
        #expect(!another.isScheduledReview && library.practice.active?.current != card)
        #expect(library.practice.due(at: now) == [card])
    }

    @Test func budgetAppliesOnlyAtTurnBoundariesAndResumeUsesTheSameAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = Library()
        await first.open(file: file)
        let preview = try await plan(first, minutes: 1)
        #expect(!preview.personal && first.practice.daily == nil)
        try #require(await first.beginToday(preview))
        let session = try #require(first.practice.daily)
        #expect(!first.advanceToday(session, seconds: 2))
        #expect(!first.checkpointToday(session, seconds: -.infinity))
        try #require(first.checkpointToday(session, seconds: 32, playableSeconds: 25))
        try #require(first.checkpointToday(session, seconds: 33, playableSeconds: 30))
        #expect(first.practice.active?.current != nil && first.practice.daily?.finished == false)
        try submit(first)
        let attempt = try #require(first.practice.answer)
        let second = Library()
        await second.open(file: file)
        #expect(second.problem == nil && second.practice.daily?.current == session.current)
        #expect(second.practice.answer?.id == attempt.id && second.practice.daily?.elapsed == 65)
        #expect(second.practice.daily?.playableSeconds == 55)
        #expect(second.advanceToday(session, seconds: 4))
        #expect(!second.advanceToday(session, seconds: 4))
        #expect(!second.checkpointToday(session, seconds: 1))
        let summary = try #require(second.practice.daily)
        #expect(summary.finished && summary.completed == 1 && summary.elapsed == 69)
        #expect(summary.playableSeconds == 0)
        #expect(summary.results.first?.seconds == 69 && summary.results.first?.kind == .sample)
        #expect(second.practice.active == nil && second.practice.attempts.count == 1)
        #expect(second.endToday(summary) && second.practice.daily == nil)
        #expect(!second.endToday(summary))
    }

    @Test(arguments: [false, true])
    func dueThenDifferentGamesAndManualLaunchCannotReplaceABoundary(prepared: Bool) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        let games = try [fixture.spanish, "1.d4 d5 2.c4 1-0", "1.c4 e5 2.Nc3 1-0"].map {
            LibraryGame(game: try fixture.fixture($0).game, side: .white, imported: .distantPast)
        }
        library.games = games
        library.analyses = try confirmedPracticeAnalyses(Array(games.dropFirst()))
        library.analyses[games[0].id] = try fixture.prepared(games[0])
        let due = Exercise.game(games[0].id, 4)
        try #require(library.edit { $0.scheduleReview(due, days: 1, now: .distantPast) })
        let preview = try await plan(library)
        #expect(preview.due == 1 && preview.count == 3)
        try #require(await library.beginToday(preview))
        let first = try #require(library.practice.daily)
        #expect(library.practice.active?.current == due && library.practice.active?.mixed != nil)
        try submit(library)
        let lookahead = prepared ? DailyLookahead() : nil
        let before = library.practice
        lookahead?.prepare(library)
        #expect(library.practice == before)
        try #require(library.advanceToday(first, seconds: 52, lookahead: lookahead))
        #expect(library.practice.answer == nil && library.practice.daily?.completed == 1)
        #expect(!library.edit { $0.start(items: [.sample(Sample.all[0].id)], minutes: 5) })
        try #require(library.startLab(try LabTests().sample()))
        let paused = try #require(library.lab.current)
        let boundary = try #require(library.practice.daily)
        try #require(try await library.nextToday(boundary, linked: [], range: 1000...1600,
                                                  store: references, lookahead: lookahead))
        let second = try #require(library.practice.daily)
        #expect(second.current != first.current && second.results.first?.kind == .practical)
        #expect(library.practice.active?.current?.gameID != games[0].id)
        #expect(!library.advanceToday(first, seconds: 8, completed: false))
        try #require(library.advanceToday(second, seconds: 3, completed: false, finish: true))
        #expect(library.practice.daily?.completed == 1 && library.practice.attempts.count == 1)
        #expect(library.practice.daily?.elapsed == 55 && library.practice.daily?.finished == true)
        #expect(library.lab.current == paused)
    }

    @Test(arguments: ["ready", "cancelled", "changed", "due", "finished"])
    func todayUsesOnlyCurrentDecksAtTheNextBoundary(_ scenario: String) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        library.games = try ["1.e4 e5 2.Nf3 1-0", "1.d4 d5 2.c4 1-0", "1.c4 e5 2.Nc3 1-0"].map {
            LibraryGame(game: try fixture.fixture($0).game, side: .white, imported: .distantPast)
        }
        library.analyses = try confirmedPracticeAnalyses(library.games)
        let preview = try await plan(library)
        try #require(await library.beginToday(preview))
        let first = try #require(library.practice.daily)
        try submit(library)
        let now = Date.now
        let card = try #require(library.practice.answer?.exercise)
        library.edit { $0.reservations = [card: now.addingTimeInterval(10)] }
        let lookahead = DailyLookahead()
        let before = library.practice
        lookahead.prepare(library, now: now)
        #expect(library.practice == before)
        if scenario == "cancelled" { lookahead.cancel() }
        if scenario == "changed" { try #require(library.checkpointToday(first, seconds: 1)) }
        let elapsed = scenario == "finished" ? 601.0 : 5
        try #require(library.advanceToday(first, seconds: elapsed, lookahead: lookahead))
        let after = now.addingTimeInterval(scenario == "due" ? 15 : 5)
        let decks = await lookahead.take(library, now: after)
        #expect((decks != nil) == (scenario == "ready"))
        #expect(await lookahead.take(library, now: after) == nil)
        #expect(library.practice.daily?.finished == (scenario == "finished"))
        #expect(library.practice.daily?.completed == 1 && library.practice.attempts.count == 1)
    }

    @Test(arguments: [false, true])
    func newlyDueReviewsFollowOlderCardsBeforeFreshWork(unlimited: Bool) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        let games = try ["1.e4 e5 2.Nf3 1-0", "1.d4 d5 2.c4 1-0", "1.c4 e5 2.Nc3 1-0",
                         "1.Nf3 d5 2.d4 1-0", "1.g3 e5 2.Bg2 1-0"].map {
            LibraryGame(game: try fixture.fixture($0).game, side: .white, imported: .distantPast)
        }
        library.games = games
        library.analyses = try confirmedPracticeAnalyses(games)
        let cards = games.map { Exercise.game($0.id, 2) }
        let start = fixture.now
        let dates = [-120.0, -60, 10, 25].map { start.addingTimeInterval($0) }
        try #require(library.edit { practice in
            for (card, due) in zip(cards, dates) {
                practice.scheduleReview(card, days: 1, now: due.addingTimeInterval(-86400))
            }
        })
        let store = references
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: unlimited, samples: false,
                                                       linked: [], range: 1000...1600,
                                                       store: store, now: start))
        let preview = try #require(plan.daily)
        #expect(plan.due == 2 && preview.first.exercise == cards[0])
        try #require(await library.beginMixedToday(plan, preview: preview, now: start))

        // Both later cards mature while the first decision is still on screen.
        let first = try #require(library.practice.daily)
        let later = start.addingTimeInterval(30)
        let replaced = try await library.nextToday(first, linked: [], range: 1000...1600,
                                                   store: store, now: later)
        #expect(!replaced && library.practice.daily?.current == first.current)
        #expect(library.practice.active?.current == cards[0])

        // Skipping the oldest and leaving the second ungraded keeps both due.
        // Neither should block the remaining queue or repeat in this session.
        for index in cards.indices {
            let session = try #require(library.practice.daily)
            try #require(library.practice.active?.current == cards[index] && session.slot?.due == (index < dates.count))
            if index == cards.count - 1 { break }
            let now = later.addingTimeInterval(Double(index) * 10)
            if index == 1 {
                let decision = try #require(Decision(cards[index], library: games))
                try #require(library.edit { _ = $0.submit(decision.example, library: games, now: now) })
                #expect(library.practice.answer?.assessment == nil)
            }
            try #require(library.advanceToday(session, seconds: index == 0 ? 30 : 10, completed: index == 1, now: now))
            let boundary = try #require(library.practice.daily)
            try #require(try await library.nextToday(boundary, linked: [],
                                                    range: 1000...1600, store: store, now: now))
        }
        #expect(library.practice.attempts.map(\.exercise) == [cards[1]])
        #expect(cards.prefix(4).compactMap { library.practice.dueDate($0) } == dates)
    }

    @Test(arguments: [false, true])
    func aReviewMaturingDuringSampleFallbackOnlyEntersAutomatic(samples: Bool) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        let game = try fixture.fixture("1.e4 e5 2.Nf3 1-0").game
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.games = [item]
        library.analyses = try confirmedPracticeAnalyses([item])
        let card = Exercise.game(item.id, 2)
        let due = fixture.now.addingTimeInterval(30)
        try #require(library.edit { $0.scheduleReview(card, days: 1, now: due.addingTimeInterval(-86400)) })
        let store = references
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: samples,
                                                       linked: [], range: 1000...1600,
                                                       store: store, now: fixture.now))
        let preview = try #require(plan.daily)
        #expect(plan.due == 0 && preview.first.slot.kind == .sample)
        try #require(await library.beginMixedToday(plan, preview: preview, now: fixture.now))
        let first = try #require(library.practice.daily)
        try #require(library.advanceToday(first, seconds: 30, completed: false, now: due))
        let boundary = try #require(library.practice.daily)
        try #require(try await library.nextToday(boundary, linked: [],
                                                range: 1000...1600, store: store, now: due))
        let current = try #require(library.practice.active?.current)
        if samples {
            #expect(current.gameID == nil && library.practice.daily?.slot?.kind == .sample)
        } else {
            #expect(current == card && library.practice.daily?.slot?.due == true)
        }
        #expect(library.practice.dueDate(card) == due && library.practice.attempts.isEmpty)
    }

    @Test func automaticServesAScheduledSampleBeforeFreshGameWork() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        let game = try fixture.fixture("1.d4 d5 2.c4 1-0").game
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.games = [item]
        library.analyses = try confirmedPracticeAnalyses([item])
        let sample = Exercise.sample(Sample.all[0].id)
        try #require(library.edit { $0.scheduleReview(sample, days: 1, now: fixture.now.addingTimeInterval(-86400)) })
        let store = references
        let badge = await library.practice.dueReviews(games: library.games, analyses: library.analyses, linked: [],
                                                      store: store, now: fixture.now)
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: false,
                                                       linked: [], range: 1000...1600,
                                                       store: store, now: fixture.now))
        let preview = try #require(plan.daily)
        #expect(badge.decisions == [sample] && plan.due == badge.count)
        #expect(preview.first.exercise == sample && preview.first.slot.kind == .sample)
        try #require(await library.beginMixedToday(plan, preview: preview, now: fixture.now))
        let first = try #require(library.practice.daily)
        #expect(library.practice.active?.current == sample && first.slot?.due == true)
        let later = fixture.now.addingTimeInterval(20)
        try #require(library.advanceToday(first, seconds: 20, completed: false, now: later))
        let boundary = try #require(library.practice.daily)
        try #require(try await library.nextToday(boundary, linked: [],
                                                range: 1000...1600, store: store, now: later))
        #expect(library.practice.active?.current == .game(item.id, 2) && library.practice.daily?.slot?.due == false)
    }

    @Test func unlimitedKeepsPracticalProofForSecondDueDecisionFromOneGame() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        let item = try fixture.fixture("1.e4 e5 2.Nf3 Nc6 3.a3 a6 4.Bb5 1-0")
        var job = try fixture.prepared(item)
        let second = try fixture.prepared(item, at: 6)
        try job.record(#require(second.results[6]), at: 6, in: item)
        try job.recordMixed(#require(second.mixed?[6]), at: 6, in: item)
        library.games = [item]
        library.analyses = [item.id: job]
        try #require(library.edit {
            $0.scheduleReview(.game(item.id, 4), days: 1, now: fixture.now.addingTimeInterval(-86500))
            $0.scheduleReview(.game(item.id, 6), days: 1, now: fixture.now.addingTimeInterval(-86400))
        })
        let store = references
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: true, samples: false,
                                                       linked: [], range: 1000...1600,
                                                       store: store, now: fixture.now))
        try #require(await library.beginMixedToday(plan, preview: #require(plan.daily), now: fixture.now))
        let first = try #require(library.practice.daily)
        #expect(library.practice.active?.current == .game(item.id, 4))
        try #require(library.advanceToday(first, seconds: 10, completed: false, now: fixture.now))
        let boundary = try #require(library.practice.daily)
        try #require(try await library.nextToday(boundary, linked: [], range: 1000...1600,
                                                store: store, now: fixture.now))
        #expect(library.practice.active?.current == .game(item.id, 6))
        #expect(library.practice.daily?.slot?.kind == .practical && library.practice.active?.mixed != nil)
    }

    @Test func ordinaryEndgameDecisionStaysDueWithoutLabPlay() async throws {
        let pgn = """
        [SetUp "1"]
        [FEN "6k1/5ppp/8/8/8/8/5PPP/4R1K1 w - - 0 1"]

        1.Re2 Kf8 2.Re1 1-0
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 2)
        try #require(game.positions[2].labEnding)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item], analyze: false)
        library.checkpoint([try confirmedPracticeAnalysis(item)])
        try #require(library.edit { $0.scheduleReview(exercise, days: 1, now: .distantPast) })
        let preview = try await plan(library)
        #expect(preview.daily?.first.exercise == exercise && preview.daily?.first.slot.due == true)
        let line = try LabLine(start: game.positions[0], moves: Array(game.moves.prefix(2)))
        let sameBoard = LabExercise(source: .study("Same position"), line: line, goal: .draw, evidence: "Fixture")
        try #require(library.startLab(sameBoard))
        let held = try await plan(library)
        #expect(held.due == 0 && library.practice.dueDate(exercise) != nil)
        let token = try #require(library.lab.current?.token)
        try #require(library.leaveLab(token, end: true))
        try #require(await library.beginToday(preview))
        #expect(library.practice.active?.current == exercise && library.lab.current == nil)
        #expect(!library.startLab(sameBoard))
    }

    @Test(arguments: [false, true])
    func dailyAndPendingLabSurviveRestartAndCloseIndependently(labFirst: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library()
        await library.open(file: file)
        let seed = try LabTests().sample()
        let move = try #require(seed.line.board.parse("c8=R"))
        func pauseEnding() throws {
            try #require(library.startLab(seed))
            let token = try #require(library.lab.current?.token)
            try #require(library.playLab(move, token: token))
            let pending = try #require(library.lab.current)
            try #require(library.leaveLab(pending.token, end: false, seconds: 13))
        }
        // Keep the first daily turn distinct from the promotion ending in either launch order.
        try #require(library.edit { $0.scheduleReview(.sample("sample-01"), days: 1, now: .distantPast) })
        if labFirst { try pauseEnding() }
        let preview = try await plan(library, samples: true)
        try #require(await library.beginToday(preview))
        let daily = try #require(library.practice.daily)
        try #require(library.checkpointToday(daily, seconds: 9))
        if !labFirst { try pauseEnding() }
        let saved = try #require(library.lab.current)
        #expect(saved.pending == move.uci && saved.seconds == 13)
        #expect(!library.practice.dailyOwnsLab)

        let resumed = Library()
        await resumed.open(file: file)
        try #require(resumed.problem == nil && resumed.practice.daily == library.practice.daily)
        try #require(resumed.lab.current == saved)
        if !labFirst {
            try #require(resumed.leaveLab(saved.token, end: true))
            #expect(resumed.practice.daily == library.practice.daily)
        }
        try submit(resumed)
        try #require(resumed.advanceToday(daily, seconds: 6, finish: true))
        let summary = try #require(resumed.practice.daily)
        #expect(summary.elapsed == 15 && summary.completed == 1)
        try #require(resumed.endToday(summary))
        if labFirst {
            #expect(resumed.lab.current == saved)
            try #require(resumed.leaveLab(saved.token, end: true))
        }
        #expect(resumed.practice.daily == nil && resumed.lab.current == nil)
        #expect(resumed.lab.history.last?.seconds == 13 && resumed.practice.attempts.count == 1)
    }

    @Test func labConfidenceNeverBlocksOrEndsAnIndependentDailyTurn() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let seed = try LabTests().sample()
        try #require(library.startLab(seed))
        let run = try #require(library.lab.current)
        library.displayLab(run, rate: 100)
        try #require(library.playLab(try #require(seed.line.board.parse("c8=R")), token: run.token))
        let pending = try #require(library.practice.labConfidencePrompt)
        let preview = try await plan(library, samples: true)
        try #require(await library.beginToday(preview))
        let daily = try #require(library.practice.daily)
        try submit(library)
        try #require(library.advanceToday(daily, seconds: 10))
        let second = try await next(library)
        #expect(second.current != nil && second.completed == 1)
        try #require(library.endFailedConfidence(pending.id))
        #expect(library.lab.current == nil && library.practice.daily == second)
    }

    @Test func legacyDailyLabOwnsItsRunAndInterruptedCheckCannotGrade() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let board = try Position(fen: "4k3/pp6/8/8/4P3/8/P6P/4K3 w - - 0 1")
        let seed = LabExercise(source: .study("Local"), line: try LabLine(start: board), goal: .draw,
                               evidence: "Fixture", savedByPlayer: true)
        try #require(library.edit { $0.editLab { $0.insert(seed) } })
        try #require(library.startLab(seed))
        let run = try #require(library.lab.current)
        var session = DailySession(minutes: 10, count: 1, samples: false, seed: 0)
        session.slot = DailySlot(kind: .ending, due: false, reason: "Legacy endgame")
        session.current = .ending(run.id)
        try #require(library.edit { $0.daily = session })
        #expect(library.practice.dailyOwnsLab && library.practice.active == nil)
        #expect(library.labBlocksOtherPractice && !library.labBlocksBackgroundWork)
        #expect(library.standaloneLab == nil && !library.hasPausedLab)
        library.labOnScreen = true
        #expect(!library.startLab(seed))
        #expect(!library.leaveLab(run.token, end: true))
        try #require(library.checkpointToday(session, seconds: 30))
        try #require(library.playLab(try #require(board.parse("e5")), token: run.token))
        #expect(!library.advanceToday(session, seconds: 5))
        #expect(!library.advanceToday(session, seconds: 5, completed: false, finish: true))
        #expect(library.advanceToday(session, seconds: 5, completed: false, finish: true, abandonPendingLab: true))
        #expect(library.lab.current == nil && library.lab.history.last?.seconds == 35)
        #expect(!library.labOnScreen && !library.labBlocksOtherPractice)
        #expect(library.lab.history.last?.incomplete == true && library.lab.cards.isEmpty)
        #expect(library.practice.daily?.completed == 0 && library.practice.daily?.finished == true)
    }

    @Test func schema17BackupPreservesAnOlderActiveSet() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = Library()
        await first.open(file: file)
        let item = Exercise.sample(Sample.all[0].id)
        #expect(first.edit { $0.start(items: [item], minutes: 10) })
        try Connection.transaction(path: file.path) { try $0.run("PRAGMA user_version = 17") }
        for _ in 0..<2 {
            let restored = Library()
            await restored.open(file: file)
            #expect(restored.practice.active?.current == item && restored.practice.daily == nil && !restored.temporary)
            #expect(await restored.todayPlan(minutes: 5, unlimited: false, samples: true, linked: [],
                                              range: 1000...1600, store: references) == nil)
        }
        let copies = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-v18-") }
        try #require(copies.count == 1)
        try Connection.transaction(path: copies[0].path) { (db: Connection) throws -> Void in
            #expect(try db.number("PRAGMA user_version") == 17)
        }
    }
}

extension DailySessionTests {
    @Test func unlimitedStartsWithAStillDueUngradedReviewFromAnEarlierSession() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        let games = try ["1.e4 e5 2.Nf3 1-0", "1.d4 d5 2.c4 1-0"].map {
            LibraryGame(game: try fixture.fixture($0).game, side: .white, imported: .distantPast)
        }
        library.games = games
        let card = Exercise.game(games[0].id, 2)
        let decision = try #require(Decision(card, library: games))
        let now = fixture.now
        try #require(library.edit {
            $0.scheduleReview(card, days: 1, now: now.addingTimeInterval(-86_500))
            $0.start(items: [card], minutes: 0, games: games, now: now)
            _ = $0.submit(decision.example, library: games, now: now)
            $0.finish()
        })
        let attempts = library.practice.attempts
        try #require(attempts.count == 1 && attempts[0].assessment == nil)
        library.analyses = try confirmedPracticeAnalyses(games)
        let store = references
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: true, samples: false,
                                                       linked: [], range: 1000...1600,
                                                       store: store, now: now))
        let preview = try #require(plan.daily)
        #expect(preview.first.exercise == card && preview.first.slot.due)
        try #require(await library.beginMixedToday(plan, preview: preview, now: now))
        let first = try #require(library.practice.daily)
        try #require(library.advanceToday(first, seconds: 5, completed: false, now: now))
        let boundary = try #require(library.practice.daily)
        try #require(try await library.nextToday(boundary, linked: [], range: 1000...1600,
                                                store: store, now: now))
        #expect(library.practice.active?.current == .game(games[1].id, 2))
        #expect(library.practice.attempts == attempts && library.practice.due(at: now) == [card])
    }

    @Test func unlimitedRequiresAnAnswerEvenWhenRepeatingAnEarlierAttempt() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let item = try MixedDecisionTests().fixture("1.e4 e5 2.Nf3 1-0")
        library.confirmImport([item])
        let card = Exercise.game(item.id, 2)
        try #require(library.edit {
            $0.start(items: [card], minutes: 0)
            _ = $0.submit(item.game.moves[2], library: [item])
            $0.finish()
        })
        let attempts = library.practice.attempts
        let waiting = try await plan(library, unlimited: true)
        #expect(waiting.daily?.first.slot.kind == .sample)

        library.checkpoint([try confirmedPracticeAnalysis(item)])
        let replay = try await plan(library, unlimited: true)
        #expect(replay.daily?.first.exercise == card && replay.daily?.first.slot.replay == true)
        try #require(await library.beginToday(replay))
        try #require(library.edit {
            $0.requestHint(for: card, expectedPly: 0, library: [item], analyses: library.analyses)
        })
        #expect(library.practice.answer?.hint == item.game.moves[2].uci)
        #expect(library.practice.attempts == attempts && library.practice.dueDate(card) == nil)
    }

    @Test func unlimitedRotatesUnscoredRepeatsAndNeverOpensFutureReviews() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let available = Sample.all.prefix(3).map { Exercise.sample($0.id) }
        let future = Sample.all.dropFirst(3).map { Exercise.sample($0.id) }
        try #require(library.edit { practice in
            for exercise in future { practice.scheduleReview(exercise, days: 5) }
        })
        let preview = try await plan(library, unlimited: true, samples: true)
        #expect(preview.count == 3 && preview.unlimited)
        try #require(await library.beginToday(preview))
        var seen = [Exercise]()
        for index in 0..<9 {
            let session = try #require(library.practice.daily)
            let set = try #require(library.practice.active)
            let item = try #require(set.current)
            #expect(set.unscored == (index >= 3))
            #expect(available.contains(item))
            if index >= 3 { #expect(item != seen.last) }
            seen.append(item)
            try submit(library)
            try #require(library.advanceToday(session, seconds: 100))
            _ = try await next(library)
        }
        #expect(Set(seen.prefix(3)) == Set(available))
        #expect(Set(seen.suffix(3)) == Set(available))
        #expect(library.practice.attempts.count == 3 && library.practice.daily?.finished == false)
        #expect(library.practice.dailyCosts?[.sample]?.count == 3)
        #expect(Set(library.practice.schedule.keys) == Set(future))
    }

    @Test func sampleFallbackAndMixedPlanRespectCancellationAndDeletion() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        let item = LibraryGame(game: try fixture.fixture(fixture.spanish).game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        library.checkpoint([try confirmedPracticeAnalysis(item)])
        let preview = try await plan(library)
        try #require(await library.beginToday(preview))
        let current = try #require(library.practice.daily)
        let deletion = library.deletion(of: item)
        #expect(deletion.replansToday && !deletion.endsSet)
        library.remove(deletion)
        #expect(library.practice.active == nil && library.practice.daily?.current == nil)
        #expect(!library.checkpointToday(current, seconds: 10))
        let boundary = try #require(library.practice.daily)
        let revision = library.changeNumber
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await library.nextToday(boundary, linked: [], range: 1000...1600, store: self.references)
        }
        do {
            try await task.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {}
        #expect(library.changeNumber == revision && library.busy == nil)
    }

    @Test func pendingConfidencePreservesTheMoveWhenFinishingIsRequested() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let preview = try await plan(library, samples: true)
        try #require(await library.beginToday(preview))
        let session = try #require(library.practice.daily)
        let current = try #require(library.practice.active?.current)
        library.displayExercise(current, rate: 100)
        try submit(library)
        let prompt = try #require(library.practice.confidencePrompt)
        #expect(!library.advanceToday(session, seconds: 20, completed: false, finish: true))
        #expect(library.practice.confidencePrompt?.id == prompt.id && library.practice.daily?.current == session.current)

        // Only the confirmed recovery action for this particular prompt can close it.
        #expect(!library.endFailedConfidence(UUID()))
        #expect(library.endFailedConfidence(prompt.id))
        #expect(library.practice.daily?.finished == true && library.practice.daily?.completed == 0)
        #expect(library.practice.measurements?.records.last?.invitation?.state == .abandoned)
        #expect(library.practice.attempts.isEmpty && !library.endFailedConfidence(prompt.id))
    }

    @Test func measuredCostsStaySeparateAndDueReviewsPrecedeFocus() throws {
        var practice = Practice()
        practice.dailyCosts = [.decision: [60, 80, 70], .reference: [20, 25], .ending: [180, 220, 300]]
        #expect(practice.dailyPace(.decision) == 70)
        #expect(practice.dailyPace(.reference) == 120)
        #expect(practice.dailyPace(.ending) == 220)
        let session = DailySession(minutes: 7, count: 4, samples: false, seed: 9)
        let resources = DailyResources(linked: [], range: 1000...1600, store: references)
        let planner = DailyPlanner(practice: practice, games: [], analyses: [:], resources: resources, now: .now, session: session)
        func choice(_ kind: DailyKind, due: Date? = nil, focus: DecisionContext? = nil) -> DailyChoice {
            let slot = DailySlot(kind: kind, due: due != nil, reason: "", use: DailyUse(focus: focus))
            return DailyChoice(slot: slot, due: due, seconds: practice.dailyPace(kind))
        }
        let oldest = choice(.practical, due: .distantPast)
        let later = choice(.puzzle, due: Date(timeIntervalSince1970: 1))
        let fresh = [choice(.decision), choice(.decision, focus: .skill(.check)), choice(.reference)]
        var random = DailyRandom(state: session.seed)
        let mix = planner.select(fresh + [later, oldest], using: &random)
        #expect(mix.map(\.slot.kind) == [.practical, .puzzle, .decision, .reference])
        #expect(mix.dropFirst(2).first?.slot.use.focus == .skill(.check))
        #expect(planner.select(fresh, using: &random).first?.slot.use.focus == .skill(.check))
    }
}

#if os(macOS)
extension DailySessionTests {
    @Test(arguments: [true, false]) func missingReferenceRedrawsWithoutCountingAnAttempt(due: Bool) async throws {
        let fixture = UnfamiliarTests()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: fixture.folder)
        }
        _ = try await fixture.prepareQueenSacrifice(references)
        let library = Library()
        library.useTemporaryLibrary()
        var session = DailySession(minutes: 10, count: 5, samples: false, seed: 42)
        session.slot = DailySlot(kind: .reference, due: due, reason: "Old selection",
                                 skill: due ? nil : .pin, referenceKey: due ? "removed" : nil)
        try #require(library.edit { $0.daily = session })
        let boundary = try await next(library)
        #expect(boundary.current == nil && boundary.slot == nil && boundary.nextID != session.nextID)
        #expect(!boundary.referencesUnavailable && boundary.results.isEmpty)
        let dealt = try await next(library)
        #expect(dealt.current == .reference(boundary.nextID) && dealt.slot?.skill == .mate)
        #expect(dealt.reason != "Old selection" && dealt.used.isEmpty && library.practice.attempts.isEmpty)
    }

    @Test func reservationCrashResumesExactlyOneReferenceAfterAPersonalReview() async throws {
        let fixture = UnfamiliarTests()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: fixture.folder)
        }
        let store = references
        _ = try await fixture.prepareQueenSacrifice(store)
        let first = Library()
        await first.open(file: file)
        let game = try #require(PGN.parse(PracticeTests().bytes).games.first)
        let personal = LibraryGame(game: game, side: .white, imported: .distantPast)
        first.confirmImport([personal])
        first.checkpoint([try confirmedPracticeAnalysis(personal)])
        let due = Exercise.game(personal.id, 2)
        try #require(first.edit { $0.scheduleReview(due, days: 1, now: .distantPast) })
        let preview = try await plan(first)
        #expect(preview.count == 2 && preview.due == 1)
        try #require(await first.beginToday(preview))
        #expect(first.practice.active?.current == due)
        #expect(try await store.exampleSummary().available == [.mate: 1])
        let session = try #require(first.practice.daily)
        try submit(first)
        try #require(first.advanceToday(session, seconds: 60))
        let boundary = try #require(first.practice.daily)
        // Emulate a crash after reservation and before publishing the child.
        try #require(first.edit { $0.daily?.slot = DailySlot(kind: .reference, due: false, reason: "", skill: .mate) })
        let history = try ReferenceExposure(games: first.games, practice: first.practice)
        let invitation = try #require(try await store.invite(.mate, focus: nil, excluding: history, source: .all,
                                                              range: 1000...1600, turnID: boundary.nextID))
        let second = Library()
        await second.open(file: file)
        let resumed = try await next(second)
        #expect(resumed.current == .reference(invitation.id))
        #expect(!second.canPreviewLab(invitation.example.puzzle.board))
        if let line = invitation.example.solution {
            let positions = try #require(invitation.example.puzzle.board.replay(line))
            #expect(positions.allSatisfy { !second.canPreviewLab($0.position) })
        }
        #expect(try await store.exampleSummary().available.isEmpty)
        let move = try #require(invitation.example.puzzle.board.parse("e6g8"))
        #expect(try await store.playExample(invitation, at: 0, move: move) == .reply)
        let third = Library()
        await third.open(file: file)
        #expect(third.practice.daily?.current == .reference(invitation.id))
        #expect(try await store.dailyReference(invitation.id)?.cursor.ply == 2)
        #expect(try await store.playExample(invitation, at: 2, move: nil) == .missed)
        try #require(third.advanceToday(resumed, seconds: 90, finish: true))
        #expect(third.practice.daily?.completed == 2 && third.practice.daily?.elapsed == 150)
        #expect(third.practice.attempts.count == 1 && third.practice.schedule.count == 1)
        #expect(try await store.difficulty().graded == 1)
    }
}
#endif


extension DailySessionTests {
    private func puzzleLibrary(paired: Bool) throws -> (Library, LibraryGame, [String]) {
        let fixture = MixedDecisionTests()
        let game = try fixture.fixture("1.e4 e5 2.Nf3 1-0").game
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let line = ["b1c3", "b8c6", "g1f3", "g8f6", "f1c4"]
        let result = Assessment(best: line[0], bestLine: line, playedLine: ["g1f3"], verdict: "", detail: "",
            stable: true, grade: .miss, material: .init([], .clear, "Fixture"),
            witness: SearchWitness(discovery: line[0], best: line, played: ["g1f3"]))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: fixture.now), at: 2, in: item)
        try job.recordPuzzle(.unique([.engine(gap: 350, runner: ["g1f3"])]), at: 2, in: item)
        try job.recordFollowUps([.engine(gap: 420, runner: ["f1c4"])], at: 2, in: item)
        if paired {
            func role(_ move: String, _ other: String) -> EpisodeLine {
                EpisodeLine(moves: [move], earlier: [move], proof: .unique([.engine(gap: 400, runner: [other])]))
            }
            let episode = MistakeEpisode(id: UUID(), gameID: item.id, ply: 2, prevention: role("b1c3", "g1f3"),
                                         punishment: role("b8c6", "g8f6"), effect: .absent, consequence: "Fixture",
                                         exact: false, checked: fixture.now, engine: "Fixture", sourceDate: fixture.now)
            try job.recordEpisode(EpisodeCheck(episode: episode), at: 2, in: item)
        }
        let library = Library()
        library.useTemporaryLibrary()
        library.games = [item]
        library.analyses = [item.id: job]
        return (library, item, line)
    }

    @Test func aPairedProofSurvivesStandalonePuzzleOverlap() async throws {
        for due in [false, true] {
            let (library, item, _) = try puzzleLibrary(paired: true)
            if due {
                try #require(library.edit { $0.scheduleReview(.game(item.id, 2), days: 1, now: .distantPast) })
            }
            let preview = try await plan(library)
            try #require(await library.beginToday(preview))
            #expect(library.practice.active?.pair?.fromDaily == true)
            #expect(library.practice.active?.current == (due ? .game(item.id, 2) : .punish(item.id, 2)))
            #expect(library.practice.active?.puzzleSet == nil)
        }
    }

    @Test(arguments: [false, true])
    func personalPuzzleReturnsForItsNextGradeInTheSameSession(unlimited: Bool) async throws {
        let (library, item, _) = try puzzleLibrary(paired: false)
        let card = Exercise.game(item.id, 2)
        let start = MixedDecisionTests().now
        let store = references
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: unlimited, samples: false,
                                                       linked: [], range: 1000...1600, store: store, now: start))
        try #require(await library.beginMixedToday(plan, preview: #require(plan.daily), now: start))
        let first = try #require(library.practice.daily)
        try #require(library.practice.active?.current == card && !first.isScheduledReview)
        func hint(at date: Date) throws {
            try #require(library.edit {
                $0.requestHint(for: card, expectedPly: 0, library: library.games, analyses: library.analyses, now: date)
            })
        }
        try hint(at: start)
        let due = try #require(library.practice.dueDate(card))
        let lookahead = DailyLookahead()
        lookahead.prepare(library, now: start)
        // Feedback can stay open overnight. Next must draw the scheduled puzzle, not a replay.
        func count() async -> Int {
            await library.practice.dueReviews(games: library.games, analyses: library.analyses,
                                              linked: [], store: store, now: due).count
        }
        #expect(await count() == 1 && library.practice.daily?.current == first.current)
        try #require(library.advanceToday(first, seconds: 15, now: due, lookahead: lookahead))
        let boundary = try #require(library.practice.daily)
        try #require(try await library.nextToday(boundary, linked: [], range: 1000...1600,
                                                store: store, now: due, lookahead: lookahead))
        let review = try #require(library.practice.daily)
        try #require(review.id == first.id && review.isScheduledReview && review.slot?.kind == .puzzle)
        #expect(library.practice.active?.current == card && library.practice.active?.unscored == false)
        #expect(await count() == 1)
        try hint(at: due)
        #expect(await count() == 0)
        #expect(library.practice.schedule[card]?.card?.reps == 2)
    }

    @Test func puzzlePlyResetsOnlyDecisionClockAndAPendingMoveCannotDisappear() async throws {
        let (library, item, line) = try puzzleLibrary(paired: false)
        let preview = try await plan(library)
        try #require(await library.beginToday(preview))
        let session = try #require(library.practice.daily)
        let exercise = Exercise.game(item.id, 2)
        let root = item.game.positions[2]
        try #require(library.practice.active?.puzzleSet != nil)
        try #require(library.checkpointToday(session, seconds: 22, playableSeconds: 18))
        let first = try #require(root.parse(line[0]))
        try #require(library.edit {
            _ = $0.playPuzzle(first, exercise: exercise, expectedPly: 0, seconds: 21, library: library.games,
                              analyses: library.analyses)
        })
        #expect(library.practice.daily?.playableSeconds == 0 && library.practice.daily?.elapsed == 22)
        #expect(library.practice.active?.run?.seconds == 21)
        try #require(library.checkpointToday(session, seconds: 10, playableSeconds: 7))
        let restored = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(library.practice))
        #expect(restored.daily?.playableSeconds == 7 && restored.active?.run?.ply == 2)
        let next = try #require(root.replay(Array(line.prefix(2)))?.last?.position)
        let other = try #require(next.parse("f1c4"))
        try #require(library.edit {
            _ = $0.playPuzzle(other, exercise: exercise, expectedPly: 2, seconds: 8, library: library.games,
                              analyses: library.analyses)
        })
        #expect(library.practice.active?.run?.pending != nil)
        #expect(!library.advanceToday(session, seconds: 0, completed: false, finish: true))
        let request = try #require(library.practice.active?.run?.requestID)
        try #require(library.edit {
            _ = $0.resolvePuzzle(request, check: nil, library: library.games, analyses: library.analyses)
        })
        #expect(library.advanceToday(session, seconds: 3, finish: true))
        #expect(library.practice.attempts.last?.puzzle?.run.seconds == 29)
        #expect(library.practice.daily?.elapsed == 35 && library.practice.daily?.playableSeconds == 0)
    }

    @Test func automaticUnlimitedFallsBackToPreviouslyAttemptedSamples() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let samples = Sample.all.map { Exercise.sample($0.id) }
        try #require(library.edit { $0.start(items: samples, minutes: 0) })
        for _ in samples {
            try submit(library)
            try #require(library.edit { $0.advance() })
        }
        try #require(library.edit { $0.finish() })
        let preview = try await plan(library, unlimited: true)
        try #require(await library.beginToday(preview))
        let session = try #require(library.practice.daily)
        let first = try #require(library.practice.active?.current)
        #expect(library.practice.active?.unscored == true)
        try submit(library)
        try #require(library.advanceToday(session, seconds: 67))
        _ = try await next(library)
        #expect(library.practice.active?.unscored == true)
        #expect(library.practice.active?.current != first && library.practice.attempts.count == samples.count)
    }

    @Test(arguments: [false, true])
    func reopeningAnUncheckedTodayDecisionProtectsSubmittedMoves(submitted: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library()
        await library.open(file: file)
        let item = try MixedDecisionTests().fixture("1.e4 e5 2.Nf3 1-0")
        let card = Exercise.game(item.id, 2)
        library.confirmImport([item], analyze: false)
        // Simulate a turn issued before Today required a verified answer.
        try #require(library.edit { practice in
            practice.scheduleReview(card, days: 1, now: .distantPast)
            practice.start(items: [card], minutes: 0)
            guard let id = practice.active?.observationID else { return }
            practice.daily = DailySession(minutes: 5, count: 1, samples: false, seed: 1)
            practice.daily?.slot = DailySlot(kind: .decision, due: true, reason: "", use: DailyUse(game: item.id))
            practice.daily?.current = .personal(id)
            if submitted { _ = practice.submit(item.game.moves[2], library: [item]) }
        })
        let restored = Library()
        await restored.open(file: file)
        #expect(restored.practice.active?.current == card)
        try #require(restored.resumePractice())
        let session = try #require(restored.practice.daily)
        #expect(restored.practice.attempts == library.practice.attempts)
        #expect(restored.practice.dueDate(card) == library.practice.dueDate(card))
        #expect(session.results.isEmpty && session.used.isEmpty)
        if submitted {
            #expect(restored.practice.active?.current == card && restored.practice.answer?.uci == "g1f3")
        } else {
            #expect(restored.practice.active == nil && session.current == nil && session.slot == nil)
            #expect(restored.practice.measurements?.records.last?.has(.closed) == true)
            let replacement = try await next(restored)
            #expect(replacement.slot?.kind == .sample && restored.practice.attempts.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func automaticWaitsForAConfirmedAnswerBeforeUsingAFreshImport(unlimited: Bool) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let fixture = MixedDecisionTests()
        let now = Date.now
        let game = try fixture.fixture(fixture.spanish).game
        let item = LibraryGame(game: game, side: .white, imported: now)
        library.confirmImport([item], analyze: true)
        var job = try #require(library.analyses[item.id])
        #expect(job.state == .queued && job.results.isEmpty)
        let store = references
        let fallback = try #require(await library.todayPlan(minutes: 10, unlimited: unlimited, samples: false,
                                                           linked: [], range: 1000...1600, store: store, now: now))
        #expect(!fallback.personal && fallback.daily?.first.slot.kind == .sample)

        let best = "b1c3"
        let review = GameReportTests().move(played: game.moves[2].uci, best: best, before: 1100, after: 1050)
        try job.record(review, at: 2, in: item)
        library.checkpoint([job])
        #expect(library.analyses[item.id]?.state == .queued)
        let preview = try #require(await library.todayPlan(minutes: 10, unlimited: unlimited, samples: false,
                                                          linked: [], range: 1000...1600, store: store,
                                                          now: now, previous: fallback))
        #expect(preview.personal && preview.expires == now.addingTimeInterval(60))
        try #require(await library.beginToday(preview))
        let exercise = Exercise.game(item.id, 2)
        #expect(library.practice.active?.current == exercise)
        #expect(library.practice.daily?.slot?.reason == "")
        try #require(library.edit {
            $0.requestHint(for: exercise, expectedPly: 0, library: library.games, analyses: library.analyses)
        })
        let solution = try #require(game.positions[2].parse(best))
        #expect(library.practice.active?.retry?.hintSquare(from: game.positions[2]) == solution.from)
        #expect(library.practice.answer?.hint == best)
        #expect(library.practice.attempts.count == 1 && library.practice.answer?.score == .miss)
    }
}


#if os(macOS)
extension DailySessionTests {
    @Test func oneStartInterleavesIndependentGradingSystemsAndSkipsSavedLab() async throws {
        let fixture = UnfamiliarTests()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: fixture.folder)
        }
        let store = references
        _ = try await fixture.prepareQueenSacrifice(store)
        let (library, puzzle, line) = try puzzleLibrary(paired: false)
        let practical = MixedDecisionTests()
        let spanish = LibraryGame(game: try practical.fixture(practical.spanish).game, side: .white, imported: .distantPast)
        let ordinary = LibraryGame(game: try practical.fixture("1.d4 d5 2.c4 1-0").game, side: .white, imported: .distantPast)
        library.games += [spanish, ordinary]
        library.analyses[spanish.id] = try practical.prepared(spanish)
        library.analyses[ordinary.id] = try confirmedPracticeAnalysis(ordinary)
        let board = try Position(fen: "6k1/5ppp/8/8/8/8/5PPP/4R1K1 w - - 0 1")
        let seed = LabExercise(source: .study("Synthetic"), line: try LabLine(start: board), goal: .win,
                               evidence: "Simulation", savedByPlayer: true)
        try #require(library.edit {
            $0.scheduleReview(.game(ordinary.id, 2), days: 1, now: .distantPast)
            $0.editLab { $0.insert(seed) }
        })
        let count = 4
        let preview = try await plan(library, minutes: 30)
        try #require(preview.count == count && preview.due == 1)
        try #require(await library.beginToday(preview))
        let first = try #require(library.practice.daily)
        var turns = Set<DailyKind>()
        for index in 0..<count {
            if library.practice.daily?.current == nil {
                _ = try await next(library)
            }
            let session = try #require(library.practice.daily)
            #expect(session.id == first.id && session.completed == index)
            let kind = try #require(session.slot?.kind)
            try #require(turns.insert(kind).inserted)
            switch kind {
            case .study: Issue.record("Unexpected study in a game-only session")
            case .decision:
                #expect(index == 0)
                try submit(library)
            case .puzzle:
                let item = Exercise.game(puzzle.id, 2)
                let root = puzzle.game.positions[2]
                let firstMove = try #require(root.parse(line[0]))
                let lastMove = try #require(root.replay(Array(line.prefix(2)))?.last?.position.parse(line[2]))
                try #require(library.edit {
                    _ = $0.playPuzzle(firstMove, exercise: item, expectedPly: 0, seconds: 10,
                                      library: library.games, analyses: library.analyses)
                    _ = $0.playPuzzle(lastMove, exercise: item, expectedPly: 2, seconds: 12,
                                      library: library.games, analyses: library.analyses)
                })
                #expect(library.practice.answer?.score == .sound)
            case .practical:
                let move = try #require(spanish.game.positions[4].parse("Bc4"))
                try #require(library.edit { _ = $0.submit(move, library: library.games, analyses: library.analyses) })
                #expect(library.practice.answer?.mixed != nil)
            case .ending:
                Issue.record("Today must never assign a full Endgame Lab run")
            case .reference:
                let invitation = try #require(try await store.dailyReference(session.nextID)?.invitation)
                #expect(try await store.playExample(invitation, at: 0, move: nil) == .missed)
            case .sample:
                Issue.record("Unexpected sample")
            }
            try #require(library.advanceToday(session, seconds: 60))
        }
        let summary = try await next(library)
        #expect(summary.finished && summary.completed == count && summary.elapsed == Double(count * 60))
        #expect(!turns.contains(.ending))
        #expect(library.practice.attempts.count == 3 && library.lab.history.isEmpty)
        #expect(try await store.difficulty().graded == 1)
    }
}
#endif
