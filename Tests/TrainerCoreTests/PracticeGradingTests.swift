import Foundation
import Testing
@testable import TrainerCore

struct PracticeGradingTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let miss = Assessment(best: "f1c4", bestLine: ["f1c4"], playedLine: ["a2a3"],
                                  verdict: "Fixture", detail: "", stable: true, grade: .miss)

    private func pendingMixed() throws -> (Practice, LibraryGame, Attempt) {
        let fixtures = MixedDecisionTests()
        let game = try fixtures.fixture(fixtures.spanish)
        let jobs = try [game.id: fixtures.prepared(game)]
        var practice = Practice()
        practice.startMixed(MixedDeck(games: [game], analyses: jobs, practice: practice, now: now), count: 1)
        let move = try #require(game.game.positions[4].parse("a3"))
        practice.submit(move, library: [game], analyses: jobs, now: now)
        let attempt = try #require(practice.answer)
        try #require(attempt.assessment == nil)
        return (practice, game, attempt)
    }

    @Test(arguments: [false, true])
    func disputedMissAlwaysSkipsSchedulingButMixedFlagKeepsFeedback(_ disputed: Bool) throws {
        var (practice, game, attempt) = try pendingMixed()
        if !disputed { practice.toggleMixedDispute(attempt.exercise, now: now) }
        practice.record(miss, for: attempt.id, library: [game], disputed: disputed)
        #expect(practice.answer?.assessment == miss)
        #expect(practice.dueDate(attempt.exercise) == nil)
        #expect(practice.active?.retry?.outcome == (disputed ? nil : .missed))
    }

    @Test func delayedMissSchedulesOriginalWithoutDisplacingCurrentHint() throws {
        var (practice, game, attempt) = try pendingMixed()
        practice.finish()
        let next = Exercise.sample("sample-01")
        practice.start(items: [next], minutes: 5)
        practice.requestHint(for: next, expectedPly: 0, library: [], analyses: [:], now: now.addingTimeInterval(60))
        let hinted = try #require(practice.active)
        try #require(hinted.retry?.showingHint == true)
        practice.record(miss, for: attempt.id, library: [game])
        #expect(practice.attempts.first?.score == .miss)
        #expect(practice.dueDate(attempt.exercise) == now.addingTimeInterval(86400))
        #expect(practice.active == hinted)
    }

    @Test func mixedRetryValidatesThePendingMoveBeforeRetiringThePuzzle() throws {
        var (practice, game, attempt) = try pendingMixed()
        practice.record(miss, for: attempt.id, library: [game])
        let original = practice.attempts
        let schedule = practice.schedule
        practice.retryNow(attempt.id, library: [game], automatic: true)
        let move = try #require(game.game.positions[4].parse("h3"))
        practice.playRetry(move, attempt: attempt.id, expectedPly: 0, library: [game])
        let request = try #require(practice.active?.retry?.run.requestID)
        let pending = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(practice))
        practice = pending
        let rejected = practice.resolveRetry(request, check: miss, library: [game])
        #expect(!rejected && practice == pending)
        // A fresh check can prefer a third move in mixed practice.
        let check = Assessment(best: "d2d4", bestLine: ["d2d4"], playedLine: [move.uci],
                               verdict: "Fixture", detail: "", stable: true, grade: .sound)
        let accepted = practice.resolveRetry(request, check: check, library: [game])
        #expect(accepted && practice.active?.retry?.outcome == .alternative)
        #expect(practice.ambiguousPuzzles.contains(attempt.exercise))
        #expect(practice.attempts == original && practice.schedule == schedule)
    }
}
