import Foundation
import Testing
@testable import TrainerCore

struct PracticeSelectionTests {
    private let fixture = InsightsTests()

    private func attack(_ item: LibraryGame, exposed: Bool) throws -> GameAnalysis {
        let material = MaterialTests()
        let decision = try #require(Decision(.game(item.id, 4), library: [item]))
        let probe = MaterialProbe(position: decision.position, previous: decision.previous)
        let trial = material.search(material.neglected, loss: true)
        let played = exposed ? trial : material.search(material.defended, loss: false)
        var result = played.assessment
        result.material = probe.scoreAttack(probe.confirm(trial), played: played, decision: decision)
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: item.imported), at: 4, in: item)
        return job
    }

    private func miss(_ item: LibraryGame, paired: Bool = false) throws -> GameAnalysis {
        let score = GameReportTests().move(played: "g1f3", best: "b1c3", before: 1200, after: 600)
        var result = score.assessment
        result.material = .init([], .clear, "Fixture")
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: item.imported), at: 2, in: item)
        if paired {
            func role(_ move: String, _ other: String) -> EpisodeLine {
                EpisodeLine(moves: [move], earlier: [move], proof: .unique([.engine(gap: 400, runner: [other])]))
            }
            let episode = MistakeEpisode(id: UUID(), gameID: item.id, ply: 2, prevention: role("b1c3", "g1f3"),
                punishment: role("b8c6", "g8f6"), effect: .absent, consequence: "Fixture",
                exact: false, checked: item.imported, engine: "Fixture", sourceDate: item.imported)
            try job.recordEpisode(EpisodeCheck(episode: episode), at: 2, in: item)
        }
        return job
    }

    // These orders and draw counts come from the selector before extraction.
    // Later decisions use the same generator, even when the queue fills early.
    private func state(after draws: Int) -> UInt64 {
        var expected = DailyRandom(state: 42)
        for _ in 0..<draws { _ = expected.next() }
        return expected.state
    }

    @Test func personalQueuePreservesPicksAndFollowingDraws() throws {
        let due = try fixture.game("1.d4 d5 2.c4", id: 1)
        let pair = try fixture.game("1.e4 e5 2.Nf3", id: 2)
        let exposed = try fixture.game("1.e4 e5 2.Qh5 Nf6 3.Nc3", id: 3)
        let defended = try fixture.game("1.e3 e5 2.Qh5 Nf6 3.Qxe5+", id: 4)
        let first = try fixture.game("1.a3 a6 2.Nf3", id: 5)
        let second = try fixture.game("1.b3 b6 2.Nf3", id: 6)
        let filler = try fixture.game("1.c4 e5 2.Nc3 Nf6 3.g3", id: 7)
        let duplicate = try fixture.game("1.e4 e5 2.Nc3", id: 8)
        let games = [due, pair, exposed, defended, first, second, filler, duplicate]
        let jobs = try [pair.id: miss(pair, paired: true), first.id: miss(first), second.id: miss(second),
                        exposed.id: attack(exposed, exposed: true), defended.id: attack(defended, exposed: false)]
        var practice = Practice()
        practice.scheduleReview(.game(due.id, 2), days: 1, now: due.imported)
        func check(_ minutes: Int, recommend: Bool = true, _ expected: [Exercise], draws: Int, reports: Int) {
            var rng = DailyRandom(state: 42)
            var callbacks = 0
            let queue = practice.queue(personal: true, library: games, minutes: minutes, now: due.imported.addingTimeInterval(86_400),
                                       analyses: jobs, recommend: recommend, using: &rng, onPatterns: { _ in callbacks += 1 })
            #expect(queue == expected)
            #expect(rng.state == state(after: draws))
            #expect(callbacks == reports)
        }

        let review = Exercise.game(due.id, 2), punish = Exercise.punish(pair.id, 2)
        let ignored = Exercise.game(exposed.id, 4), saved = Exercise.game(defended.id, 4)
        let missA = Exercise.game(first.id, 2), missB = Exercise.game(second.id, 2)
        let quiet = Exercise.game(filler.id, 2)
        check(4, [punish, review], draws: 1, reports: 0)
        check(10, [saved, missB, review, punish, missA, ignored], draws: 16, reports: 1)
        // Even with two slots free, the other game's copy of the paired board stays out.
        check(15, [missB, saved, review, punish, ignored, quiet, missA], draws: 20, reports: 1)
        check(10, recommend: false, [quiet, saved, review, missB, ignored, .game(pair.id, 2)], draws: 17, reports: 0)
    }

    @Test func trimRemovesAutomaticThreatAndKeepsDueThreat() throws {
        let exposed = try fixture.game("1.e4 e5 2.Qh5 Nf6 3.Nc3", id: 3)
        let defended = try fixture.game("1.e3 e5 2.Qh5 Nf6 3.Qxe5+", id: 4)
        let jobs = try [exposed.id: attack(exposed, exposed: true), defended.id: attack(defended, exposed: false)]
        var practice = Practice()
        let due = Exercise.game(exposed.id, 4)
        practice.scheduleReview(due, days: 1, now: exposed.imported)
        var rng = DailyRandom(state: 42)
        let queue = practice.queue(personal: true, library: [exposed, defended], minutes: 10,
                                   now: exposed.imported.addingTimeInterval(86_400), analyses: jobs, using: &rng)
        #expect(queue == [due])
        #expect(rng.state == state(after: 1))
    }

    @Test func sampleQueuePreservesBothShuffles() {
        var rng = DailyRandom(state: 42)
        var practice = Practice()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        practice.scheduleReview(.sample("sample-01"), days: 1, now: now.addingTimeInterval(-86400))
        practice.scheduleReview(.sample("sample-02"), days: 1, now: now)
        let queue = practice.queue(personal: false, library: [], minutes: 10, now: now, analyses: [:], using: &rng)
        let expected = ["09", "06", "01", "07", "10", "04"].map { Exercise.sample("sample-\($0)") }
        #expect(queue == expected)
        #expect(rng.state == state(after: 16))
    }
}
