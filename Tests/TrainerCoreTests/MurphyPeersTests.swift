import Foundation
import Testing
@testable import TrainerCore

struct MurphyPeersTests {
    @Test func oneGameOffersEquivalentFreshDecisionsWithoutChangingTheShuffle() async throws {
        let fixture = MixedDecisionTests()
        let item = try fixture.fixture("1.a3 a6 2.h3 h6 3.b3 b6 4.g3 1-0")
        var job = GameAnalysis(item)
        for ply in [2, 4, 6] {
            let review = try #require(try confirmedPracticeAnalysis(item, at: ply).results[ply])
            try job.record(review, at: ply, in: item)
        }
        let analyses = [item.id: job]
        var practice = Practice()
        let now = Date.now
        practice.scheduleReview(.game(item.id, 6), days: 1, now: now)
        let fresh = Set([Exercise.game(item.id, 2), .game(item.id, 4)])
        var peers = [Exercise: [Exercise]]()
        var ordinary = DailyRandom(state: 73)
        var observed = ordinary
        let baseline = practice.queue(personal: true, library: [item], minutes: 10, now: now,
                                      analyses: analyses, using: &ordinary)
        let timed = practice.queue(personal: true, library: [item], minutes: 10, now: now,
                                   analyses: analyses, onPeers: { peers[$0] = $1 }, using: &observed)
        #expect(timed == baseline && ordinary.state == observed.state)
        let first = try #require(timed.first)
        #expect(timed.count == 1 && peers[first] == Array(fresh.subtracting([first])))

        peers.removeAll()
        let unlimited = await practice.reviewBatch(.personal, games: [item], analyses: analyses, now: now,
                                                   onPeers: { peers[$0] = $1 })
        let next = try #require(unlimited?.current)
        #expect(unlimited?.items.count == 1 && peers[next] == Array(fresh.subtracting([next])))
    }

    @Test func aSingleGameCanOfferAComparisonInTodayTimedAndUnlimited() async throws {
        let item = try MixedDecisionTests().fixture("1.a3 a6 2.h3 h6 3.b3 b6 4.g3 g6 5.d3 d6 6.e3 e6 7.c3 1-0")
        var job = GameAnalysis(item)
        for ply in [10, 12] {
            let review = try #require(try confirmedPracticeAnalysis(item, at: ply).results[ply])
            try job.record(review, at: ply, in: item)
        }
        let analyses = [item.id: job]
        let scores: [Exercise: MurphyForecast] = [
            .game(item.id, 10): .init(key: "easy", probability: 0.1),
            .game(item.id, 12): .init(key: "hard", probability: 0.7)
        ]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let resources = DailyResources(linked: [], range: 1000...1600, store: ReferencePuzzleStore(file: folder))
        var practice = Practice()
        for minutes in [10, 0] {
            let (set, picks) = await practice.personalDraw(games: [item], analyses: analyses, minutes: minutes, scores: scores)
            let selected = try #require(set?.current)
            let pick = try #require(picks[selected])
            #expect(picks.count == 1 && pick.forecast == scores[selected])
            if pick.arm == .murphy { #expect(selected == .game(item.id, 12)) }
        }
        func today() async throws -> DailyChoice {
            let session = DailySession(minutes: 10, count: 1, samples: false, seed: 0)
            let planner = DailyPlanner(practice: practice, games: [item], analyses: analyses, resources: resources,
                                       now: .now, session: session, murphy: scores)
            return try #require(await planner.choices().first)
        }
        let pick = try await today()
        #expect(pick.murphyPick?.arm == .murphy && pick.exercise == .game(item.id, 12))
        practice.measurements = ObservationLog()
        practice.measurements?.reveal(.game(item.id, 12), board: item.game.positions[12], at: .now)
        let shown = try await today()
        #expect(shown.murphyPick == nil)
    }
}
