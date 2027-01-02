import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct DailyHighlightTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("practice.sqlite") }
    private var store: ReferencePuzzleStore { ReferencePuzzleStore(file: folder.appendingPathComponent("references.sqlite")) }

    @Test func schema25BacksUpPausedPracticeAndDoesNotInferOlderAnswers() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = Library()
        await first.open(file: file)
        let plan = try #require(await first.todayPlan(minutes: 10, unlimited: false, samples: true,
                                                       linked: [], range: 1000...1600, store: store))
        try #require(await first.beginToday(plan))
        let exercise = try #require(first.practice.active?.current)
        try #require(first.edit {
            $0.daily?.results = [DailyResult(kind: .sample, due: false, reason: "Prior turn", seconds: 10, completed: true)]
            $0.requestHint(for: exercise, expectedPly: 0, library: [], analyses: [:])
        })
        let before = try #require(first.practice.answer)
        let due = try #require(first.practice.dueDate(exercise))
        let original = try Connection.transaction(path: file.path) { db in
            try db.run("PRAGMA user_version = 25")
            return try db.practiceData()
        }
        let resumed = Library()
        await resumed.open(file: file)
        let session = try #require(resumed.practice.daily)
        #expect(!session.finished && session.completed == 1)
        #expect(resumed.practice.answer == before && resumed.practice.dueDate(exercise) == due)
        let stillPlaying = await resumed.practice.dailyHighlights(games: [:], analyses: [:], store: store)
        #expect(stillPlaying.isEmpty)
        try #require(resumed.advanceToday(session, seconds: 1, finish: true))

        let reopened = Library()
        await reopened.open(file: file)
        let results = await reopened.practice.dailyHighlights(games: [:], analyses: [:], store: store)
        try #require(results.count == 1)
        #expect(results[0].id == 2 && results[0].answerID == before.id)
        #expect(results[0].outcome == .hint && results[0].played.isEmpty && results[0].due == due)
        #expect(reopened.practice.daily?.completed == 2)
        #expect(reopened.practice.attempts.count == 1)
        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Before-v26-") }
        try #require(backups.count == 1)
        try Connection.transaction(path: backups[0].path) { db in
            let version = try db.number("PRAGMA user_version")
            let saved = try db.practiceData()
            #expect(version == 25)
            #expect(saved == original)
        }
    }

    @Test func recapUsesTheOriginalGradeOnlyAfterAnAnswer() async throws {
        let fixture = GameReportTests()
        let game = try fixture.example(side: .white)
        let games = [game.id: game]
        var job = GameAnalysis(game)
        let miss = fixture.move(played: "f2f3", best: "e2e4", before: 1100, after: 800)
        let sound = fixture.move(played: "e2e4", best: "e2e4", before: 1100, after: 1100)
        try job.record(miss, at: 0, in: game)
        var practice = Practice()
        practice.daily = DailySession(minutes: 10, count: 6, samples: false, seed: 1)
        let answer = Attempt(id: UUID(), exercise: .game(game.id, 0), submitted: .now, uci: "e2e4",
                             san: "e4", assessment: sound.assessment)
        let hint = Attempt(id: UUID(), exercise: answer.exercise, submitted: .now, uci: nil, hint: "e2e4", san: "")
        practice.attempts = [answer, hint]
        func row(_ id: UUID, _ reason: String = "", due: Bool = false, completed: Bool = true,
                 focus: DecisionContext? = nil) -> DailyResult {
            DailyResult(kind: .decision, due: due, reason: reason, seconds: 5, completed: completed,
                        review: .attempt(id, focus))
        }
        practice.daily?.results = [
            row(answer.id, "Scheduled", due: true), row(answer.id, "Recurring", focus: .skill(.check)),
            row(answer.id, "A decision from your games for variety."), row(hint.id),
            row(answer.id, completed: false), row(UUID())
        ]
        func recap() async -> DailySummary {
            await practice.dailySummary(games: games, analyses: [game.id: job], store: store)
        }
        #expect(await recap().reasons.isEmpty)
        practice.daily?.finished = true
        let summary = await recap()
        #expect(summary.personal.attempts == 2 && summary.personal.successes == 2 && summary.personal.assisted == 1)
        #expect(summary.reviews.attempts == 1 && summary.reviews.successes == 1)
        #expect(summary.unfamiliar.attempts == 0 && summary.recall.attempts == 0)
        #expect(summary.reasons.map(\.number) == [1, 2, 3])
        #expect(summary.reasons.map(\.text) == ["Scheduled", "Recurring", "A mistake from your game"])
        #expect(summary.explanations.isEmpty)
        let missing = await practice.dailySummary(games: games, analyses: [:], store: store)
        #expect(missing.reasons.last?.text == "A position from your game.")

        // A changed game verdict updates the recap without writing a label to the exercise.
        let alternative = fixture.move(played: "f2f3", best: "e2e4", before: 1100, after: 1090)
        try job.record(alternative, at: 0, in: game)
        #expect(await recap().reasons.last?.text == "A move you played well")
        #expect(practice.daily?.results[2].reason == "A decision from your games for variety.")
        practice.pairDisputes = [answer.exercise: .now]
        #expect(await recap().reasons.last?.text == "A position from your game.")
        practice.daily?.results[2].review = nil
        #expect(await recap().reasons.map(\.number) == [1, 2])
    }

    @Test func aQuestionAboutAnAllowedCheckRequiresTheRevealedMiss() async throws {
        let item = try GameReportTests().example(side: .white)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item])
        let exercise = Exercise.game(item.id, 2)
        try #require(library.edit {
            $0.start(items: [exercise], minutes: 0, games: [item])
            $0.daily = DailySession(minutes: 10, count: 1, samples: false, seed: 1)
            if let set = $0.active?.observationID { $0.daily?.current = .personal(set) }
            $0.daily?.slot = DailySlot(kind: .decision, due: false, reason: "", use: DailyUse(game: item.id))
        })
        library.displayExercise(exercise, rate: 0)
        try #require(library.edit { $0.submit(item.game.moves[2], library: [item]) })
        let id = try #require(library.practice.answer?.id)
        let miss = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4", "d8h4"],
                              verdict: "Missed", detail: "", stable: true, grade: .miss)
        try #require(library.edit { $0.record(miss, for: id, library: [item]) })
        library.displayedFeedback(id)
        library.displayedFeedback(id, solution: true)
        let session = try #require(library.practice.daily)
        try #require(library.advanceToday(session, seconds: 3, finish: true))
        let summary = await library.practice.dailySummary(games: [item.id: item], analyses: [:], store: store)
        let highlight = try #require(summary.highlights.first)
        #expect(highlight.nextGameQuestion == "Before pushing a pawn near your king, what check would it allow?")
        #expect(highlight.cardIdea?.contains("Qh4#") == true)
        #expect(summary.personal.attempts == 1 && summary.personal.successes == 0)
        #expect(summary.nextReview == library.practice.dueDate(exercise))
    }

    @Test func twoMissesTakePrecedenceAndLinksNeverFallBackToOtherAttempts() async throws {
        var practice = Practice()
        practice.daily = DailySession(minutes: 10, count: 4, samples: true, seed: 1)
        for (index, sample) in Sample.all.prefix(4).enumerated() {
            let exercise = Exercise.sample(sample.id)
            practice.start(items: [exercise], minutes: 0)
            let set = try #require(practice.active?.observationID)
            practice.daily?.current = .personal(set)
            practice.daily?.slot = DailySlot(kind: .sample, due: false, reason: "Example")
            if index < 2 {
                let decision = try #require(Decision(exercise, library: [LibraryGame]()))
                try #require(practice.submit(decision.example, library: []) == true)
            } else {
                try #require(practice.requestHint(for: exercise, expectedPly: 0, library: [], analyses: [:]) == true)
            }
            practice.closeDailyTurn(completed: true, finish: index == 3, now: .now)
        }
        let summary = await practice.dailySummary(games: [:], analyses: [:], store: store)
        #expect(summary.graded == 2 && summary.sound == 0 && summary.ungraded == [1, 2])
        #expect(summary.nextReview != nil && summary.nextReview == summary.highlights.compactMap(\.due).min())
        let selected = summary.highlights
        #expect(selected.map(\.id) == [3, 4])
        #expect(selected.allSatisfy { $0.outcome == .hint && $0.focus == nil })
        practice.attempts.removeLast()
        let key = Exercise.sample(Sample.all[2].id)
        practice.scheduleReview(key, days: nil)
        let remaining = await practice.dailyHighlights(games: [:], analyses: [:], store: store)
        #expect(remaining.map(\.id) == [1, 3])
        #expect(remaining.first?.idea == Sample.all[0].note && remaining.first?.outcome == .ungraded)
        #expect(remaining.allSatisfy { $0.due == nil })
    }

    @Test func countsAllTurnsAndRevealsOnlyTheSpecificMissThePlayerReviewed() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let exercise = Exercise.sample("sample-03")
        let decision = try #require(Decision(exercise, library: [LibraryGame]()))
        let wrong = try #require(decision.position.parse("d5b4"))
        let best = decision.example
        library.edit { $0.daily = DailySession(minutes: 10, count: 4, samples: true, seed: 1) }
        for index in 0..<4 {
            library.edit {
                $0.start(items: [exercise], minutes: 0)
                if let set = $0.active?.observationID { $0.daily?.current = .personal(set) }
                $0.daily?.slot = DailySlot(kind: .sample, due: false, reason: "Example")
            }
            library.displayExercise(exercise, rate: 0)
            let move = index < 2 ? wrong : best
            library.edit { $0.submit(move, library: []) }
            let id = try #require(library.practice.answer?.id)
            if index != 3 {
                let result = Assessment(best: best.uci, bestLine: [best.uci], playedLine: [move.uci],
                                        verdict: "", detail: "", stable: true, grade: index < 2 ? .miss : .sound)
                library.edit { $0.record(result, for: id, library: []) }
            }
            library.displayedFeedback(id)
            if index == 0 { library.edit { $0.retryNow(id, library: []) } }
            if index == 1 { library.displayedFeedback(id, solution: true) }
            let session = try #require(library.practice.daily)
            try #require(library.advanceToday(session, seconds: 3, finish: index == 3))
        }
        let practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(library.practice))
        let summary = await practice.dailySummary(games: [:], analyses: [:], store: store)
        #expect(summary.sound == 1 && summary.graded == 3 && summary.ungraded == [4])
        #expect(summary.samples.attempts == 3 && summary.samples.successes == 1)
        #expect(summary.personal.attempts == 0 && summary.unfamiliar.attempts == 0)
        try #require(summary.highlights.count == 2)
        let cards = summary.highlights
        #expect(cards[0].idea != nil && cards[0].cardIdea == nil)
        #expect(cards[1].cardIdea != nil && cards[1].cardIdea == cards[1].idea)
        #expect(cards[0].nextGameQuestion == nil && cards[1].nextGameQuestion != nil)
    }

    @Test(arguments: ["c5", "d5", nil])
    func savedRepliesAreRecallOnlyAndKeepThePlayersSide(response: String?) async throws {
        let study = try Study.importing("1.e4 e5 (1...c5) *", metadata: .init(title: "Replies"))
        let drill = try StudyDrill(study: study, item: nil, side: .black, start: ["e2e4"],
                                   lines: [["e2e4", "e7e5"], ["e2e4", "c7c5"]])
        let library = Library()
        library.useTemporaryLibrary()
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill))
        try #require(library.beginStudyReviews(minutes: 5))
        let session = try #require(library.practice.daily)
        let prompt = try #require(library.studyPrompt)
        let move = try response.map { text in try #require(prompt.position.parse(text)) }
        try #require(library.answerStudy(prompt, move: move, session: session))
        let due = try #require(library.practice.studyCards?.first?.due)
        try #require(library.advanceToday(session, seconds: 4, finish: true))
        var practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(library.practice))
        let summary = await practice.dailySummary(games: [:], analyses: [:], store: store)
        #expect(summary.graded == 0 && summary.studies == 1 && summary.ungraded.isEmpty)
        #expect(summary.recall.successes == (response == "c5" ? 1 : 0))
        #expect(summary.recall.attempts == (response == nil ? 0 : 1))
        #expect(summary.recall.assisted == (response == nil ? 1 : 0))
        let item = try #require(summary.highlights.first)
        #expect(item.root.board.turn == .black && item.played == [move?.uci].compactMap { $0 })
        #expect(item.savedReplies.map(\.uci) == ["e7e5", "c7c5"])
        #expect(item.outcome == (response == nil ? .revealed : response == "c5" ? .recalled : .different))
        #expect(item.due == due && practice.attempts.isEmpty)
        practice.studyCards = nil
        let deleted = await practice.dailyHighlights(games: [:], analyses: [:], store: store)
        #expect(deleted.isEmpty)
    }

    @Test func endingLinksToTheArchivedDecisionAndOriginalCard() async throws {
        let seed = try LabTests().sample()
        var run = LabRun(seed: seed, selection: .fresh, now: .now)
        var book = LabBook()
        let move = try #require(seed.line.board.parse("c8=N"))
        let decision = LabDecision(ply: 0, submitted: .now, before: .win, after: .draw,
                                   best: "c7c8q", reply: nil, evidence: EndgameTables.catalog)
        book.record(decision, in: &run)
        run.push(move, now: .now)
        run.finished = .now
        book.current = run
        let due = try #require(book.cards[seed.key]?.card.due)
        var practice = Practice()
        practice.labRecord = book
        practice.daily = DailySession(minutes: 10, count: 1, samples: false, seed: 1)
        practice.daily?.current = .ending(run.id)
        practice.daily?.slot = DailySlot(kind: .ending, due: false, reason: "Endgame")
        practice.closeDailyTurn(completed: true, finish: true, now: .now)
        let summary = await practice.dailySummary(games: [:], analyses: [:], store: store)
        #expect(summary.graded == 0 && summary.endings == 1 && summary.ungraded.isEmpty)
        let item = try #require(summary.highlights.first)
        #expect(item.outcome == .lostGoal(exact: true) && item.root.board == seed.line.board)
        #expect(item.played == ["c7c8n"] && item.comparison == ["c7c8q"] && item.due == due)
    }

    #if os(macOS)
    @Test(arguments: [true, false])
    func finishingMidCombinationKeepsOnlyAnExistingFirstResult(missed: Bool) async throws {
        let fixture = UnfamiliarTests()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: fixture.folder)
        }
        let store = self.store
        _ = try await fixture.prepareQueenSacrifice(store)
        let library = Library()
        await library.open(file: file)
        var session = DailySession(minutes: 10, count: 1, samples: false, seed: 1)
        session.current = .reference(session.nextID)
        session.slot = DailySlot(kind: .reference, due: false, reason: "Practice", skill: .mate)
        try #require(library.edit { $0.daily = session })
        let history = try ReferenceExposure(games: [], practice: library.practice)
        let turn = try #require(try await store.invite(.mate, focus: nil, excluding: history, source: .all,
                                                       range: 1000...1600, turnID: session.nextID))
        let puzzle = turn.example.puzzle
        if missed {
            let wrong = try #require(puzzle.board.parse("h6f5"))
            #expect(try await store.playExample(turn, at: 0, move: wrong) == .missed)
        }
        #expect(try await store.playExample(turn, at: 0, move: puzzle.solution) == .reply)
        try #require(library.checkpointToday(session, seconds: 10))

        let resumed = Library()
        await resumed.open(file: file)
        let paused = try #require(resumed.practice.daily)
        let reopened = self.store
        let cursor = try #require(try await reopened.dailyReference(paused.nextID)?.cursor)
        #expect(cursor.ply == 2 && !cursor.answered && cursor.move == nil)
        #expect(cursor.hasFirstAnswer == missed)
        try #require(resumed.advanceToday(paused, seconds: 0, completed: cursor.hasFirstAnswer, finish: true))
        let summary = await resumed.practice.dailySummary(games: [:], analyses: [:], store: reopened)
        #expect(summary.graded == (missed ? 1 : 0) && summary.sound == 0)
        #expect(try await reopened.difficulty().graded == summary.graded)
        if missed {
            let item = try #require(summary.highlights.first)
            #expect(item.outcome == .miss && item.played == ["h6f5"] && item.cardIdea == nil)
        } else {
            #expect(summary.highlights.isEmpty && summary.picks.isEmpty)
        }
    }

    @Test func correctReferenceRetryKeepsOriginalWrongReplyWithoutAnotherGrade() async throws {
        let fixture = UnfamiliarTests()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: fixture.folder)
        }
        let store = self.store
        _ = try await fixture.prepareQueenSacrifice(store)
        let exposure = try ReferenceExposure(games: [], practice: Practice())
        let id = UUID()
        let turn = try #require(try await store.invite(.mate, focus: nil, excluding: exposure, source: .all,
                                                       range: 1000...1600, turnID: id))
        let puzzle = turn.example.puzzle
        #expect(try await store.playExample(turn, at: 0, move: puzzle.solution) == .reply)
        let board = try #require(puzzle.board.replay(["e6g8", "f8g8"])?.last?.position)
        #expect(try await store.playExample(turn, at: 2, move: board.parse("h6f5")) == .missed)
        #expect(try await store.playExample(turn, at: 2, move: board.parse("h6f7")) == .solved)
        var practice = Practice()
        practice.daily = DailySession(minutes: 10, count: 1, samples: false, seed: 1)
        practice.daily?.current = .reference(id)
        let focus = ExampleFocus.fixture([.mate: 8])
        let reason = try #require(focus.reason(for: .mate))
        practice.daily?.slot = DailySlot(kind: .reference, due: false, reason: reason)
        #expect(await practice.dailySummary(games: [:], analyses: [:], shownReferences: [id], store: store).picks.isEmpty)
        practice.closeDailyTurn(completed: true, finish: true, now: .now)
        let results = await practice.dailyHighlights(games: [:], analyses: [:], store: store)
        let item = try #require(results.first)
        #expect(item.outcome == .miss && item.played == ["e6g8", "f8g8", "h6f5"])
        #expect(item.comparison == ["e6g8", "f8g8", "h6f7"] && item.due == nil)
        #expect(item.cardIdea == nil)
        let summary = await practice.dailySummary(games: [:], analyses: [:], shownReferences: [id], store: store)
        #expect(summary.graded == 1 && summary.sound == 0 && summary.ungraded.isEmpty)
        #expect(summary.unfamiliar.attempts == 1 && summary.unfamiliar.successes == 0)
        #expect(summary.personal.attempts == 0 && summary.reviews.attempts == 0)
        #expect(summary.highlights.first?.nextGameQuestion != nil)
        #expect(summary.highlights.first?.cardIdea ==
                "Nf7# is smothered mate. The knight on f7 checks the king, boxed in by Black’s own pieces.")
        let unshown = await practice.dailySummary(games: [:], analyses: [:], store: store)
        #expect(unshown.picks == [1: reason] && unshown.highlights.first?.cardIdea == nil)
        #expect(summary.picks == [1: reason])
        #expect(summary.reasons.map(\.text) == [reason])
        #expect(summary.explanations == ["You missed 8 of 10 chances to give mate in recent games, more often than your usual mistakes."])
        #expect(try await store.difficulty().graded == 1)
        let missing = await practice.dailyHighlights(games: [:], analyses: [:],
            store: ReferencePuzzleStore(file: folder.appendingPathComponent("missing")))
        #expect(missing.isEmpty)
    }
    #endif
}
