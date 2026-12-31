import Foundation
import Testing
@testable import TrainerCore

struct ReferencePuzzleTests {
    let digest = String(repeating: "b", count: 64)

    private func mate() throws -> ReferenceCandidate {
        // Black to move before 2...Qh4#. The detector is given no game continuation.
        let row = ReferenceRecord(id: 7, fen: nil, result: "0-1", plies: 4,
            data: Data([13,21,52,36,14,30,59,31]), white: "White", black: "Black", event: nil, year: nil)
        let leads = try ReferenceCandidate.scan(ReferenceGame(row), digest: digest, summary: row.summary, skipping: [])
        return try #require(leads.first)
    }

    private func fixture() throws -> (ReferenceCandidate, ReferencePuzzle) {
        let candidate = try mate()
        #expect(candidate.line.board.turn == .black && candidate.origin.ply == 3)
        return (candidate, try puzzle(candidate, root: "d8h4", other: "b8c6"))
    }

    private func puzzle(_ candidate: ReferenceCandidate, root: String, other: String) throws -> ReferencePuzzle {
        func result(_ move: String) -> Assessment {
            Assessment(best: root, bestLine: [root], playedLine: [move], verdict: "Fixture", detail: "",
                       stable: true, grade: move == root ? .sound : .miss,
                       witness: SearchWitness(discovery: root, best: [root], played: [move]),
                       comparisonBudgets: MixedSearch.budgets)
        }
        var proof = MixedProof(kind: .tactic, choices: [result(root), result(other)], exact: false)
        #expect(ReferencePuzzle(candidate: candidate, proof: proof, engine: "Fixture") == nil)
        proof.uniqueness = .engine(gap: 300, runner: [other])
        let puzzle = try #require(ReferencePuzzle(candidate: candidate, proof: proof, engine: "Fixture"))
        let ambiguous = MixedProof(kind: .plans, choices: proof.choices, exact: false, uniqueness: proof.uniqueness)
        #expect(ReferencePuzzle(candidate: candidate, proof: ambiguous, engine: "Fixture") == nil)
        return puzzle
    }

    @Test func newCollectionEndgameCarriesItsVerificationRule() async throws {
        let board = try Position(fen: "r2qkb2/pppppppp/8/8/8/8/PPPPPPPP/R2QK2R w KQq - 0 1")
        let origin = ReferenceOrigin(digest: digest, row: 1, ply: 0, label: "Synthetic")
        let candidate = try ReferenceCandidate(line: LabLine(start: board), origin: origin, priority: 0)
        let puzzle = try puzzle(candidate, root: "e2e4", other: "d2d4")
        let example = try #require(try await puzzle.collectionExample(executable: URL(filePath: "/unused"),
                                                                      worker: EngineWorker(), check: {}))
        #expect(example.skills == [.endgame])
        let restored = try JSONDecoder().decode(UnfamiliarExample.self, from: JSONEncoder().encode(example))
        #expect(restored.valid && restored.phaseMethod == 4)
        let legacy = UnfamiliarExample(puzzle: puzzle, skills: [.endgame], attack: nil, rating: nil, game: nil)
        #expect(!legacy.valid)
    }

    @Test func savedSixHeavyPieceProofReopensUnderItsOriginalRuleOnly() async throws {
        let board = try Position(fen: "r2qk2r/pppppppp/8/8/8/8/PPPPPPPP/R2QK2R w KQkq - 0 1")
        let origin = ReferenceOrigin(digest: digest, row: 1, ply: 0, label: "Synthetic")
        let candidate = try ReferenceCandidate(line: LabLine(start: board), origin: origin, priority: 0)
        let puzzle = try puzzle(candidate, root: "e2e4", other: "d2d4")
        let saved = UnfamiliarExample(puzzle: puzzle, skills: [.endgame], attack: nil, rating: nil,
                                       game: nil, phaseMethod: 3)
        var restored = try JSONDecoder().decode(UnfamiliarExample.self, from: JSONEncoder().encode(saved))
        #expect(restored.valid)
        restored.phaseMethod = 4
        #expect(!restored.valid)
        let fresh = try await puzzle.collectionExample(executable: URL(filePath: "/unused"),
                                                       worker: EngineWorker(), check: {})
        #expect(fresh == nil)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ReferencePuzzleStore(file: file)
        try await store.finish(candidate, puzzle: puzzle)
        try await store.cache(saved, collection: puzzle.id)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let prepared = try await store.prepareExamples(excluding: history, range: 1000...1600)
        #expect(!prepared.hasExamples(from: .collection))
        let summary = try await store.exampleSummary(excluding: history)
        #expect(summary.available.isEmpty && summary.unreadable == 0)

        // Simulate a reservation written by the previous release.
        let turn = ExampleInvitation(id: UUID(), example: saved, skill: .endgame)
        try await store.access { db in
            try ReferenceCursor(key: saved.id, skill: turn.skill).save(turn.id, in: db)
            try db.run("INSERT INTO invitations VALUES (?,?)", key: saved.id, data: JSONEncoder().encode(ExampleVisit(turn)))
            try db.run("INSERT INTO seen VALUES (?)", key: saved.id)
        }
        let resumed = try #require(try await store.invite(nil, focus: nil, excluding: history, source: .collection,
                                                         range: 1000...1600, turnID: turn.id))
        #expect(resumed.skill == .endgame && resumed.example.phaseMethod == 3)
        let move = try #require(puzzle.solution)
        try await store.submitDailyReference(turn.id, move: move)
        _ = try await store.answerExample(resumed, move: move, result: nil)
        #expect(try await store.recordExampleFeedback(resumed)?.method == 3)
    }

    @Test(arguments: [true, false])
    func cachedRuleThreeKeepsOtherSkillsAndUnchangedEndgames(twoRooks: Bool) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ReferencePuzzleStore(file: file)
        let rank = twoRooks ? "r3k2r" : "r3kb2"
        let board = try Position(fen: "\(rank)/ppp1pppp/8/3q4/8/8/PPP1PPPP/R2QK2R w - - 0 1")
        let origin = ReferenceOrigin(digest: digest, row: 1, ply: 0, label: "Synthetic")
        let candidate = try ReferenceCandidate(line: LabLine(start: board), origin: origin, priority: 0)
        let puzzle = try puzzle(candidate, root: "d1d5", other: "e2e4")
        let saved = UnfamiliarExample(puzzle: puzzle, skills: [.endgame, .hanging], attack: nil,
                                       rating: nil, game: nil, phaseMethod: 3)
        try await store.finish(candidate, puzzle: puzzle)
        try await store.cache(saved, collection: puzzle.id)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let range = 1000...1600
        let counts = try await store.reserveCounts(excluding: history, range: range)
        #expect(counts.ready[.hanging] == 1 && counts.ready[.endgame, default: 0] == (twoRooks ? 0 : 1))
        let prepared = try await store.prepareExamples(excluding: history, range: range)
        if twoRooks {
            #expect(try await store.invite(.endgame, focus: nil, excluding: history, source: .collection, range: range) == nil)
            #expect(try await store.invite(.endgame, focus: nil, excluding: history, source: .collection,
                                           range: range, prepared: prepared) == nil)
        }
        let turn = try #require(try await store.invite(twoRooks ? nil : .endgame, focus: nil, excluding: history,
                                                      source: .collection, range: range, turnID: UUID(), prepared: prepared))
        #expect(turn.skill == (twoRooks ? .hanging : .endgame))
        let resumed = try #require(try await store.dailyReference(turn.id)?.invitation)
        #expect(resumed.skill == turn.skill && resumed.example.valid && resumed.example.phaseMethod == 3)
    }

    @Test func knownLossIsWithheldWithoutInvalidatingStoredReferenceHistory() throws {
        let (candidate, original) = try fixture()
        var choices = try #require(original.proof).choices
        choices[0].firstMove = Soundness(.estimatedLoss)
        let proof = MixedProof(kind: .tactic, choices: choices, exact: false, uniqueness: original.proof?.uniqueness)
        let withheld = try #require(ReferencePuzzle(candidate: candidate, proof: proof, engine: "Fixture"))
        var deck = ReferenceDeck()
        deck.puzzles = [withheld]
        #expect(withheld.valid && withheld.available(at: .now))
        #expect(deck.ready().isEmpty && ReferenceDeck.round(deck.puzzles).isEmpty)
        #expect(deck.puzzles.count == 1 && deck.unreadable == 0)
        #expect(ReferenceDeck.round([original]).count == 1)
    }

    @Test func malformedDailyContinuationCannotExposeOrIndexAnUnseenMove() async throws {
        let fixture = UnfamiliarTests()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = ReferencePuzzleStore(file: fixture.folder.appendingPathComponent("daily.sqlite"))
        _ = try await fixture.prepareQueenSacrifice(store)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let id = UUID()
        let visit = try #require(try await store.invite(nil, focus: nil, excluding: history,
                                                       source: .all, range: 1000...1600, turnID: id))
        let again = try await store.invite(nil, focus: nil, excluding: history, source: .all, range: 1000...1600, turnID: id)
        #expect(again?.id == visit.id && again?.example.id == visit.example.id)
        for bad in [-1, 1, 2, 500] {
            try await store.access { db in
                var state = ReferenceCursor(key: visit.example.id, skill: visit.skill)
                state.ply = bad
                try state.save(id, in: db)
            }
            await #expect(throws: LabError.self) { try await store.dailyReference(id) }
        }
    }

    @Test func ungradedRetryIsNotReportedAsAWrongMoveOnResume() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ReferencePuzzleStore(file: file)
        let (candidate, puzzle) = try fixture()
        _ = try await store.finish(candidate, puzzle: puzzle)
        let fresh = try #require(try await store.load().puzzles.first)
        let scheduled = try await store.answer(fresh, move: nil, result: nil, blind: true)
        let date = try #require(scheduled.due)
        let id = UUID()
        _ = try await store.beginDue(scheduled, turnID: id, now: date)
        let hinted = try await store.answer(scheduled, move: nil, result: nil, blind: false, now: date, turnID: id)
        #expect(try await store.dailyReference(id)?.cursor.missedLatest(inCombination: false) == true)
        let unknown = try #require(puzzle.board.parse("a7a5"))
        try await store.submitDailyReference(id, move: unknown)
        _ = try await store.answer(hinted, move: unknown, result: nil, blind: false, retry: true, now: date, turnID: id)
        let saved = try #require(try await ReferencePuzzleStore(file: file).dailyReference(id))
        #expect(saved.cursor.retry && saved.cursor.answered && saved.cursor.move == unknown.uci)
        #expect(!saved.cursor.missedLatest(inCombination: false) && !saved.cursor.solved)
        #expect(saved.puzzle.due == hinted.due)
    }

    @Test func dailyDueCommitResumesPendingMoveAndGradesOnlyOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("puzzles.sqlite")
        let store = ReferencePuzzleStore(file: file)
        let (candidate, puzzle) = try fixture()
        _ = try await store.finish(candidate, puzzle: puzzle)
        let fresh = try #require(try await store.load().puzzles.first)
        let scheduled = try await store.answer(fresh, move: nil, result: nil, blind: true)
        let date = try #require(scheduled.due)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let absent = try await store.dailyChoices(excluding: history, range: 1000...1600, linked: [], now: date)
        let visible = try await store.dailyChoices(excluding: history, range: 1000...1600, linked: [digest], now: date)
        #expect(absent.due.isEmpty && visible.due.first?.id == fresh.id)
        let id = UUID()
        let turn = try #require(try await store.beginDue(scheduled, turnID: id, now: date))
        let move = try #require(turn.puzzle.solution)
        try await store.displayDailyReference(id)
        try await store.submitDailyReference(id, move: move)
        let reopened = ReferencePuzzleStore(file: file)
        let resume = try #require(try await reopened.beginDue(scheduled, turnID: id, now: date))
        #expect(resume.cursor.displayed && resume.cursor.pending == move.uci && !resume.cursor.answered)
        _ = try await reopened.answer(resume.puzzle, move: move, result: nil, blind: false, now: date, turnID: id)
        let done = try #require(try await store.dailyReference(id))
        #expect(done.cursor.solved && done.cursor.pending == nil && done.cursor.move == move.uci)
        #expect(done.puzzle.first?.grade == .miss && done.puzzle.latest?.grade == .sound)
        await #expect(throws: LabError.self) { try await store.submitDailyReference(id, move: move) }
        await #expect(throws: StorageError.self) {
            try await store.answer(scheduled, move: move, result: nil, blind: false, now: date, turnID: id)
        }
    }

    @MainActor @Test func unlimitedTodayRevisitsAReferenceWhenItComesDueAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("practice.sqlite")
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles.sqlite"))
        let (candidate, puzzle) = try fixture()
        try await store.finish(candidate, puzzle: puzzle)
        let fresh = try #require(try await store.load().puzzles.first)
        let start = Date(timeIntervalSince1970: 1_740_000_000)
        let scheduled = try await store.answer(fresh, move: nil, result: nil, blind: true, now: start)
        let due = try #require(scheduled.due)

        func next(_ library: Library, at date: Date) async throws -> DailySession {
            let boundary = try #require(library.practice.daily)
            try #require(try await library.nextToday(boundary, linked: [digest], range: 1000...1600, store: store, now: date))
            let turn = try #require(library.practice.daily)
            try #require(turn.current == .reference(turn.nextID) && turn.isScheduledReview)
            return turn
        }

        let library = Library()
        await library.open(file: file)
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: true, samples: false,
                                                       linked: [digest], range: 1000...1600, store: store, now: due))
        try #require(await library.beginMixedToday(plan, preview: #require(plan.daily), now: due))
        let first = try await next(library, at: due)
        let missed = try await store.answer(scheduled, move: nil, result: nil, blind: false, now: due, turnID: first.nextID)
        try #require(library.advanceToday(first, seconds: 10, now: due))

        let resumed = Library()
        await resumed.open(file: file)
        let later = try #require(missed.due)
        #expect(try await store.dueReviews(linked: [digest], now: later).map(\.id) == [missed.id])
        let second = try await next(resumed, at: later)
        #expect(second.id == first.id && second.nextID != first.nextID)
        let move = try #require(missed.solution)
        try await store.submitDailyReference(second.nextID, move: move)
        let solved = try await store.answer(missed, move: move, result: nil, blind: false, now: later, turnID: second.nextID)
        #expect(solved.latest?.grade == .sound && (solved.due ?? later) > later)
        #expect(try await store.dueReviews(linked: [digest], now: later).isEmpty)
    }

    @Test func dailyRetryResumesTheCommittedAlternativeInsteadOfTheEarlierMiss() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("review.sqlite")
        let store = ReferencePuzzleStore(file: file)
        let (candidate, puzzle) = try fixture()
        _ = try await store.finish(candidate, puzzle: puzzle)
        let fresh = try #require(try await store.load().puzzles.first)
        let scheduled = try await store.answer(fresh, move: nil, result: nil, blind: true)
        let date = try #require(scheduled.due)
        let id = UUID()
        _ = try await store.beginDue(scheduled, turnID: id, now: date)
        let wrong = try #require(scheduled.board.parse("b8c6"))
        try await store.submitDailyReference(id, move: wrong)
        let missed = try await store.answer(scheduled, move: wrong, result: nil, blind: false, now: date, turnID: id)
        let correct = try #require(scheduled.solution)
        try await store.submitDailyReference(id, move: correct)
        let reopened = ReferencePuzzleStore(file: file)
        let retry = try #require(try await reopened.dailyReference(id))
        #expect(retry.cursor.retry && retry.cursor.move == wrong.uci && retry.cursor.pending == correct.uci)
        try await reopened.submitDailyReference(id, move: correct)
        _ = try await reopened.answer(retry.puzzle, move: correct, result: nil, blind: false, retry: true, now: date, turnID: id)
        let done = try #require(try await store.dailyReference(id))
        #expect(done.cursor.retry && done.cursor.solved && done.cursor.pending == nil)
        #expect(done.puzzle.latest?.grade == .miss && done.puzzle.due == missed.due)

        var practice = Practice()
        practice.daily = DailySession(minutes: 10, count: 1, samples: false, seed: 1)
        practice.daily?.current = .reference(id)
        practice.daily?.slot = DailySlot(kind: .reference, due: true, reason: "Scheduled")
        practice.closeDailyTurn(completed: true, finish: true, now: date)
        let highlights = await practice.dailyHighlights(games: [:], analyses: [:], store: store)
        let first = try #require(highlights.first)
        #expect(first.outcome == .miss && first.played == [wrong.uci])
        #expect(first.comparison == [correct.uci] && first.due == missed.due)

        // A newer visit must never replace the original review in the recap.
        _ = try await store.answer(done.puzzle, move: correct, result: nil, blind: false,
                                   now: try #require(done.puzzle.due))
        let stale = await practice.dailyHighlights(games: [:], analyses: [:], store: store)
        #expect(stale.isEmpty)
    }

    @Test func personalRemindersAndPausedEndingsProtectReferenceReviewsInTheBadgeAndToday() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles.sqlite"))
        let (candidate, puzzle) = try fixture()
        try await store.finish(candidate, puzzle: puzzle)
        let fresh = try #require(try await store.load().puzzles.first)
        let start = Date(timeIntervalSince1970: 1_740_000_000)
        let scheduled = try await store.answer(fresh, move: nil, result: nil, blind: true, now: start)
        let now = try #require(scheduled.due)

        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        let personal = LibraryGame(game: game, side: .black, imported: .distantPast)
        let reminder = Exercise.game(personal.id, 3)
        try #require(reminder.practiceKey(in: [personal]) == scheduled.board.practiceKey)
        let resources = DailyResources(linked: [digest], range: 1000...1600, store: store)
        func today(_ practice: Practice) async -> (DueReviews, [DailyChoice]) {
            let due = await practice.dueReviews(games: [personal], analyses: [:], linked: [digest],
                                                store: store, now: now)
            let session = DailySession(minutes: 10, count: 1, samples: false, seed: 1)
            let planner = DailyPlanner(practice: practice, games: [personal], analyses: [:],
                                       resources: resources, now: now, session: session)
            return (due, await planner.choices())
        }

        var practice = Practice()
        practice.scheduleReview(reminder, days: 7, now: start)
        let (held, choices) = await today(practice)
        #expect(held.count == 0)
        #expect(!choices.contains { $0.slot.use.board == scheduled.board.practiceKey })
        #expect(try await store.dueReviews(linked: [digest], now: now).first?.revision == scheduled.revision)

        practice.scheduleReview(reminder, days: nil, now: now)
        let (released, ready) = await today(practice)
        #expect(released.count == 1 && released.puzzles.first?.id == scheduled.id)
        #expect(ready.first?.slot.referenceKey == scheduled.id && ready.first?.due == now)

        // The reference prompt is different, but its opponent lead-in would
        // reveal the exact position reserved by the paused ending.
        let seed = LabExercise(source: .study("Fixture"), line: scheduled.line.prefix(2), goal: .draw, evidence: "Fixture")
        practice.editLab { $0.start(seed, selection: .chosen, relatedTo: nil, settings: .init(), now: now) }
        let (paused, protected) = await today(practice)
        #expect(paused.puzzles.isEmpty && !protected.contains { $0.slot.referenceKey == scheduled.id })
        practice.editLab { $0.leave(end: true, now: now) }
        let (resumed, offered) = await today(practice)
        #expect(resumed.puzzles.first?.revision == scheduled.revision && offered.first?.due == now)
    }

    @Test func dueCountIncludesOnlyLinkedCardsOnceWithoutDrawingOrCreatingStorage() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ReferencePuzzleStore(file: file)
        let (candidate, puzzle) = try fixture()
        let other = String(repeating: "c", count: 64)
        let start = Date(timeIntervalSince1970: 1_740_000_000)
        let due = start.addingTimeInterval(86400)
        var practice = Practice()
        practice.scheduleReview(.sample("sample-01"), days: 1, now: start)
        let ending = LabExercise(source: .reference(digest, 12, 0),
            line: try LabLine(start: Position(fen: "4k3/pp6/8/8/4P3/8/P6P/4K3 w - - 0 1")),
            goal: .draw, evidence: "Fixture")
        practice.editLab {
            $0.schedule(ending, success: false, at: start, in: LabRun(seed: ending, selection: .fresh, now: start))
        }
        func reviews(_ linked: Set<String>, now: Date) async -> DueReviews {
            await practice.dueReviews(games: [], analyses: [:], linked: linked, store: store, now: now)
        }
        #expect(await reviews([digest], now: due).count == 1)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try await store.finish(candidate, puzzle: puzzle)
        let link = ReferenceOrigin(digest: other, row: 22, ply: 3, label: "Second source")
        try await store.finish(ReferenceCandidate(line: candidate.line, origin: link, priority: 9), puzzle: nil)
        let fresh = try #require(try await store.load().puzzles.first)
        let saved = try await store.answer(fresh, move: nil, result: nil, blind: true, now: start)
        #expect(await reviews([digest, other], now: start).count == 0)
        #expect(await reviews([], now: due).count == 1)
        #expect(await reviews([other], now: due).count == 2)
        #expect(await reviews([digest], now: due).count == 2)
        #expect(practice.lab.cards[ending.key]?.card.due == due)
        let all = await reviews([digest, other], now: due)
        #expect(all.count == 2)
        #expect(all.decisions == [.sample("sample-01")])
        #expect(practice.dueLabReviews(in: [], at: due).map(\.key) == [ending.key])
        #expect(all.puzzles.map(\.revision) == [saved.revision])
        let unchanged = try await store.load()
        #expect(unchanged.seen.isEmpty && unchanged.puzzles.first?.revision == saved.revision)
        let next = try await store.answer(saved, move: nil, result: nil, blind: false, now: due)
        let nextDue = try #require(next.due)
        #expect(await reviews([digest, other], now: due).puzzles.isEmpty)
        #expect(await reviews([digest, other], now: nextDue).count == 2)
        let cancelled = Task { [digest] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.dueReviews(linked: [digest], now: nextDue)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func checkpointsDedupHintsAndDueReturns() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("puzzles.sqlite")
        let store = ReferencePuzzleStore(file: file)
        let (candidate, puzzle) = try fixture()
        let inserted = try await store.finish(candidate, puzzle: puzzle)
        #expect(inserted)
        let origin = ReferenceOrigin(digest: String(repeating: "a", count: 64), row: 42, ply: 3, label: "Other")
        let other = ReferenceCandidate(line: candidate.line, origin: origin, priority: 9)
        let linked = try await store.finish(other, puzzle: nil)
        #expect(!linked)
        let deck = try await store.load()
        #expect(deck.ready().count == 1 && deck.checked.count == 2)
        let saved = try #require(deck.ready().first)
        #expect(saved.origins.count == 2)
        let duplicate = try await ReferencePuzzleStore(file: file).finish(other, puzzle: nil)
        let unchanged = try await store.load()
        #expect(!duplicate && unchanged.puzzles.first?.revision == saved.revision)
        #expect(ReferenceDeck.round([puzzle, saved]).count == 1)
        try Connection.transaction(path: file.path) { db in
            try db.run("INSERT INTO puzzles VALUES (?,?)", key: "mismatch", data: JSONEncoder().encode(saved))
        }
        let isolated = try await store.load()
        #expect(isolated.unreadable == 1 && isolated.puzzles.count == 1)
        let fresh = try await store.expose(saved.board)
        let repeatView = try await store.expose(saved.board)
        #expect(fresh && !repeatView)
        let now = Date()
        let hinted = try await store.answer(saved, move: nil, result: nil, blind: true, now: now)
        let solution = try #require(saved.solution)
        let retry = try await store.answer(hinted, move: solution, result: nil, blind: false, retry: true, now: now)
        let due = now.addingTimeInterval(86400)
        #expect(retry.latest?.grade == .miss && retry.due == due)
        var inconclusive = retry
        let unknown = try #require(saved.board.parse("a7a5"))
        try inconclusive.record(unknown, result: nil, retry: false, blind: false, now: due)
        #expect(!inconclusive.available(at: due))
        #expect(inconclusive.due == due.addingTimeInterval(86400))
        let reopened = ReferencePuzzleStore(file: file)
        let after = try await reopened.load()
        #expect(after.ready(at: now).isEmpty && after.blindGrades == [.miss])
        await #expect(throws: StorageError.self) {
            try await store.answer(saved, move: solution, result: nil, blind: true, now: due)
        }
        let reviewed = try await reopened.answer(retry, move: solution, result: nil, blind: false, now: due)
        #expect(reviewed.first?.grade == .miss && reviewed.latest?.grade == .sound && (reviewed.due ?? now) > due)
    }

    @Test func unresolvedAlternativesAndCancellation() async throws {
        let (candidate, puzzle) = try fixture()
        var copy = puzzle
        let alternative = try #require(puzzle.board.parse("a7a5"))
        try copy.record(alternative, result: nil, retry: false, blind: true, now: .now)
        #expect(copy.first != nil && copy.first?.grade == nil && copy.due == nil)
        var disputed = puzzle
        var result = Assessment(best: alternative.uci, bestLine: [alternative.uci], playedLine: [alternative.uci],
                                verdict: "Fixture", detail: "", stable: true, grade: .sound)
        #expect(throws: LabError.self) {
            try disputed.record(alternative, result: result, retry: false, blind: true, now: .now)
        }
        result.comparisonBudgets = MixedSearch.budgets
        result.scores = MatchedScores(earlyBest: 1500, earlyPlayed: 1500, best: 1500, played: 1500, agreed: true)
        try disputed.record(alternative, result: result, retry: false, blind: true, now: .now)
        #expect(disputed.retired && disputed.latest?.grade == .sound)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles.sqlite"))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await store.finish(candidate, puzzle: puzzle)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let empty = try await store.load()
        #expect(empty.puzzles.isEmpty && empty.checked.isEmpty)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func stockfishFromCompletedGame() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: path))
        let row = ReferenceRecord(id: 8, fen: "5r1k/6pp/4Q2N/8/8/q7/5PPP/6K1 w - - 0 1", result: "1-0",
            plies: 3, data: Data([44,62,61,62,47,53]), white: nil, black: nil, event: nil, year: nil)
        let candidates = try ReferenceCandidate.scan(ReferenceGame(row), digest: digest, summary: row.summary, skipping: [])
        let position = try #require(candidates.first { $0.origin.ply == 0 })
        let puzzle = try await engine.referencePuzzle(position)
        let saved = try #require(puzzle)
        #expect(saved.best == "e6g8")
        let alternative = try #require(saved.board.legalMoves.first { saved.cached($0) == nil })
        let checked = try await engine.checkReference(saved, move: alternative)
        #expect(checked?.comparisonBudgets == MixedSearch.budgets && checked?.scores != nil)
        engine.disconnect()
        #expect(try await engine.checkReference(saved, move: alternative) == nil)
        let answer = try await engine.checkReference(saved, move: #require(saved.solution))
        #expect(answer?.grade == .sound)
    }

    #if os(macOS)
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func parallelPageMatchesSerialIncludingDuplicateOriginsAndRestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let url = folder.appendingPathComponent("games.pgn")
        let main = "5r1k/6pp/4Q2N/8/8/q7/5PPP/6K1 w - - 0 1"
        let reversed = "6k1/5ppp/Q7/8/8/4q2n/6PP/5R1K b - - 0 1"
        let games = [
            ("A", "B", main),
            ("C", "D", reversed),
            ("E", "F", main),
            ("G", "H", "5r1k/6pp/4Q2N/8/8/q7/P4PPP/6K1 w - - 0 1"),
            ("I", "J", "5r1k/6pp/4Q2N/8/8/q7/1P3PPP/6K1 w - - 0 1")
        ]
        let pgn = games.map { white, black, fen in
            """
            [Event "Synthetic"]
            [White "\(white)"]
            [Black "\(black)"]
            [SetUp "1"]
            [FEN "\(fen)"]

            \(fen == reversed ? "1... Qg1+ 2. Rxg1 Nf2# 0-1" : "1. Qg8+ Rxg8 2. Nf7# 1-0")
            """
        }.joined(separator: "\n\n")
        try Data(pgn.utf8).write(to: url)
        let source = try await ReferenceSource.importPGN(url, directory: folder)
        let rows = try await source.browse(ReferenceFilter())
        try #require(rows.map(\.id) == [1, 2, 3, 4, 5])
        let engine = LocalEngine(preferences: defaults)
        try await engine.connect(URL(fileURLWithPath: #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])))
        defer { engine.disconnect() }
        func store(_ name: String) -> ReferencePuzzleStore {
            ReferencePuzzleStore(file: folder.appendingPathComponent(name + ".sqlite"))
        }

        engine.workerCount = 1
        let serial = store("single")
        let first = try await serial.generate(source: source, rows: rows, engine: engine) { _ in }
        let expected = try await serial.load()
        #expect(first.examined <= 12 && first.added == 5 && first.linked == 2 && first.more)
        #expect(expected.puzzles.filter { $0.origins.map(\.row) == [1, 3] }.count == 2)

        engine.workerCount = min(LocalEngine.workerLimit, 4)
        let parallel = store("parallel")
        let priority = ReferenceScanPriority { engine.workerHold != nil }
        let result = try await parallel.generate(source: source, rows: rows.reversed(), engine: engine,
                                                 priority: priority) { batch in
            if batch.examined == 1 {
                engine.updatePool(hold: .lowPower, reduced: false)
                priority.interrupt()
                Task { @MainActor in engine.updatePool(hold: nil, reduced: false) }
            }
        }
        let actual = try await parallel.load()
        #expect(result == first)
        #expect(actual.checked == expected.checked)
        #expect(actual.puzzles.map(\.origins) == expected.puzzles.map(\.origins))
        #expect(actual.puzzles.map(\.proof) == expected.puzzles.map(\.proof))

        // The first committed position stays saved when the engine changes.
        // Buffered proofs from the old session must not reach SQLite.
        let interrupted = store("disconnect")
        await #expect(throws: CancellationError.self) {
            try await interrupted.generate(source: source, rows: rows, engine: engine) { _ in
                engine.disconnect()
            }
        }
        let stopped = try await interrupted.load()
        #expect(stopped.checked.count == 1)
        try await engine.connect(URL(fileURLWithPath: #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])))

        let restart = store("restart")
        let page = Array(rows.prefix(3))
        let paused = Task {
            try await restart.generate(source: source, rows: page, engine: engine) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await paused.value }
        let partial = try await restart.load()
        #expect(partial.checked.count == 1)
        let resumed = try await restart.generate(source: source, rows: page, engine: engine) { _ in }
        let deck = try await restart.load()
        #expect(resumed.examined == 3 && deck.checked.count == 6 && deck.puzzles.count == 3)
        let again = try await restart.generate(source: source, rows: page, engine: engine) { _ in }
        #expect(again.examined == 0 && again.linked == 0 && again.added == 0)
    }
    #endif
}

extension ReferencePuzzleTests {
    @Test(arguments: [false, true])
    func unfamiliarReferenceTranspositionAndRetirement(_ retry: Bool) async throws {
        let (candidate, puzzle) = try fixture()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("proofs"))
        let imported = UnfamiliarExample(puzzle: puzzle, skills: [.mate], attack: nil, rating: 1234, game: "lichess/abcdefgh")
        try await store.cache(imported)
        let personal = try ReferenceExposure(games: [], practice: Practice())
        let focus = ExampleFocus(games: [], analyses: [:], practice: Practice())
        var linked = personal
        linked.linkedGames.insert("lichess/abcdefgh")
        #expect(try await store.exampleSummary(excluding: linked).available.isEmpty)
        #expect(try await store.exampleSummary(excluding: personal, range: 1250...1600).available.isEmpty)
        let pgn = "[Event \"Synthetic\"]\n\n1.f3 e5 2.g4 Qh4# 0-1"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let familiar = try ReferenceExposure(games: [LibraryGame(game: game, side: .black, imported: .now)], practice: Practice())
        #expect(try await store.exampleSummary(excluding: familiar).available.isEmpty)
        try await store.finish(candidate, puzzle: puzzle)
        let collection = UnfamiliarExample(puzzle: puzzle, skills: [.mate], attack: nil, rating: nil, game: nil)
        try await store.cache(collection, collection: puzzle.id)
        #expect(try await store.exampleSummary(excluding: linked).available.isEmpty)
        #expect(try await store.exampleSummary(excluding: personal, source: .lichess).available.isEmpty)
        #expect(try await store.exampleSummary(excluding: personal).available == [.mate: 1])
        let id = UUID()
        let opened = try await store.invite(.mate, focus: focus, excluding: personal, source: .collection,
                                            range: 1000...1600, turnID: id)
        let turn = try #require(opened)
        #expect(try await store.exampleSummary().available.isEmpty)
        #expect(try await store.exampleResults().results.isEmpty)
        let alternative = try #require(puzzle.board.parse("a7a5"))
        var result = Assessment(best: alternative.uci, bestLine: [alternative.uci], playedLine: [alternative.uci],
                                verdict: "Fixture", detail: "", stable: true, grade: .sound)
        result.comparisonBudgets = MixedSearch.budgets
        result.scores = MatchedScores(earlyBest: 1500, earlyPlayed: 1500, best: 1500, played: 1500, agreed: true)
        if retry {
            let wrong = try #require(puzzle.board.parse("b8c6"))
            try await store.submitDailyReference(id, move: wrong)
            _ = try await store.answerExample(turn, move: wrong, result: nil)
        }
        try await store.submitDailyReference(id, move: alternative)
        let response = try await store.answerExample(turn, move: alternative, result: result, retry: retry)
        #expect(response.retired && response.due == nil)
        #expect(try await store.load().ready().isEmpty)
        #expect(try await store.load().blindGrades.isEmpty)
        let solved = retry ? 0 : 1
        #expect(try await store.exampleResults().results[.mate]?.solved == solved)
        var practice = Practice()
        practice.daily = DailySession(minutes: 10, count: 1, samples: false, seed: 1)
        practice.daily?.current = .reference(id)
        practice.daily?.slot = DailySlot(kind: .reference, due: false, reason: "Example")
        practice.closeDailyTurn(completed: true, finish: true, now: .now)
        let summary = await practice.dailySummary(games: [:], analyses: [:], shownReferences: [id], store: store)
        #expect(summary.sound == solved && summary.graded == 1 && summary.ungraded.isEmpty)
        #expect(summary.highlights.isEmpty)
        await #expect(throws: LabError.self) { try await store.answerExample(turn, move: nil, result: nil) }
    }
}
