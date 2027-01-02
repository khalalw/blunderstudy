import Foundation
import Testing
@testable import TrainerCore

struct MurphySelectionTests {
    private let resources = DailyResources(linked: [], range: 1000...1600, store: .shared)

    private func choice(_ game: String, grade: Assessment.Grade = .sound,
                        due: Date? = nil, kind: DailyKind = .decision) -> DailyChoice {
        let slot = DailySlot(kind: kind, due: due != nil, reason: "", use: DailyUse(game: game))
        return DailyChoice(slot: slot, due: due, seconds: 60, exercise: .game(game, 10), original: grade)
    }

    private func draw(_ pool: [DailyChoice], _ forecasts: [Exercise: MurphyForecast],
                      seed: UInt64, minutes: Int = 1) -> [DailyChoice] {
        let session = DailySession(minutes: minutes, count: minutes, samples: false, seed: seed)
        let planner = DailyPlanner(practice: Practice(), games: [], analyses: [:], resources: resources,
                                   now: .now, session: session, murphy: forecasts)
        var random = DailyRandom(state: seed)
        return planner.select(pool, using: &random)
    }

    private let scores: [Exercise: MurphyForecast] = [
        .game("a", 10): MurphyForecast(key: "low", probability: 0.1),
        .game("b", 10): MurphyForecast(key: "high", probability: 0.7),
        .game("c", 10): MurphyForecast(key: "middle", probability: 0.3)
    ]

    @Test func randomUsesTheUnchangedDrawAndMurphyPrefersTheHardestPeer() throws {
        let pool = [choice("a"), choice("b"), choice("c")]
        var controls = [Exercise]()
        for seed: UInt64 in 0..<600 {
            let selected = try #require(draw(pool, scores, seed: seed).first)
            let exercise = try #require(selected.exercise)
            let pick = try #require(selected.murphyPick)
            #expect(pick.forecast == scores[exercise])
            #expect(selected.slot == pool.first { $0.exercise == exercise }?.slot)
            if pick.arm == .random {
                controls.append(exercise)
                #expect(exercise == draw(pool, [:], seed: seed).first?.exercise)
            } else {
                #expect(exercise == .game("b", 10))
            }
        }
        #expect((160...240).contains(controls.count))
        #expect(Set(controls) == Set(scores.keys))
    }

    @Test func missingScoreOrNoComparablePeerKeepsTheOriginalDrawUnassigned() throws {
        let pool = [choice("a"), choice("b"), choice("c")]
        let expected = try #require(draw(pool, [:], seed: 4).first?.exercise)
        for forecasts in [scores.filter { $0.key != expected }, scores.filter { $0.key == expected }] {
            let selected = try #require(draw(pool, forecasts, seed: 4).first)
            #expect(selected.exercise == expected)
            #expect(selected.murphyPick == nil)
        }
        var threat = choice("b"), practical = choice("b"), replay = choice("b")
        threat.threat = .protected
        practical.practicalChoice = true
        replay.slot.replay = true
        for peer in [threat, practical, replay, choice("b", kind: .practical)] {
            let choices = [choice("a"), peer]
            let selected = try #require(draw(choices, scores, seed: 4).first)
            #expect(selected.exercise == draw(choices, [:], seed: 4).first?.exercise)
            #expect(selected.murphyPick == nil)
        }
    }

    @Test func reviewsAndMissesKeepTheirSlotsAndTheirChoices() {
        let pool = [choice("review", due: .distantPast), choice("a"), choice("b"), choice("c")] +
            (0..<6).map { choice("miss-\($0)", grade: .miss) }
        var all = scores
        for choice in pool {
            if let exercise = choice.exercise, let game = exercise.gameID, all[exercise] == nil {
                all[exercise] = MurphyForecast(key: game, probability: 1)
            }
        }
        for seed: UInt64 in 0..<30 {
            let baseline = draw(pool, [:], seed: seed, minutes: 6)
            let selected = draw(pool, all, seed: seed, minutes: 6)
            #expect(selected.first?.slot.due == true)
            #expect(selected.map(\.original) == baseline.map(\.original))
            #expect(selected.filter { $0.original == .miss }.count == 4)
            #expect(selected.compactMap(\.murphyPick).count == 1)
            for (before, after) in zip(baseline, selected) where before.slot.due || before.original == .miss {
                #expect(before.exercise == after.exercise)
                #expect(after.murphyPick == nil)
            }
        }
    }

    @Test func aHarderQuietChoiceDoesNotDisplaceAThreatInThePreview() {
        var threat = choice("c")
        threat.threat = .protected
        let pool = [choice("a"), choice("b"), threat]
        for seed: UInt64 in 0..<30 {
            let baseline = draw(pool, [:], seed: seed, minutes: 3)
            let selected = draw(pool, scores, seed: seed, minutes: 3)
            #expect(selected.map(\.threat) == baseline.map(\.threat))
            #expect(selected.first { $0.threat != nil }?.murphyPick == nil)
        }
    }
}
