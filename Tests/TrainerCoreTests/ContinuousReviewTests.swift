import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct ContinuousReviewTests {
    private func game(_ moves: String, name: String = "Board", side: BoardPerspective = .white,
                      imported: Date = .distantPast) throws -> LibraryGame {
        let bytes = Data("[Event \"\(name)\"]\n\n\(moves) 1-0".utf8)
        return LibraryGame(game: try #require(PGN.parse(bytes).games.first), side: side, imported: imported)
    }

    private func submit(_ library: Library) throws -> Exercise {
        let exercise = try #require(library.practice.active?.current)
        let decision = try #require(Decision(exercise, library: library.gamesByID))
        library.displayExercise(exercise, rate: 0)
        #expect(library.edit { practice in
            practice.submit(decision.example, library: library.gamesByID, decisionSeconds: 10_000)
        })
        #expect(library.practice.answer?.exercise == exercise)
        return exercise
    }

    private func blackAnalysis(_ item: LibraryGame) throws -> GameAnalysis {
        var job = try confirmedPracticeAnalysis(item, at: 3)
        let move = item.game.moves[5].uci
        try job.record(GameReportTests().move(played: move, best: move, before: 1100, after: 1100), at: 5, in: item)
        return job
    }

    @Test(arguments: [ReviewPool.personal, ReviewPool.saved, nil])
    func firstHintUsesTheConfirmedPieceInTimedAndUnlimitedPractice(_ pool: ReviewPool?) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let item = try game("1.e4 e5 2.Nf3 Nc6 3.Bb5")
        let exercise = Exercise.game(item.id, 2)
        let now = Date.now
        library.confirmImport([item])
        if pool == .saved {
            library.edit { $0.scheduleReview(exercise, days: 1, now: now.addingTimeInterval(-172800)) }
        }
        func start() async -> Bool {
            if let pool { return await library.beginUnlimited(pool) }
            return await library.begin(personal: true, minutes: 5)
        }
        let schedule = library.practice.schedule
        #expect(await !start())
        #expect(library.practice.active == nil && library.practice.schedule == schedule)
        var job = GameAnalysis(item)
        let review = GameReportTests().move(played: "g1f3", best: "b1c3", before: 1100, after: 1050)
        try job.record(review, at: 2, in: item)
        library.checkpoint([job])
        try #require(await start())
        try #require(library.practice.active?.current == exercise)
        #expect(library.practice.attempts.isEmpty && library.practice.schedule == schedule)
        try #require(library.edit {
            $0.requestHint(for: exercise, expectedPly: 0, library: library.games, analyses: library.analyses, now: now)
        })
        let board = item.game.positions[2]
        let best = try #require(board.parse("b1c3"))
        #expect(library.practice.active?.retry?.hintSquare(from: board) == best.from)
        #expect(library.practice.answer?.hint == best.uci && library.practice.answer?.score == .miss)
        #expect(library.practice.attempts.count == 1 && library.practice.dueDate(exercise) == now.addingTimeInterval(86400))
    }

    @Test func samplesContinueWithoutChangingTimedPaceOrFirstAnswers() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        #expect(await library.beginUnlimited(.samples))
        #expect(library.practice.active?.minutes == 0)
        for i in 0..<(Sample.all.count * 3) {
            if library.practice.active?.needsMore == true {
                let last = library.practice.active?.items.last
                #expect(await library.continueUnlimited())
                #expect(library.practice.active?.current != last)
            }
            #expect(library.practice.active?.reviewed == i)
            #expect(library.practice.active?.unscored == (i >= Sample.all.count))
            _ = try submit(library)
            library.edit { $0.advance(seconds: 1_000) }
        }
        #expect(library.practice.attempts.count == Sample.all.count)
        #expect(Set(library.practice.attempts.map(\.exercise)).count == Sample.all.count)
        #expect(library.practice.attempts.allSatisfy { $0.activeSeconds == nil })
        #expect(library.practice.pace(personal: false) == 100)
        #expect(library.practice.measurements?.records.filter(\.retry).count == 2 * Sample.all.count)
        library.edit { $0.finishUnlimited() }
        #expect(library.practice.active?.needsMore == false)
        #expect(await !library.continueUnlimited())
    }

    @Test func savedEarlyHintAndCorrectionSurviveReopenWithoutChangingTheDueCard() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("practice.sqlite")
        let library = Library()
        await library.open(file: file)
        let due = Exercise.sample("sample-01"), early = Exercise.sample("sample-02")
        library.edit {
            $0.scheduleReview(due, days: 1, now: .now.addingTimeInterval(-100_000))
            $0.scheduleReview(early, days: 3)
        }
        let earlyDate = try #require(library.practice.dueDate(early))
        #expect(await library.beginUnlimited(.saved))
        #expect(library.practice.active?.items == [due])
        _ = try submit(library)
        let first = try #require(library.practice.answer)
        let move = try #require(first.uci)
        let result = Assessment(best: move, bestLine: [move], playedLine: [move], verdict: "Checked",
                                detail: "", stable: true, grade: .sound)
        library.edit { $0.record(result, for: first.id, library: []) }
        let newDue = try #require(library.practice.dueDate(due))
        #expect(newDue > .now)
        library.edit { $0.advance() }
        #expect(await library.continueUnlimited())
        #expect(library.practice.active?.current == early && library.practice.active?.unscored == true)
        library.displayExercise(early, rate: 100, draw: 0)
        library.edit { $0.requestHint(for: early, expectedPly: 0, library: [], analyses: [:]) }
        let replay = try #require(library.practice.answer)
        #expect(replay.hint != nil && library.practice.active?.retry != nil)
        #expect(library.practice.attempts.count == 1)

        let reopened = Library()
        await reopened.open(file: file)
        #expect(reopened.ready && reopened.problem == nil)
        #expect(reopened.practice.answer == replay && reopened.practice.active?.reviewed == 1)
        let expected = try #require(Decision(early, library: [])?.example)
        reopened.edit { $0.playRetry(expected, attempt: replay.id, expectedPly: 0, library: []) }
        #expect(reopened.practice.active?.retry?.outcome == .matched)
        reopened.edit { $0.advance() }
        #expect(await reopened.continueUnlimited())
        #expect(reopened.practice.active?.unscored == true)
        let item = try #require(reopened.practice.active?.current)
        reopened.displayExercise(item, rate: 100, draw: 0)
        _ = try submit(reopened)
        #expect(reopened.practice.confidencePrompt == nil)
        let current = try #require(reopened.practice.answer)
        let uci = try #require(current.uci)
        reopened.edit {
            $0.record(Assessment(best: uci, bestLine: [uci], playedLine: [uci], verdict: "Checked",
                                 detail: "", stable: true, grade: .miss), for: current.id, library: [])
        }
        #expect(reopened.practice.answer?.assessment != nil)
        reopened.edit { $0.finishUnlimited() }
        #expect(reopened.practice.active?.reviewed == 3 && reopened.practice.active?.current == nil)
        #expect(reopened.practice.attempts.count == 1 && reopened.practice.attempts.first?.id == first.id)
        #expect(reopened.practice.dueDate(early) == earlyDate)
        #expect(reopened.practice.dueDate(due) == newDue)
    }

    @Test func personalBoardsRespectSideAndFreshTranspositionsAcrossPages() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let line = "1.e4 e5 2.Nf3 Nc6 3.Bb5 a6"
        let first = try game(line, side: .black)
        let copy = try game(line, name: "Transposition", side: .black, imported: .now)
        library.confirmImport([first, copy])
        library.checkpoint(try [first, copy].map(blackAnalysis))
        let early = Exercise.game(first.id, 3)
        library.edit { $0.scheduleReview(early, days: 7) }
        #expect(await library.beginUnlimited(.personal))
        #expect(library.practice.active?.items.count == 1)
        let selected = try submit(library)
        #expect(selected.sourcePly == 5)
        #expect(Decision(selected, library: library.gamesByID)?.position.turn == .black)
        library.edit { $0.advance() }
        #expect(await library.continueUnlimited())
        #expect(library.practice.active?.unscored == true)
        #expect(library.practice.active?.current?.sourcePly == 5)
        library.edit { $0.finish(); $0.scheduleReview(early, days: nil) }
        #expect(await library.beginUnlimited(.personal))
        #expect(library.practice.active?.current?.sourcePly == 3)
        #expect(library.practice.active?.unscored == false)
    }

    @Test func oneGameAvoidsImmediateRepeatsAndGradesOnlyTheFirstPass() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let item = try game("1.e4 e5 2.Nf3 Nc6 3.Bb5 a6", side: .black)
        library.confirmImport([item])
        library.checkpoint([try blackAnalysis(item)])
        #expect(await library.beginUnlimited(.personal))
        var last: Exercise?
        for i in 0..<10 {
            if i > 0 { #expect(await library.continueUnlimited()) }
            #expect(library.practice.active?.unscored == (i >= 2))
            let current = try submit(library)
            #expect(current != last)
            last = current
            library.edit { $0.advance() }
        }
        #expect(library.practice.attempts.count == 2)
    }

    @Test func savedReviewPagesSkipRecognizedAndRepeatedBoards() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        var games = [LibraryGame]()
        for white in ["a3", "b3", "c3", "d3", "e3", "h3"] {
            for black in ["a6", "b6", "c6", "d6", "e6"] {
                games.append(try game("1.\(white) \(black) 2.Nf3"))
            }
        }
        games.append(try game("1.a3 a6 2.Nf3", name: "Transposition"))
        library.confirmImport(games)
        library.checkpoint(try games.map { try confirmedPracticeAnalysis($0) })
        library.edit { practice in
            for item in games {
                practice.scheduleReview(.game(item.id, 2), days: 1, now: .now.addingTimeInterval(-100_000))
            }
        }
        #expect(await library.beginUnlimited(.saved))
        #expect(library.practice.active?.items.count == 24)
        var seen = Set<String>()
        for i in 0..<30 {
            if library.practice.active?.needsMore == true { #expect(await library.continueUnlimited()) }
            let exercise = try #require(library.practice.active?.current)
            let key = try #require(exercise.practiceKey(in: library.gamesByID))
            #expect(seen.insert(key).inserted)
            #expect(library.practice.active?.unscored == false)
            if i == 0 {
                library.displayExercise(exercise)
                library.edit { $0.replaceRemembered(library: games, analyses: library.analyses) }
            } else {
                _ = try submit(library)
                library.edit { $0.advance() }
            }
        }
        #expect(await library.continueUnlimited())
        #expect(library.practice.active?.unscored == true && library.practice.active?.reviewed == 29)
        #expect(library.practice.attempts.count == 29)
    }

    @Test func cancelledOrIneligibleSelectionCannotReplaceASession() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let fresh = try game("1.e4 e5 2.Nf3", imported: .now)
        library.confirmImport([fresh])
        #expect(await !library.beginUnlimited(.saved))
        let exercise = Exercise.game(fresh.id, 2)
        library.edit { $0.scheduleReview(exercise, days: 1) }
        let due = try #require(library.practice.dueDate(exercise))
        #expect(await !library.beginUnlimited(.saved))
        library.checkpoint([try confirmedPracticeAnalysis(fresh)])
        #expect(await library.beginUnlimited(.saved))
        #expect(library.practice.active?.current == exercise)
        #expect(library.practice.active?.unscored == true)
        library.edit {
            $0.requestHint(for: exercise, expectedPly: 0, library: library.games, analyses: library.analyses)
        }
        #expect(library.practice.answer?.hint == fresh.game.moves[2].uci && library.practice.attempts.isEmpty)
        library.edit { $0.finish() }
        #expect(library.practice.dueDate(exercise) == due)
        #expect(await !library.beginUnlimited(.personal))
        let cancelled = Task { await library.beginUnlimited(.samples) }
        cancelled.cancel()
        #expect(await !cancelled.value)
        #expect(library.practice.active == nil && library.busy == nil)
        #expect(await library.begin(personal: false, minutes: 5))
        let original = library.practice.active?.current
        #expect(await !library.beginUnlimited(.samples))
        #expect(await !library.continueUnlimited())
        #expect(library.practice.active?.current == original && library.practice.active?.minutes == 5)
    }
}
