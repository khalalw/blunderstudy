import Foundation
import Testing
@testable import TrainerCore

struct SchedulingTests {
    private let key = Exercise.sample("sample-01")
    private let start = Date(timeIntervalSince1970: 1_740_000_000)

    private func play(_ practice: inout Practice, at date: Date, grade: Assessment.Grade?,
                      disputed: Bool = false, stable: Bool = true) throws {
        practice.finish()
        practice.start(items: [key], minutes: 10)
        let decision = try #require(Decision(key, library: []))
        let move = try #require(decision.position.legalMoves.first { $0 != decision.example })
        practice.submit(move, library: [], now: date)
        let answer = try #require(practice.answer)
        let best = decision.example.uci
        let result = Assessment(best: best, bestLine: [best], playedLine: [move.uci], verdict: "Fixture",
                                detail: "", stable: stable, grade: grade)
        practice.record(result, for: answer.id, library: [], disputed: disputed)
        practice.record(result, for: answer.id, library: [], disputed: disputed)
    }

    @Test func adaptiveReviewsSurviveRestartAndAcceptAlternatives() throws {
        var p = Practice()
        try play(&p, at: start, grade: .sound)
        #expect(p.reviewList.isEmpty)
        try play(&p, at: start, grade: .miss)
        let tomorrow = start.addingTimeInterval(86400)
        #expect(p.dueDate(key) == tomorrow)
        #expect(p.schedule[key]?.card?.reps == 1)
        p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
        try play(&p, at: start.addingTimeInterval(60), grade: .sound)
        #expect(p.dueDate(key) == tomorrow)
        try play(&p, at: tomorrow, grade: .sound)
        let later = try #require(p.dueDate(key))
        #expect(later > tomorrow)
        #expect(p.schedule[key]?.card?.reps == 2)
        try play(&p, at: later, grade: .miss)
        #expect(p.dueDate(key) == later.addingTimeInterval(86400))
        #expect(p.schedule[key]?.card?.reps == 3)
        p.scheduleReview(key, days: nil)
        #expect(p.dueDate(key) == nil)
    }

    @Test func dueCountUsesSavedDatesEvenForRecentGames() async throws {
        let game = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: start)
        let analyses = try confirmedPracticeAnalyses([item])
        var practice = Practice()
        practice.scheduleReview(.game(item.id, 2), days: 1, now: start)
        practice.scheduleReview(key, days: 1, now: start)
        func reviews(_ now: Date) async -> DueReviews {
            await practice.dueReviews(games: [item], analyses: analyses, linked: [], now: now)
        }
        #expect(await reviews(start.addingTimeInterval(86399)).count == 0)
        let tomorrow = start.addingTimeInterval(86400)
        let due = await reviews(tomorrow)
        #expect(Set(due.decisions) == [key, .game(item.id, 2)])
        #expect(due.decisions == practice.availableReviews(in: [item], analyses: analyses, now: tomorrow, dueOnly: true))
        practice.scheduleReview(key, days: 3, now: tomorrow)
        #expect(await reviews(tomorrow).decisions == [.game(item.id, 2)])
        practice.scheduleReview(.game(item.id, 2), days: nil)
        #expect(await reviews(tomorrow).count == 0)
        #expect(practice.active == nil && practice.attempts.isEmpty)
    }

    @MainActor @Test func practiceChangesIgnoreAnalysisOnlyCheckpoints() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: start)
        library.games = [item]
        let initial = library.practiceChangeNumber
        library.checkpoint([GameAnalysis(item)])
        #expect(library.practiceChangeNumber == initial)
        try #require(library.edit { $0.scheduleReview(key, days: 1, now: start) })
        #expect(library.practiceChangeNumber == initial + 1)
    }

    @Test func dueOnlyReviewsResumeAndRecognizedCardsStayDue() throws {
        var practice = Practice()
        let second = Exercise.sample("sample-02")
        let due = start.addingTimeInterval(86400)
        practice.scheduleReview(key, days: 1, now: start)
        practice.scheduleReview(second, days: 1, now: start)
        practice.scheduleReview(.sample("sample-03"), days: 2, now: start)
        #expect(practice.startDueReviews(minutes: 0, games: [], analyses: [:], now: start) == false)
        #expect(practice.active == nil)
        try #require(practice.startDueReviews(minutes: 0, games: [], analyses: [:], now: due) == true)
        practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        #expect(practice.active?.reviewsOnly == true && practice.active?.items == [key, second])
        try #require(practice.replaceRemembered(library: [], analyses: [:], now: due) == true)
        #expect(practice.active?.current == second && practice.active?.items == [second])
        try #require(practice.replaceRemembered(library: [], analyses: [:], now: due) == true)
        #expect(practice.active?.items.isEmpty == true && practice.active?.needsMore == false)
        #expect(practice.validSession(in: []) && practice.attempts.isEmpty)
        #expect(practice.dueDate(key) == due && practice.dueDate(second) == due)
    }

    @Test func dueSetSkipsDuplicateBoardsAndDropsLaterRescheduledCards() throws {
        let games = try ["1.e4 e5 2.Nf3 1-0", "1.e4 e5 2.Bc4 0-1"].map { pgn in
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            return LibraryGame(game: game, side: .white, imported: .distantPast)
        }
        let first = Exercise.game(games[0].id, 2)
        let sameBoard = Exercise.game(games[1].id, 2)
        let removed = Exercise.sample("sample-02")
        var practice = Practice()
        for (index, exercise) in [first, sameBoard, key, removed].enumerated() {
            practice.scheduleReview(exercise, days: index + 1, now: start)
        }
        let now = start.addingTimeInterval(5 * 86400)
        let analyses = try confirmedPracticeAnalyses(games)
        try #require(practice.startDueReviews(minutes: 0, games: games, analyses: analyses, now: now) == true)
        #expect(practice.active?.items == [first, key, removed])
        practice.scheduleReview(key, days: 1, now: now)
        practice.scheduleReview(removed, days: nil, now: now)
        #expect(practice.active?.items == [first])
        #expect(practice.due(at: now) == [first, sameBoard])
    }

    @Test func timedDueReviewsRespectCapacityAndCannotReplaceExistingWork() throws {
        var practice = Practice()
        let due = start.addingTimeInterval(86400)
        for sample in Sample.all { practice.scheduleReview(.sample(sample.id), days: 1, now: start) }
        try #require(practice.startDueReviews(minutes: 5, games: [], analyses: [:], now: due) == true)
        let timed = try #require(practice.active)
        #expect(timed.reviewsOnly && timed.items.count == practice.capacity(minutes: 5, personal: true))
        #expect(practice.startDueReviews(minutes: 0, games: [], analyses: [:], now: due) == false)
        #expect(practice.active?.observationID == timed.observationID)
        practice.finish()
        practice.daily = DailySession(minutes: 5, count: 1, samples: true, seed: 7)
        #expect(practice.startDueReviews(minutes: 5, games: [], analyses: [:], now: due) == false)
        #expect(practice.active == nil && practice.daily != nil)
        practice.daily = nil
        let seed = LabExercise(source: .study("Promotion"), line: try LabLine(start: Position(
            fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1")), goal: .win, evidence: EndgameTables.catalog)
        let run = LabRun(seed: seed, selection: .fresh, now: due)
        practice.editLab { $0.current = run }
        try #require(practice.startDueReviews(minutes: 5, games: [], analyses: [:], now: due) == true)
        #expect(practice.active?.reviewsOnly == true && practice.lab.current == run)
    }

    @Test func preserveDueDateAndManualOverride() throws {
        var p = Practice()
        p.scheduleReview(key, days: 3, now: start)
        let due = start.addingTimeInterval(3 * 86400)
        try play(&p, at: due, grade: nil)
        try play(&p, at: due, grade: .miss, disputed: true)
        try play(&p, at: due, grade: .miss, stable: false)
        #expect(p.dueDate(key) == due)
        let move = try #require(Decision(key, library: [])?.example)
        p.finish()
        p.start(items: [key], minutes: 10)
        p.submit(move, library: [], now: due)
        let answer = try #require(p.answer)
        p.scheduleReview(key, days: 14, now: due)
        let result = Assessment(best: move.uci, bestLine: [move.uci], playedLine: [move.uci],
                                verdict: "Fixture", detail: "", stable: true, grade: .sound)
        p.record(result, for: answer.id, library: [])
        #expect(p.dueDate(key) == due.addingTimeInterval(14 * 86400))
    }

    @Test func legacyRemindersAndCancelledRetries() throws {
        var p = Practice()
        let move = try #require(Decision(key, library: [])?.example)
        p.start(items: [key], minutes: 10)
        p.submit(move, library: [], now: start)
        p.scheduleReview(key, days: 7, now: start)
        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
        legacy.removeValue(forKey: "reminders")
        p = try JSONDecoder().decode(Practice.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(p.active?.reviewsOnly == false)
        p.finish()
        p.start(items: [key], minutes: 10)
        p.submit(move, library: [], now: start.addingTimeInterval(500))
        p.advance()
        #expect(p.dueDate(key) == start.addingTimeInterval(7 * 86400))
    }
}

extension SchedulingTests {
    @Test func recognizingAnAnswerDoesNotGradeIt() throws {
        var p = Practice()
        p.scheduleReview(key, days: 1, now: start)
        p.start(items: [key], minutes: 10)
        let changed = p.replaceRemembered(library: [], analyses: [:], now: start.addingTimeInterval(86400))
        #expect(changed)
        #expect(p.active?.current != key && p.attempts.isEmpty)
        #expect(p.dueDate(key) == start.addingTimeInterval(86400))
    }

    @MainActor @Test func repeatedPositionCannotBypassFutureReview() async throws {
        let lib = Library()
        lib.useTemporaryLibrary()
        for name in ["One", "Two"] {
            let data = Data("[Event \"\(name)\"]\n\n1.e4 e5 2.Nf3 1-0".utf8)
            let game = try #require(PGN.parse(data).games.first)
            lib.confirmImport([LibraryGame(game: game, side: .white, imported: name == "One" ? .distantPast : .now)])
        }
        lib.checkpoint(try lib.games.map { try confirmedPracticeAnalysis($0) })
        #expect(await lib.hasPersonalPractice())
        let exercise = Exercise.game(try #require(lib.games.first).id, 2)
        lib.edit { $0.scheduleReview(exercise, days: 1) }
        let available = await lib.hasPersonalPractice()
        #expect(!available)
        #expect(lib.practice.queue(personal: true, library: lib.games, minutes: 10,
                                   now: .now.addingTimeInterval(86401), analyses: lib.analyses) == [exercise])
    }
}

extension SchedulingTests {
    private func source(imported: Date, originalMiss: Bool = true) throws -> (LibraryGame, [String: GameAnalysis]) {
        let data = Data("""
        [EndDate "2025.02.19"]
        [EndTime "21:20:00"]
        [Timezone "UTC"]

        1.f3 e5 2.g4 Qh4# 0-1
        """.utf8)
        let game = try #require(PGN.parse(data).games.first)
        #expect(game.playedAt == start)
        let item = LibraryGame(game: game, side: .white, imported: imported)
        let original = GameReportTests().move(played: "f2f3", best: "e2e4", before: 1100, after: originalMiss ? 800 : 1050)
        var analysis = GameAnalysis(item)
        try analysis.record(original, at: 0, in: item)
        return (item, [item.id: analysis])
    }

    @Test(arguments: [-1, 0, 172_800, 172_801])
    func correctAnswerNearFinishImportOrReview(_ seconds: Int) throws {
        let later = start.addingTimeInterval(30 * 86400)
        for sourceDate in ["finish", "import", "review"] {
            let (item, jobs) = try source(imported: sourceDate == "import" ? later : .distantPast)
            let exercise = Exercise.game(item.id, 0)
            let board = item.game.positions[0]
            let best = try #require(board.parse("e4"))
            let submitted = (sourceDate == "finish" ? start : later).addingTimeInterval(Double(seconds))
            var p = Practice()
            if sourceDate == "review" {
                // Seeing the solution again opens a new 48-hour window, even
                // after quitting and reopening a game first seen a month ago.
                p.measurements = ObservationLog()
                p.measurements?.reveal(exercise, board: board, at: start)
                p.measurements?.reveal(exercise, board: board, at: later)
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: dir) }
                let file = dir.appendingPathComponent("Review.sqlite")
                try LocalStore(file: file).save(adding: [item.record], practice: JSONEncoder().encode(p), revision: 0)
                p = try #require(LocalStore(file: file).snapshot(recover: true).practice)
            }
            p.start(items: [exercise], minutes: 5)
            let accepted = p.submit(best, library: [item], analyses: jobs, now: submitted)
            #expect(accepted && p.answer?.score == .sound)
            #expect(jobs[item.id]?.results[0]?.assessment.grade == .miss)
            if (0...172_800).contains(seconds) {
                let due = submitted.addingTimeInterval(3 * 86400)
                let reminder = try #require(p.schedule[exercise])
                #expect(!reminder.manual && reminder.due == due)
                #expect(reminder.card?.due == due && reminder.card?.scheduledDays == 3 && reminder.card?.reps == 1)
                #expect(p.answer?.wasDueReview != true && p.answer?.due == due)
                p = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(p))
                #expect(p.due(at: due.addingTimeInterval(-1)).isEmpty && p.due(at: due) == [exercise])
            } else {
                #expect(p.reviewList.isEmpty)
            }
        }
    }

    @Test func lateVerificationUsesSubmissionAndIgnoresThisPromptsFeedback() throws {
        let (item, jobs) = try source(imported: start)
        let exercise = Exercise.game(item.id, 0)
        let board = item.game.positions[0]
        let move = try #require(board.parse("d4"))
        let answer = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: [move.uci],
                                verdict: "Good alternative", detail: "", stable: true, grade: .sound)
        let submitted = start.addingTimeInterval(30 * 86400)
        let viewed = submitted.addingTimeInterval(-30)
        var p = Practice()
        p.measurements = ObservationLog()
        p.measurements?.reveal(.game(item.id, 2), board: item.game.positions[2], at: viewed)
        p.start(items: [exercise], minutes: 5)
        p.trackChanges(from: Practice(), games: [item], analyses: jobs, now: viewed)
        let index = try #require(p.currentObservation)
        p.display(index, position: board, games: [item], now: viewed, rate: 0, draw: 0)
        p.sawDecision(exercise, session: nil, now: viewed)
        let old = p
        p.submit(move, library: [item], analyses: jobs, now: submitted)
        p.trackChanges(from: old, games: [item], analyses: jobs, now: submitted)
        let id = try #require(p.answer?.id)
        p.measurements?.mark(index, .feedback, at: submitted)
        p.record(answer, for: id, library: [item], analyses: jobs)
        #expect(p.answer?.score == .sound && p.reviewList.isEmpty)

        // That same feedback is a real previous review on a later attempt.
        let first = try #require(p.answer)
        let later = submitted.addingTimeInterval(60)
        p.finish()
        p.start(items: [exercise], minutes: 5)
        p.submit(move, library: [item], analyses: jobs, now: later)
        let second = try #require(p.answer?.id)
        p.record(answer, for: second, library: [item], analyses: jobs)
        #expect(p.dueDate(exercise) == later.addingTimeInterval(3 * 86400))
        #expect(p.attempts.first == first && p.attempts.count == 2)
    }

    @Test func earlyCorrectionKeepsExistingDatesAndSoundOriginalsStayUnscheduled() throws {
        for miss in [true, false] {
            let (item, jobs) = try source(imported: start, originalMiss: miss)
            let exercise = Exercise.game(item.id, 0)
            let move = try #require(item.game.positions[0].parse("e4"))
            var p = Practice()
            if miss { p.scheduleReview(exercise, days: 7, now: start) }
            let before = p.dueDate(exercise)
            p.start(items: [exercise], minutes: 5)
            p.submit(move, library: [item], analyses: jobs, now: start)
            #expect(p.answer?.score == .sound && p.dueDate(exercise) == before)
            #expect(p.schedule[exercise]?.card == nil)
        }
    }
}
