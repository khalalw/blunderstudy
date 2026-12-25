import Foundation
import Testing
import TrainerCore
@testable import Blunderstudy

struct PuzzleReservesTests {
    @Test func uniformLegacyTargetsIncludeNewThemesWithoutOverwritingExplicitChoices() {
        for preset in [0, 5, 10, 20] {
            var prior = PuzzleReserves()
            for skill in [ExampleSkill.defense, .fork, .pin, .skewer, .mate] {
                prior.setTarget(preset, for: skill)
            }
            let updated = PuzzleReserves(data: prior.data)
            #expect(ExampleSkill.allCases.allSatisfy { updated.target(for: $0) == preset })
            prior.setTarget(7, for: .hanging)
            #expect(PuzzleReserves(data: prior.data).target(for: .hanging) == 7)
        }
    }

    @Test func settingsRoundTripAndBoundTargets() {
        var settings = PuzzleReserves(data: Data())
        #expect(settings.enabled)
        #expect(ExampleSkill.allCases.allSatisfy { settings.target(for: $0) == 10 })
        settings.enabled = false
        settings.setTarget(7, for: .mate)
        settings.setTarget(99, for: .defense)
        settings.setTarget(-2, for: .pin)
        let saved = PuzzleReserves(data: settings.data)
        #expect(!saved.enabled)
        #expect(saved.target(for: .mate) == 7)
        #expect(saved.target(for: .defense) == 50)
        #expect(saved.target(for: .pin) == 0)
        #expect(saved.target(for: .fork) == 10)
        #expect(!PuzzleReserves(data: Data("broken".utf8)).enabled)
    }

    @Test func disabledOrSatisfiedTargetsDoNoWork() {
        var planner = ReservePlanner()
        var settings = PuzzleReserves.defaults
        settings.enabled = false
        #expect(planner.next(reserves: settings, ready: [:], combinations: [:], losses: [.mate: 0.9]) == nil)
        settings.enabled = true
        settings.setTarget(0, for: .mate)
        let rest = ExampleSkill.allCases.filter { $0 != .mate }
        let stock = Dictionary(uniqueKeysWithValues: rest.map { ($0, 10) })
        #expect(planner.next(reserves: settings, ready: stock, combinations: stock, losses: [.mate: 0.9]) == nil)
    }

    @Test func rareSkillsKeepGettingTurnsWithoutMonopolizingTheWorker() {
        var planner = ReservePlanner()
        let stock: [ExampleSkill: Int] = [.fork: 7, .skewer: 2, .mate: 7]
        var turns = [ExampleSkill: Int]()
        // Keep counts unchanged as if every verification was rejected.
        for _ in 0..<100 {
            let choice = planner.next(reserves: .defaults, ready: stock, combinations: [:], losses: [.pin: 0.8])
            if let choice { turns[choice.skill, default: 0] += 1 }
        }
        #expect(ExampleSkill.allCases.allSatisfy { turns[$0, default: 0] > 0 })
        #expect(turns[.pin, default: 0] > turns[.defense, default: 0])
        #expect(turns[.defense, default: 0] > turns[.skewer, default: 0])
        #expect(turns[.skewer, default: 0] > turns[.fork, default: 0])
    }

    @Test func onlyQualifiedSkillsGetABoundedBoostFromSummedLosses() {
        func turns(_ losses: [ExampleSkill: Double]) -> [ExampleSkill: Int] {
            var planner = ReservePlanner(), counts = [ExampleSkill: Int]()
            for _ in 0..<320 {
                if let choice = planner.next(reserves: .defaults, ready: [:], combinations: [:], losses: losses) {
                    counts[choice.skill, default: 0] += 1
                }
            }
            return counts
        }
        let counts = turns([.mate: 120, .fork: 20])
        #expect(counts == turns([.mate: 0.6, .fork: 0.1]))
        #expect(counts[.mate] == 70 && counts[.fork] == 50 && counts[.endgame] == 40)
        #expect(turns([.mate: 0]) == turns([.mate: 1]))
    }

    @Test func combinationsTopUpEvenWhenTotalIsFull() {
        var planner = ReservePlanner()
        var settings = PuzzleReserves.defaults
        for skill in ExampleSkill.allCases { settings.setTarget(skill == .mate ? 5 : 0, for: skill) }
        let turn = planner.next(reserves: settings, ready: [.mate: 5], combinations: [.mate: 2], losses: [:])
        #expect(turn?.skill == .mate)
        #expect(turn?.multi == true)
        #expect(planner.next(reserves: settings, ready: [.mate: 6], combinations: [.mate: 3], losses: [:]) == nil)
        planner.exhausted(.mate, multi: true)
        #expect(planner.next(reserves: settings, ready: [.mate: 5], combinations: [:], losses: [:]) == nil)
    }

    @Test func alternateQueuesAndStopAfterExhaustion() {
        var planner = ReservePlanner()
        for item in ExampleSkill.allCases where item != .pin { planner.exhausted(item, multi: false) }
        for multi in [true, false, true] {
            let turn = planner.next(reserves: .defaults, ready: [:], combinations: [:], losses: [:])
            #expect(turn?.skill == .pin)
            #expect(turn?.multi == multi)
        }
        planner.exhausted(.pin, multi: true)
        for _ in 0..<3 {
            #expect(planner.next(reserves: .defaults, ready: [:], combinations: [:], losses: [:])?.multi == false)
        }
        planner.exhausted(.pin, multi: false)
        #expect(planner.next(reserves: .defaults, ready: [:], combinations: [:], losses: [:]) == nil)
    }
}

extension PuzzleReservesTests {
    @Test func mixedSourcesRotateAndStopOfferingExhaustedChoices() {
        var supply = CandidateSupply()
        supply.collections = true
        supply.csv = true
        for expected: ExampleSource in [.lichess, .lichess, .collection, .lichess] {
            #expect(supply.next(.fork, source: .all, multi: false) == expected)
            supply.record(.fork, from: expected, multi: false, combined: true, checked: true)
        }
        #expect(supply.next(.fork, source: .collection, multi: true) == nil)
        supply.record(.fork, from: .lichess, multi: true, combined: true, checked: false)
        #expect(supply.next(.fork, source: .all, multi: true) == nil)
        #expect(supply.next(.fork, source: .lichess, multi: false) == .lichess)
        supply.record(.fork, from: .lichess, multi: false, combined: true, checked: false)
        #expect(supply.next(.fork, source: .all, multi: false) == .collection)
        supply.record(.fork, from: .collection, multi: false, combined: true, checked: false)
        #expect(supply.next(.fork, source: .all, multi: false) == nil)
        #expect(supply.next(.mate, source: .all, multi: true) == .lichess)
    }
}
