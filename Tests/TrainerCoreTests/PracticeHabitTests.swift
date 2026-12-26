import Foundation
import Testing
@testable import TrainerCore

struct PracticeHabitTests {
    @Test func reportsOnlySupportedRecurringMissesInOnePool() async throws {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        var games = [LibraryGame]()
        var analyses = [String: GameAnalysis]()
        var practice = Practice()
        func add(_ moves: String, miss: Bool, clock: String = "600+5") throws {
            let item = try InsightsTests().game(moves + InsightsTests.intoMiddlegame, id: games.count, clock: clock,
                                               end: now.addingTimeInterval(Double(games.count) - 20))
            var job = GameAnalysis(item)
            let result = GameReportTests().move(played: "g1f3", best: miss ? "b1c3" : "g1f3",
                                                before: 1100, after: miss ? 500 : 1100)
            try job.record(result, at: 2, in: item)
            try job.record(InsightsTests.middlegameMove(), at: 20, in: item)
            games.append(item)
            analyses[item.id] = job
        }
        for white in ["e4", "d4"] {
            for black in ["a5", "a6", "h6", "e6", "b6", "g6", "c5"] {
                try add("1.\(white) \(black) 2.Nf3", miss: games.count < 3)
            }
        }
        // A new miss at a different clock cannot corroborate the earlier ones.
        try add("1.f4 e5 2.Nf3", miss: true, clock: "180")
        let separate = await practice.suggestedHabit(games: games, analyses: analyses, now: now)
        #expect(separate == nil)
        try add("1.f4 e5 2.Nf3", miss: true)
        let last = try #require(games.last)
        try add("1.e4 a5 2.Nf3", miss: true)
        let result = await practice.suggestedHabit(games: games.reversed(), analyses: analyses, now: now)
        let habit = try #require(result)
        #expect(habit.context == .skill(.opening))
        #expect(habit.clock == "10+5" && habit.pool == MaterialPool(last))
        #expect(habit.misses == 4 && habit.decisions == 15 && habit.games == 15)
        let expired = await practice.suggestedHabit(games: games, analyses: analyses, now: now.addingTimeInterval(91 * 86400))
        #expect(expired == nil)
        practice.toggleFinding(.skill(.opening), at: .game(last.id, 2))
        let corrected = await practice.suggestedHabit(games: games, analyses: analyses, now: now)
        #expect(corrected == nil)
        #expect(practice.attempts.isEmpty && practice.reviewList.isEmpty)
    }

    @Test func importedDatesAreForHabitsOnly() async throws {
        func pgn(_ tags: String, _ moves: String = "1.e4 d5 2.Nf3") throws -> Game {
            let raw = """
            [White "Student"]
            [Black "Opponent"]
            [TimeControl "600+5"]
            \(tags)

            \(moves) 1-0
            """
            return try #require(PGN.parse(Data(raw.utf8)).games.first)
        }
        let day = try #require(pgn(#"[Date "2026.01.12"]"#).pgnDay)
        #expect(try pgn(#"[Date "2026.??.12"]"#).pgnDay == nil)
        #expect(try pgn(#"[Date "2026.02.29"]"#).pgnDay == nil)
        var games = [LibraryGame]()
        var analyses = [String: GameAnalysis]()
        let now = day.addingTimeInterval(86400)
        for white in ["e4", "d4"] {
            for black in ["a5", "a6", "h6", "e6", "b6", "g6", "c5"] {
                let tags = white == "e4" ? #"[Date "2026.01.12"]"# :
                    "[UTCDate \"2026.01.12\"]\n[UTCTime \"12:00:00\"]\n[Date \"2020.01.01\"]"
                let game = try pgn(tags, "1.\(white) \(black) 2.Nf3" + InsightsTests.intoMiddlegame)
                let item = LibraryGame(game: game, side: .white, imported: now)
                var job = GameAnalysis(item)
                let result = GameReportTests().move(played: "g1f3", best: "b1c3", before: 1100, after: 500)
                try job.record(result, at: 2, in: item)
                games.append(item)
                analyses[item.id] = job
            }
        }
        let practice = Practice()
        let withoutComparison = await practice.suggestedHabit(games: games, analyses: analyses, now: now)
        #expect(withoutComparison == nil)
        for item in games {
            try analyses[item.id]?.record(InsightsTests.middlegameMove(), at: 20, in: item)
        }
        let habit = await practice.suggestedHabit(games: games, analyses: analyses, now: now)
        #expect(habit?.games == 14 && habit?.approximateDates == true)
        #expect(games.allSatisfy { $0.game.playedAt == nil })
        #expect(SkillReport(items: games, analyses: analyses).patterns.allSatisfy { !$0.eligibleForFocus })
        let expired = await practice.suggestedHabit(games: games, analyses: analyses, now: now.addingTimeInterval(91 * 86400))
        #expect(expired == nil)
    }

    @Test func reflectionRequiresFiveAnswersAndHalfWithinThirtyDays() throws {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        func answer(_ label: String?, days: Int = 0) -> Attempt {
            Attempt(id: UUID(), exercise: .sample("sample-03"), submitted: now.addingTimeInterval(Double(-days * 86400)),
                    uci: "d5b4", san: "Nb4", reflection: label)
        }
        let first = [answer("Rushed"), answer("Rushed"), answer("Rushed", days: 30), answer("No plan", days: 3)]
        #expect(HabitReflection(first + [answer(nil), answer("Rushed", days: 31), answer("Rushed", days: -1)], now: now) == nil)
        let answers = first + [answer("No plan", days: 1), answer("Misjudged it")]
        #expect(HabitReflection(Array(answers.prefix(5)), now: now)?.reason == .rushed)
        let half = try #require(HabitReflection(answers, now: now))
        #expect(half.count == 3 && half.total == 6 && half.reason == .rushed)
        #expect(HabitReflection(answers + [answer("Didn't see it")], now: now) == nil)
        let old = try JSONDecoder().decode(Attempt.self, from: JSONEncoder().encode(answer("Intentional")))
        #expect(old.reflection == "Intentional")
        let tied = Array(repeating: old, count: 3) + Array(repeating: answer("No plan", days: 2), count: 3)
        #expect(HabitReflection(tied, now: now)?.reason == .plan)
        #expect(HabitReflection(Array(repeating: old, count: 5), now: now) == nil)
    }
}
