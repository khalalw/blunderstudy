import Foundation

/// A named set stays within the reviewed game, even when a position is skipped.
/// Use the same practice and schedule filters as Insights. Separate nearby moves
/// so showing one answer is less likely to give away the next decision.
package struct GamePractice: Sendable {
    let gameID: String
    package let revision: Int
    package let decisions: [Exercise]
    package let punishments: Set<Int>
    package let nextChange: Date

    @concurrent package static func prepare(_ item: LibraryGame, revision: Int, practice: Practice,
                                           games: [LibraryGame], analyses: [String: GameAnalysis],
                                           now: Date = .now) async -> Self? {
        guard !Task.isCancelled, !practice.hasSavedSession, let job = analyses[item.id],
              job.gameID == item.id, !job.results.isEmpty else { return nil }
        let review = ReportPractice(practice, games: games, analyses: analyses, now: now)
        guard let current = review.index[item.id], current.side == item.side, current.game.raw == item.game.raw
        else { return nil }

        let exclusions = DeckExclusions(practice, in: review.index, at: now)
        var punishments = Set<Int>()
        var candidates = [GameMoment]()
        for ply in current.playerPlies {
            if Task.isCancelled { return nil }
            let moment = GameMoment(item: current, ply: ply)
            guard !practice.insightDisputed(moment.id) else { continue }
            if let pair = job.episode(at: ply), !exclusions.familyHolds.contains(pair.prevent),
               !exclusions.familyHolds.contains(pair.punish),
               !exclusions.blockedBoards.contains(current.game.positions[ply + 1].practiceKey),
               practice.eligiblePair(pair.punish, fromDaily: false, games: review.index, analyses: analyses) != nil,
               pair.punish.eligibleForStudy(in: review.index, analyses: analyses) {
                punishments.insert(ply)
            }
            if moment.grade(in: analyses) != nil { candidates.append(moment) }
        }
        let prior = StudyAttempts(practice.attempts)
        let ordered = candidates.sorted { review.priority($0.id) < review.priority($1.id) }
        var choices = [GameMoment]()
        for grade in [Assessment.Grade.miss, .sound, .miss, .sound, .miss] {
            if choices.count == 3 { break }
            if let candidate = ordered.first(where: { moment in
                !Task.isCancelled && moment.grade(in: analyses) == grade &&
                    choices.allSatisfy { abs($0.ply - moment.ply) >= 4 && $0.position.practiceKey != moment.position.practiceKey } &&
                    moment.position.legalMoves.count > 1 &&
                    !practice.droppedGameReview(moment.id, in: review.index, analyses: analyses, prior: prior) &&
                    review.allows(moment)
            }) {
                choices.append(candidate)
            }
        }
        guard !Task.isCancelled else { return nil }
        return GamePractice(gameID: current.id, revision: revision, decisions: choices.map(\.id), punishments: punishments,
                            nextChange: practice.nextReviewChange(after: now))
    }
}

extension Library {
    package func beginGamePractice(_ plan: GamePractice, punish episode: MistakeEpisode? = nil, now: Date = .now) -> Bool {
        finishPendingWrite()
        guard plan.revision == changeNumber, now < plan.nextChange, !practice.hasSavedSession, !labBlocksOtherPractice,
              lab.current == nil, !reportingGames.contains(plan.gameID) else { return false }
        guard let episode else { return beginDecisions(plan.decisions.shuffled(), minutes: 0, fromInsights: true) }
        var exposure: Set<String>?
        guard plan.gameID == episode.gameID, plan.punishments.contains(episode.ply),
              let prompt = practice.assignment(episode.punish, mode: .punish, guided: false, delay: nil,
                                               games: gamesByID, analyses: analyses, exposure: &exposure, now: now),
              prompt.episode.id == episode.id else { return false }
        return edit { $0.active = PracticeSet(items: [episode.punish], minutes: 0, pairs: [episode.punish: prompt]) }
    }
}
