import Foundation
import Testing
@testable import TrainerCore

struct DailyAllocationTests {
    private let store = ReferencePuzzleStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))

    @Test func firstGameComesBeforeFreshExamplesButNeverBeforeReviews() throws {
        let fixture = MixedDecisionTests()
        let item = try fixture.fixture(fixture.spanish)
        let resources = DailyResources(linked: [], range: 1000...1600, store: store)
        let slot = DailySlot(kind: .decision, due: false, reason: "")
        let miss = DailyChoice(slot: slot, due: nil, seconds: 60, exercise: .game(item.id, 4), original: .miss)
        let sound = DailyChoice(slot: slot, due: nil, seconds: 60, exercise: .game(item.id, 2), original: .sound)
        let review = DailyChoice(slot: DailySlot(kind: .study, due: true, reason: ""), due: .distantPast, seconds: 60)
        for seed in 0..<24 {
            let session = DailySession(minutes: 1, count: 1, samples: false, seed: UInt64(seed))
            let planner = DailyPlanner(practice: Practice(), games: [item], analyses: [:], resources: resources,
                                       now: .now, session: session)
            var random = DailyRandom(state: session.seed)
            let pool = [miss, sound] + planner.examples([.pin: 20], focus: .fixture([:]))
            #expect(planner.select(pool, using: &random).first?.exercise == miss.exercise)
            #expect(planner.select(pool + [review], using: &random).first?.slot.due == true)
        }
    }

    @Test func freshImportChecksAPlayerChoiceAfterTheDraft() async throws {
        let item = try MixedDecisionTests().fixture("1.e4 e5 2.Nf3 Nc6 1-0")
        let session = UUID()
        var analysis = GameAnalysis(item)
        analysis.set(.queued)
        let draft = BackgroundDraft(generation: analysis.generation, session: session,
                                    unavailable: Set(item.game.positions.indices))
        let jobs = AnalysisCandidates(games: [item], reporting: [], analyses: [item.id: analysis],
                                      drafts: [item.id: draft], practice: Practice(), reviewSources: [:],
                                      gameAnalysisActive: true, waitingForTables: [], session: session, now: .now)
        let work = await jobs.select(local: [0], remote: [], worker: nil, allowed: [.screen],
                                     starting: 0, reserved: [], drawing: [], preparing: []).work
        #expect(work.first?.2.ply == 2)
        #expect(work.first?.2.isDraft == false)
    }

    @Test func largeNewRepertoiresDoNotCrowdGamesOutOfTheFirstDraw() throws {
        let resources = DailyResources(linked: [], range: 1000...1600, store: store, includeStudies: true)
        let game = DailyChoice(slot: DailySlot(kind: .decision, due: false, reason: ""), due: nil, seconds: 60)
        let study = DailyChoice(slot: DailySlot(kind: .study, due: false, reason: ""), due: nil, seconds: 60)
        let pool = [game] + Array(repeating: study, count: 200)
        var games = 0
        for seed in 0..<100 {
            let session = DailySession(minutes: 1, count: 1, samples: false, seed: UInt64(seed))
            let planner = DailyPlanner(practice: Practice(), games: [], analyses: [:], resources: resources,
                                       now: .now, session: session)
            var random = DailyRandom(state: session.seed)
            let first = try #require(planner.select(pool, using: &random).first)
            if first.slot.kind == .decision { games += 1 }
        }
        #expect((30...70).contains(games))
    }

    @Test func twoHundredSessionsWithOneClearWeakness() throws {
        // Analyzed games yielded eight missed pins in ten chances. Each session
        // has two reviews, three personal activities and ample fresh puzzles.
        let skills: [ExampleSkill] = [.defense, .fork, .pin, .skewer, .mate]
        let focus = ExampleFocus.fixture([.pin: 8])
        var targeted = 0, own = 0, fresh = 0, mistakes = 0
        let resources = DailyResources(linked: [], range: 1000...1600, store: store)
        for seed in 0..<200 {
            var session = DailySession(minutes: 10, count: 10, samples: false, seed: UInt64(seed))
            var practice = Practice()
            practice.dailyCosts = [.reference: [60, 60, 60]]
            var pool = [DailyChoice]()
            for i in 0..<2 {
                let slot = DailySlot(kind: .decision, due: true, reason: "")
                pool.append(DailyChoice(slot: slot, due: Date(timeIntervalSince1970: Double(i)), seconds: 60))
            }
            for kind: DailyKind in [.practical, .decision, .puzzle] {
                let slot = DailySlot(kind: kind, due: false, reason: "")
                for i in 0..<10 {
                    let grade: Assessment.Grade = kind == .puzzle || i < 5 ? .miss : .sound
                    pool.append(DailyChoice(slot: slot, due: nil, seconds: 60, original: grade))
                }
            }
            for index in 0..<10 {
                if index > 0 { practice.daily = session }
                let planner = DailyPlanner(practice: practice, games: [], analyses: [:], resources: resources,
                                           now: .distantFuture, session: session)
                var random = DailyRandom(state: session.seed &+ UInt64(session.results.count))
                let ready = Dictionary(uniqueKeysWithValues: skills.map { ($0, 40) })
                let choices = pool + planner.examples(ready, focus: focus)
                let choice = try #require(planner.select(choices, using: &random).first)
                let slot = choice.slot
                if slot.due {
                    pool.removeFirst()
                } else {
                    fresh += 1
                    if slot.skill == .pin { targeted += 1 }
                    if slot.kind != .reference { own += 1 }
                    if choice.original == .miss { mistakes += 1 }
                }
                session.used.append(slot.use)
                session.elapsed += 60
                session.results.append(DailyResult(kind: slot.kind, due: slot.due, reason: slot.reason, seconds: 60, completed: true))
            }
        }
        print("200 sessions · \(targeted) targeted, \(fresh - targeted - own) other, \(own) own in \(fresh) fresh")
        print("Personal draws · \(mistakes) mistakes, \(own - mistakes) sound")
        #expect((77...83).contains(100 * mistakes / own))
        #expect(fresh == 1600)
        #expect((17...23).contains(100 * targeted / fresh))
        #expect((67...73).contains(100 * own / fresh))
    }

    @Test func personalDrawsPreferConfirmedMistakesInTheWeakestTheme() {
        let resources = DailyResources(linked: [], range: 1000...1600, store: store)
        let session = DailySession(minutes: 5, count: 5, samples: false, seed: 9)
        let planner = DailyPlanner(practice: Practice(), games: [], analyses: [:], resources: resources,
                                   now: .distantFuture, session: session)
        let slot = DailySlot(kind: .decision, due: false, reason: "")
        func choices(_ grade: Assessment.Grade?, rank: Int = .max) -> [DailyChoice] {
            Array(repeating: DailyChoice(slot: slot, due: nil, seconds: 60, original: grade, weakness: rank), count: 5)
        }
        var random = DailyRandom(state: session.seed)
        let other = choices(.miss, rank: 1) + choices(nil)
        let mix = planner.select(other + choices(.miss, rank: 0) + choices(.sound), using: &random)
        #expect(mix.filter { $0.weakness == 0 }.count == 4)
        #expect(mix.filter { $0.original == .sound }.count == 1)
        #expect(planner.select(other, using: &random).allSatisfy { $0.original == .miss })
        #expect(planner.select(choices(nil), using: &random).count == 5)
    }

    @Test func rankOnlyOrdersNewMistakesAndPreservesHardPositions() {
        let resources = DailyResources(linked: [], range: 1000...1600, store: store)
        let session = DailySession(minutes: 10, count: 10, samples: false, seed: 17)
        let planner = DailyPlanner(practice: Practice(), games: [], analyses: [:], resources: resources,
                                   now: .distantFuture, session: session)
        let slot = DailySlot(kind: .decision, due: false, reason: "")
        let ranks: [Int?] = [9, 8, 3, nil, 1, 4]
        var pool = ranks.enumerated().map { index, rank in
            let score = MaiaScore(best: "e2e4", first: rank == 1 ? "e2e4" : "d2d4", rank: rank)
            return DailyChoice(slot: slot, due: nil, seconds: 60, original: .miss, weakness: index,
                               mistakePriority: score.priority)
        }
        pool.append(DailyChoice(slot: slot, due: nil, seconds: 60, original: .miss, weakness: 6))
        pool.append(DailyChoice(slot: DailySlot(kind: .decision, due: true, reason: ""), due: .distantPast,
                                seconds: 60, original: .miss, weakness: 7, mistakePriority: 2))
        var random = DailyRandom(state: session.seed)
        let mix = planner.select(pool, using: &random)
        #expect(mix.map(\.weakness) == [7, 2, 4, 1, 5, 6, 0, 3])
        #expect(mix.map(\.mistakePriority) == [2, 0, 0, 1, 1, 1, 2, 2])
    }

    @Test func originalGameGradeSurvivesAnOppositePracticeResult() async throws {
        let fixture = MixedDecisionTests()
        let item = try fixture.fixture(fixture.spanish)
        let resources = DailyResources(linked: [], range: 1000...1600, store: store)
        for grade in [Assessment.Grade.miss, .sound] {
            let job = try fixture.prepared(item, original: grade)
            let exercise = Exercise.game(item.id, 4)
            var practice = Practice()
            let move = grade == .miss ? "f1c4" : "b1c3"
            let result = GameReportTests().move(played: move, best: "f1c4", before: 1100,
                                                after: grade == .miss ? 1100 : 500)
            let attempt = Attempt(id: UUID(), exercise: exercise, submitted: fixture.now, uci: move,
                                  san: grade == .miss ? "Bc4" : "Nc3", assessment: result.assessment)
            practice.attempts.append(attempt)
            let session = DailySession(minutes: 10, count: 5, samples: false, seed: 10)
            let planner = DailyPlanner(practice: practice, games: [item], analyses: [item.id: job],
                                       resources: resources, now: fixture.now, session: session)
            let mix = await planner.choices()
            #expect(mix.first?.exercise == exercise)
            #expect(mix.first?.original == grade)
        }
    }

    @Test(arguments: [0, 3, 7, 12])
    func fullBlockFillsMissingGamePositionsWithWeaknessesFirst(available: Int) {
        let resources = DailyResources(linked: [], range: 1000...1600, store: store)
        let session = DailySession(minutes: 10, count: 10, samples: false, seed: 71)
        var practice = Practice()
        practice.dailyCosts = [.reference: [60, 60, 60]]
        let planner = DailyPlanner(practice: practice, games: [], analyses: [:], resources: resources,
                                   now: .distantFuture, session: session)
        let focus = ExampleFocus.fixture([.pin: 8])
        let slot = DailySlot(kind: .decision, due: false, reason: "")
        let own = Array(repeating: DailyChoice(slot: slot, due: nil, seconds: 60), count: available)
        var random = DailyRandom(state: session.seed)
        let mix = planner.select(own + planner.examples([.pin: 20, .mate: 20], focus: focus), using: &random)
        #expect(mix.count == 10)
        #expect(mix.filter { $0.slot.kind == .decision }.count == min(7, available))
        #expect(mix.filter { $0.slot.skill == .pin }.count == 9 - min(7, available))
        #expect(mix.filter { $0.slot.skill == .mate }.count == 1)
    }

    @Test func reviewsCanFillTheWholeTimeBudgetInPreviewAndPractice() throws {
        let resources = DailyResources(linked: [], range: 1000...1600, store: store)
        let due = DailySlot(kind: .decision, due: true, reason: "")
        let reviews = (0..<12).map { DailyChoice(slot: due, due: Date(timeIntervalSince1970: Double($0)), seconds: 60) }
        let focus = ExampleFocus(games: 0, pools: [])
        for minutes in 2...12 {
            var session = DailySession(minutes: minutes, count: minutes, samples: false, seed: 97)
            var practice = Practice()
            practice.dailyCosts = [.reference: [60, 60, 60]]
            for i in 0..<minutes {
                if i > 0 { practice.daily = session }
                let planner = DailyPlanner(practice: practice, games: [], analyses: [:], resources: resources,
                                           now: .distantFuture, session: session)
                let reviewed = session.results.filter(\.due).count
                var random = DailyRandom(state: session.seed &+ UInt64(i))
                let choices = Array(reviews.dropFirst(reviewed)) + planner.examples([.mate: 12], focus: focus)
                let mix = planner.select(choices, using: &random)
                if i == 0 {
                    #expect(mix.count == minutes)
                    #expect(mix.map(\.due) == reviews.prefix(minutes).map(\.due))
                }
                let turn = try #require(mix.first)
                #expect(turn.due == reviews[i].due)
                session.results.append(DailyResult(kind: turn.slot.kind, due: turn.slot.due, reason: "", seconds: 60, completed: true))
                session.elapsed += 60
            }
            #expect(session.results.allSatisfy { $0.due })
        }
    }

    @Test func cheaperFreshChoicesWaitUntilReviewsAreClear() {
        let resources = DailyResources(linked: [], range: 1000...1600, store: store)
        let session = DailySession(minutes: 10, count: 10, samples: false, seed: 5)
        let planner = DailyPlanner(practice: Practice(), games: [], analyses: [:], resources: resources,
                                   now: .distantFuture, session: session)
        let focus = ExampleFocus.fixture([.pin: 8, .mate: 4])
        var random = DailyRandom(state: session.seed)
        let themes = planner.examples([.pin: 40, .mate: 40], focus: focus)
        #expect(themes.filter(\.targeted).compactMap(\.slot.skill) == [.pin])
        let due = DailySlot(kind: .decision, due: true, reason: "")
        let own = DailySlot(kind: .decision, due: false, reason: "")
        let reviews = Array(repeating: DailyChoice(slot: due, due: .distantPast, seconds: 60), count: 15)
        let personal = Array(repeating: DailyChoice(slot: own, due: nil, seconds: 40), count: 15)
        let mix = planner.select(reviews + personal + themes, using: &random)
        #expect(mix.count == 10 && mix.allSatisfy { $0.slot.due })
    }

    @Test func availableThemesFillGapsAndOnlyTargetedChoicesCarryTheReason() {
        let resources = DailyResources(linked: [], range: 1000...1600, store: store)
        let session = DailySession(minutes: 20, count: 10, samples: false, seed: 89)
        let planner = DailyPlanner(practice: Practice(), games: [], analyses: [:], resources: resources,
                                   now: .distantFuture, session: session)
        let focus = ExampleFocus.fixture([.pin: 9, .hanging: 8, .endgame: 4], chances: 12)
        var random = DailyRandom(state: session.seed)
        let limited = planner.examples([.pin: 1, .hanging: 1, .endgame: 20], focus: focus)
        let mix = planner.select(limited, using: &random)
        #expect(mix.filter { $0.slot.skill == .pin }.count == 1)
        #expect(mix.filter { $0.slot.skill == .hanging }.count == 1)
        #expect(mix.filter { $0.slot.skill == .endgame }.count == 8)
        #expect(mix.filter(\.targeted).count == 2)
        #expect(mix.allSatisfy { $0.targeted == $0.slot.reason.contains("missed") })
        #expect(mix.first { $0.slot.skill == .pin }?.slot.reason == focus.reason(for: .pin))
    }
}
