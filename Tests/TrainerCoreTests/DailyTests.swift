import Foundation
import Testing
@testable import TrainerCore

struct DailyTests {
    struct Seed: RandomNumberGenerator {
        var value: UInt64 = 42
        mutating func next() -> UInt64 {
            value = value &* 6364136223846793005 &+ 1442695040888963407
            return value
        }
    }

    @Test func budgetPaceAndResume() throws {
        var practice = Practice()
        #expect([1, 5, 10, 15, 30, 45, 23].map { practice.capacity(minutes: $0, personal: true) }
                == [1, 3, 6, 9, 18, 27, 13])
        let queue = practice.queue(personal: false, library: [], minutes: 10)
        practice.start(items: queue, minutes: 10)
        for exercise in queue.prefix(3) {
            let decision = try #require(Decision(exercise, library: []))
            practice.addTime(25)
            practice = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
            practice.submit(decision.example, library: [])
            practice.advance(seconds: 35)
        }
        #expect(practice.pace(personal: false) == 60)
        #expect(practice.capacity(minutes: 10, personal: false) == 10)
        #expect(practice.pace(personal: true) == 100)
        let exercise = try #require(practice.active?.current)
        let decision = try #require(Decision(exercise, library: []))
        practice.addTime(415)
        #expect(practice.active?.current == exercise)
        practice.submit(decision.example, library: [])
        practice.advance(seconds: 1)
        #expect(practice.active?.current == nil)
        #expect(practice.attempts.count == 4 && practice.active?.items.count == 4)
    }

    @Test func seededShortSetsHonorReviewsAndDuplicateBoards() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let games = try ["e4 e5", "e4 e5", "d4 d5", "c4 e5", "b3 c5", "a3 a5"].enumerated().map { i, moves in
            let bytes = Data("[Event \"Fixture \(i)\"]\n\n1.\(moves) 2.Nf3 1-0".utf8)
            let game = try #require(PGN.parse(bytes).games.first)
            return LibraryGame(game: game, side: .white, imported: now.addingTimeInterval(-200000))
        }
        var practice = Practice()
        let due = Exercise.game(games[3].id, 2)
        practice.scheduleReview(due, days: 1, now: now.addingTimeInterval(-86400))
        practice.scheduleReview(.game(games[0].id, 2), days: 1, now: now)
        let analyses = try confirmedPracticeAnalyses(games)
        func make(_ minutes: Int) -> [Exercise] {
            var seed = Seed()
            return practice.queue(personal: true, library: games, minutes: minutes, now: now, analyses: analyses, using: &seed)
        }
        #expect(make(1) == [due])
        let set = make(5)
        #expect(set.count == 3 && set.contains(due) && set == make(5))
        #expect(!set.contains(.game(games[1].id, 2)))
        #expect(make(45).count == 4)
    }
}

extension DailyTests {
    @MainActor @Test func todayEstimatesOnlyObservedPaceAndSelectedWork() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let initial = try #require(await library.todayPlan(minutes: 30, unlimited: false, samples: true))
        #expect(initial.estimatedMinutes == nil)
        try #require(await library.beginToday(initial))
        // A 100-second median is a real observation here, even though it equals the fallback.
        for seconds in [60.0, 100.0, 110.0] {
            let item = try #require(library.practice.active?.current)
            let move = try #require(Decision(item, library: [])?.example)
            try #require(library.edit {
                $0.submit(move, library: [])
                $0.advance(seconds: seconds)
            })
        }
        library.edit { $0.finish() }
        let timed = try #require(await library.todayPlan(minutes: 30, unlimited: false, samples: true))
        #expect(timed.count == Sample.all.count)
        #expect(timed.estimatedMinutes == 20)
        let unlimited = try #require(await library.todayPlan(minutes: 30, unlimited: true, samples: true))
        #expect(unlimited.estimatedMinutes == nil)
        #expect(library.practice.observedPace(personal: true) == nil)
    }

    @MainActor @Test func previewRespectsDurationSourceAndExistingSession() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(PracticeTests().bytes).games.first)
        let entry = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([entry])
        let exercise = Exercise.game(entry.id, 2)
        library.edit { $0.scheduleReview(exercise, days: 1, now: Date.now.addingTimeInterval(-100_000)) }
        let due = library.practice.dueDate(exercise)
        for unlimited in [false, true] {
            let waiting = try #require(await library.todayPlan(minutes: 10, unlimited: unlimited, samples: false))
            #expect(!waiting.personal && waiting.due == 0)
            #expect(library.practice.dueDate(exercise) == due)
        }
        library.checkpoint([try confirmedPracticeAnalysis(entry)])
        let revision = library.changeNumber
        let samples = try #require(await library.todayPlan(minutes: 5, unlimited: false, samples: true))
        #expect(!samples.personal && samples.count == 3 && samples.due == 0)
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: false))
        #expect(plan.personal && !plan.unlimited && plan.minutes == 10)
        #expect(plan.count == 1 && plan.due == 1)
        #expect(library.changeNumber == revision && library.practice.active == nil)
        #expect(library.practice.measurements == nil && library.practice.attempts.isEmpty)
        #expect(await library.beginToday(plan))
        #expect(library.practice.active?.current == exercise)
        #expect(library.practice.active?.minutes == 10)
        #expect(library.practice.dueDate(exercise) == due)
        #expect(library.practice.measurements?.records.count == 1)
        #expect(await !library.beginToday(samples))
        #expect(await library.todayPlan(minutes: 10, unlimited: false, samples: false) == nil)
        #expect(library.practice.active?.current == exercise)
    }

    @MainActor @Test func todayRechecksChangesWithoutSwitchingPoolsOrSpendingNovelty() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(PracticeTests().bytes).games.first)
        let entry = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([entry])
        library.checkpoint([try confirmedPracticeAnalysis(entry, at: 6)])
        let original = try #require(await library.todayPlan(minutes: 5, unlimited: false, samples: false))
        #expect(original.personal && original.due == 0)
        let due = Exercise.game(entry.id, 6)
        library.edit { $0.scheduleReview(due, days: 1, now: Date.now.addingTimeInterval(-100_000)) }
        #expect(await library.beginToday(original))
        #expect(library.practice.active?.current == due)
        library.edit { $0.finish() }
        let next = try #require(await library.todayPlan(minutes: 5, unlimited: true, samples: false))
        #expect(next.unlimited && next.personal && next.due == 1)
        library.remove(entry)
        let revision = library.changeNumber
        #expect(await !library.beginToday(next))
        #expect(library.changeNumber == revision && library.practice.active == nil && library.busy == nil)
        let samples = try #require(await library.todayPlan(minutes: 5, unlimited: true, samples: false))
        #expect(samples.unlimited && !samples.personal && samples.count == Sample.all.count)
        #expect(await library.beginToday(samples))
        #expect(library.practice.active?.items == samples.set?.items)
        #expect(library.practice.active?.unlimited == true && library.practice.active?.minutes == 0)
    }

    @MainActor @Test func cancelledPreviewAndStartLeavePracticeUntouched() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let plan = try #require(await library.todayPlan(minutes: 5, unlimited: false, samples: false))
        let revision = library.changeNumber
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(await library.todayPlan(minutes: 5, unlimited: false, samples: false) == nil)
            #expect(await !library.beginToday(plan))
        }
        await task.value
        #expect(library.changeNumber == revision && library.practice.active == nil && library.busy == nil)
    }

    @Test func equalDueTimesAndNeverAttemptedReminders() {
        let now = Date.now
        var practice = Practice()
        let cards = Sample.all.map { Exercise.sample($0.id) }
        for card in cards.reversed() { practice.scheduleReview(card, days: 1, now: now) }
        #expect(practice.queue(personal: false, library: [], minutes: 10, now: now).isEmpty)
        let tomorrow = now.addingTimeInterval(86400)
        let due = practice.availableReviews(in: [], analyses: [:], now: tomorrow, dueOnly: true)
        #expect(due == cards)
        let selection = practice.queue(personal: false, library: [], minutes: 45, now: tomorrow)
        #expect(selection.count == cards.count && Set(selection) == Set(cards))
    }
}

extension DailyTests {
    @Test func materialFocusUsesOrderedFirstEncountersAndScopedCorrections() throws {
        let fixture = MaterialTests()
        var games = [LibraryGame]()
        var jobs = [String: GameAnalysis]()
        func append(_ first: String, exposed: Bool) throws {
            let moves = "1.\(first) 2.e4 e5 3.Qh5 Nf6 " + (exposed ? "4.Nc3" : "4.Qxe5+")
            let date = fixture.time.addingTimeInterval(Double(games.count) * 3600)
            let item = try InsightsTests().game(moves, id: games.count + 1, end: date)
            let decision = try #require(Decision(.game(item.id, 6), library: [item]))
            let probe = MaterialProbe(position: decision.position, previous: decision.previous)
            let trial = fixture.search(fixture.neglected, loss: true)
            let played = exposed ? trial : fixture.search(fixture.defended, loss: false)
            var result = played.assessment
            result.material = probe.scoreAttack(probe.confirm(trial), played: played, decision: decision)
            var job = GameAnalysis(item)
            try job.record(.init(assessment: result, engine: "Fixture", checked: date), at: 6, in: item)
            jobs[item.id] = job
            games.append(item)
        }

        try append("a3 a6", exposed: false)
        for white in ["a3", "a4"] {
            for black in ["a6", "a5", "b6", "b5", "h6"] {
                try append("\(white) \(black)", exposed: games.count <= 3)
            }
        }
        let history = MaterialHistory(items: games.reversed(), analyses: jobs)
        // The first of the three misses has an earlier protection on the same board.
        #expect(!history.repeatedExposure)
        let after = try #require(games.last).imported
        let single = [games[2]]
        let exercise = Exercise.game(games[2].id, 6)
        var practice = Practice()
        func queue() -> [Exercise] {
            practice.queue(personal: true, library: single, minutes: 1, now: after, analyses: jobs)
        }
        #expect(queue() == [exercise])
        practice.toggleFinding(.material, at: exercise)
        #expect(!queue().contains(exercise))
        // Contesting the pattern must not discard a manually requested review.
        practice.scheduleReview(exercise, days: 1, now: after.addingTimeInterval(-86400))
        #expect(queue() == [exercise])
    }
}
