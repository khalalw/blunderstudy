import Foundation

/// A named set stays within the reviewed game, even when a position is skipped.
/// Use the same practice and schedule filters as Insights. Separate nearby moves
/// so showing one answer is less likely to give away the next decision.
package struct GamePractice: Sendable {
    private let source: LibraryGame
    private let analysis: GameAnalysis
    package let decisions: [Exercise]
    package let punishments: Set<Int>
    package let nextChange: Date

    package func matches(_ item: LibraryGame) -> Bool {
        source.id == item.id && source.side == item.side && source.imported == item.imported && source.game.raw == item.game.raw
    }

    @concurrent package static func prepare(_ item: LibraryGame, practice: Practice,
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
            if let pair = job.episode(at: ply), review.allowsPunishment(pair, exclusions: exclusions) {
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
                    review.allowsDecision(moment, prior: prior)
            }) {
                choices.append(candidate)
            }
        }
        guard !Task.isCancelled else { return nil }
        return GamePractice(source: current, analysis: job, decisions: choices.map(\.id), punishments: punishments,
                            nextChange: practice.nextReviewChange(after: now))
    }

    // A checkpoint can change another move in this very game. Compare the
    // evidence for the displayed choices, without reranking or substituting any.
    @MainActor fileprivate func current(in library: Library, punish episode: MistakeEpisode?, now: Date) -> Bool {
        guard now < nextChange, !library.reportingGames.contains(source.id),
              let item = library.gamesByID[source.id], matches(item),
              let job = library.analyses[source.id], job.gameID == source.id else { return false }
        func unchanged(_ ply: Int) -> Bool {
            !job.disputed(ply) && job.reportMove(at: ply) == analysis.reportMove(at: ply) &&
                job.grade(at: ply) == analysis.grade(at: ply) && job.episode(at: ply) == analysis.episode(at: ply) &&
                job.ending(at: ply) == analysis.ending(at: ply) && job.mixed?[ply]?.qualified == analysis.mixed?[ply]?.qualified &&
                job.puzzleChecks?[ply] == analysis.puzzleChecks?[ply]
        }
        let review = ReportPractice(library.practice, games: library.games, analyses: library.analyses, now: now)
        if let episode {
            guard episode.gameID == item.id, punishments.contains(episode.ply),
                  analysis.episode(at: episode.ply) == episode, unchanged(episode.ply), unchanged(episode.ply + 1),
                  !review.practice.insightDisputed(episode.prevent) else { return false }
            let exclusions = DeckExclusions(review.practice, in: review.index, at: now)
            return review.allowsPunishment(episode, exclusions: exclusions)
        }
        let prior = StudyAttempts(review.practice.attempts)
        return !decisions.isEmpty && decisions.allSatisfy { id in
            guard case let .game(_, ply) = id, unchanged(ply), !review.practice.insightDisputed(id) else { return false }
            return review.allowsDecision(GameMoment(item: item, ply: ply), prior: prior)
        }
    }
}

private extension ReportPractice {
    func allowsDecision(_ moment: GameMoment, prior: StudyAttempts) -> Bool {
        moment.position.legalMoves.count > 1 &&
            !practice.droppedGameReview(moment.id, in: index, analyses: analyses, prior: prior) && allows(moment)
    }

    func allowsPunishment(_ pair: MistakeEpisode, exclusions: DeckExclusions) -> Bool {
        guard let board = pair.punish.practiceKey(in: index) else { return false }
        return !exclusions.familyHolds.contains(pair.prevent) && !exclusions.familyHolds.contains(pair.punish) &&
            !exclusions.blockedBoards.contains(board) &&
            practice.eligiblePair(pair.punish, fromDaily: false, games: index, analyses: analyses) != nil &&
            pair.punish.eligibleForStudy(in: index, analyses: analyses)
    }
}

extension Library {
    package func beginGamePractice(_ plan: GamePractice, punish episode: MistakeEpisode? = nil, now: Date = .now) -> Bool {
        finishPendingWrite()
        guard !practice.hasSavedSession, !labBlocksOtherPractice, lab.current == nil,
              plan.current(in: self, punish: episode, now: now) else { return false }
        guard let episode else { return beginDecisions(plan.decisions.shuffled(), minutes: 0, fromInsights: true) }
        var exposure: Set<String>?
        guard let prompt = practice.assignment(episode.punish, mode: .punish, guided: false, delay: nil,
                                               games: gamesByID, analyses: analyses, exposure: &exposure, now: now),
              prompt.episode.id == episode.id else { return false }
        return edit { $0.active = PracticeSet(items: [episode.punish], minutes: 0, pairs: [episode.punish: prompt]) }
    }
}
