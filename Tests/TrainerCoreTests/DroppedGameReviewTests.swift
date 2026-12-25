import Foundation
import Testing
@testable import TrainerCore

struct DroppedGameReviewTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var due: Date { start.addingTimeInterval(3 * 86400) }

    private func saved(_ game: LibraryGame, early: Int? = -45, late: Int = -45,
                       bestCP: Int = 0, exact: Bool = false) throws -> [String: GameAnalysis] {
        var result = GameReportTests().move(played: "g1f3", best: "b1c3", before: 1000, after: 700).assessment
        if let early {
            func check(_ score: Int) throws -> ReviewStanding {
                let best = try #require(SearchLine("info depth 15 score cp \(bestCP) wdl 0 1000 0 pv b1c3"))
                let played = try #require(SearchLine("info depth 15 score cp \(score) wdl 0 700 300 pv g1f3"))
                return ReviewStanding(Comparison(best: best, played: played, practiceTolerance: false))
            }
            result.reviewEvidence = try ReviewEvidence(early: check(early), late: check(late), playedWasBest: false)
        }
        result.exactReview = exact
        var job = GameAnalysis(game)
        try job.record(.init(assessment: result, engine: "Fixture", checked: start), at: 2, in: game)
        return [game.id: job]
    }

    private func correction() throws -> (Practice, LibraryGame, Exercise) {
        let parsed = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 Nc6 1-0".utf8)).games.first)
        let game = LibraryGame(game: parsed, side: .white, imported: start)
        let card = Exercise.game(game.id, 2)
        // Make the original three-day reminder through the scheduler, then
        // load it alongside a historical assessment that only the old rule flags.
        let jobs = try saved(game, early: -180, late: -180)
        let best = try #require(parsed.positions[2].parse("Nc3"))
        var practice = Practice()
        practice.start(items: [card], minutes: 5)
        practice.submit(best, library: [game], analyses: jobs, now: start)
        try #require(practice.answer?.score == .sound && practice.dueDate(card) == due)
        practice.finish()
        return (practice, game, card)
    }

    @Test func automaticCorrectionIsWithheldOnlyFromAutomaticDraws() async throws {
        let (practice, game, card) = try correction()
        let jobs = try saved(game)
        #expect(practice.droppedGameReview(card, in: [game], analyses: jobs))
        #expect(practice.availableReviews(in: [game], analyses: jobs, now: due, dueOnly: true) == [card])
        #expect(await practice.reviewBatch(.saved, games: [game], analyses: jobs, now: due)?.current == card)
        #expect(await practice.reviewBatch(.personal, games: [game], analyses: jobs, now: due) == nil)
        #expect(practice.queue(personal: true, library: [game], minutes: 5, now: due, analyses: jobs).isEmpty)
        let badge = await practice.dueReviews(games: [game], analyses: jobs, linked: [], engineAvailable: false, now: due)
        #expect(badge.count == 0)
        var resumed = practice
        let started = resumed.startDueReviews(minutes: 0, games: [game], analyses: jobs, now: due)
        #expect(!started)
        resumed.start(items: [card], minutes: 0, games: [game], analyses: jobs, now: due)
        resumed = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(resumed))
        #expect(resumed.todayDecisions(in: [game], analyses: jobs, now: due).isEmpty)
        #expect(resumed.active?.current == card && resumed.dueDate(card) == due)
        #expect(resumed.attempts == practice.attempts && jobs[game.id]?.results[2]?.assessment.grade == .miss)
    }

    @Test func splitSearchesAndClearWinsDropOnlyWithUsableEvidence() throws {
        let (practice, game, card) = try correction()
        let split = try saved(game, late: -180)
        #expect(practice.droppedGameReview(card, in: [game], analyses: split))
        let winning = try saved(game, early: 350, late: 350, bestCP: 600)
        #expect(practice.droppedGameReview(card, in: [game], analyses: winning))
        for jobs in try [saved(game, early: nil), saved(game, exact: true), saved(game, early: -180, late: -180)] {
            #expect(practice.todayDecisions(in: [game], analyses: jobs, now: due) == [card])
        }
    }

    @Test func freshPunishmentCannotBecomeAnUnlaunchableDecision() throws {
        let (_, game, _) = try correction()
        var job = try #require(saved(game)[game.id])
        func line(_ best: String, _ other: String) -> EpisodeLine {
            EpisodeLine(moves: [best], earlier: [best], proof: .unique([.engine(gap: 350, runner: [other])]))
        }
        let episode = MistakeEpisode(id: UUID(), gameID: game.id, ply: 2, prevention: line("b1c3", "g1f3"),
                                     punishment: line("g8f6", "b8c6"), effect: .missed, consequence: "Fixture",
                                     exact: false, checked: start, engine: "Fixture", sourceDate: start)
        try job.recordEpisode(EpisodeCheck(episode: episode), at: 2, in: game)
        let practice = Practice(), jobs = [game.id: job]
        #expect(PairDeck(games: [game], analyses: jobs, practice: practice).items.contains(episode.punish))
        let queue = practice.queue(personal: true, library: [game], minutes: 5, now: due, analyses: jobs)
        #expect(!queue.contains(episode.punish))
    }

    @Test func manualOverrideAndAnIndependentPracticeMissKeepTheReview() throws {
        let (practice, game, card) = try correction()
        let jobs = try saved(game)
        var manual = practice
        manual.scheduleReview(card, days: 3, now: start)
        #expect(manual.todayDecisions(in: [game], analyses: jobs, now: due) == [card])
        for hint in [false, true] {
            var reviewed = practice
            reviewed.start(items: [card], minutes: 0)
            if hint {
                reviewed.requestHint(for: card, expectedPly: 0, library: [game], analyses: jobs, now: due)
            } else {
                let choice = try #require(game.game.positions[2].parse("d4"))
                reviewed.submit(choice, library: [game], analyses: jobs, now: due)
                let id = try #require(reviewed.answer?.id)
                let miss = GameReportTests().move(played: "d2d4", best: "b1c3", before: 1000, after: 100)
                reviewed.record(miss.assessment, for: id, library: [game], analyses: jobs)
            }
            #expect(reviewed.answer?.score == .miss && reviewed.answer?.wasDueReview == true)
            reviewed.finish()
            let tomorrow = due.addingTimeInterval(86400)
            #expect(reviewed.todayDecisions(in: [game], analyses: jobs, now: tomorrow) == [card])
            #expect(reviewed.dueDate(card) == tomorrow)
        }
    }
}
