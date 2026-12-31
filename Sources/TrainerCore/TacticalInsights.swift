import Foundation

/// One opportunity per confirmed mistake, independent of how the next move was played.
public struct TacticalInsights: Sendable {
    public struct Example: Identifiable, Sendable {
        public let mistake: GameMoment
        public let reply: GameMoment?
        public let effect: ReplyEffect
        public let loss: Double?
        public let phase: Skill
        public let time: Int?
        public var id: Exercise { mistake.id }
    }

    public struct Summary: Sendable {
        public let examples: [Example]
        public let full, partial, missed, unknown, forced, absent: Int
        public let measured: Int
        public let averageLoss: Double?
        public var resolved: Int { full + partial + missed }
        public var fullRate: Double? { rate(full) }
        public var missedRate: Double? { rate(missed) }
        private let games: Int

        private func rate(_ count: Int) -> Double? {
            guard unknown * 4 <= resolved,
                  SkillSummary.supportsRate(resolved: resolved, distinctGames: games) else { return nil }
            return Double(count) / Double(resolved)
        }

        init(_ examples: [Example]) {
            self.examples = examples
            var counts = [ReplyEffect: Int]()
            var graded = Set<String>(), scored = Set<String>()
            var total = 0.0, n = 0
            for example in examples {
                counts[example.effect, default: 0] += 1
                guard example.effect.classified else { continue }
                graded.insert(example.mistake.item.id)
                if let loss = example.loss {
                    scored.insert(example.mistake.item.id)
                    total += loss
                    n += 1
                }
            }
            full = counts[.full] ?? 0
            partial = counts[.partial] ?? 0
            missed = counts[.missed] ?? 0
            unknown = counts[.unknown] ?? 0
            forced = counts[.forced] ?? 0
            absent = counts[.absent] ?? 0
            games = graded.count
            measured = n
            let sufficient = SkillSummary.supportsRate(resolved: n, distinctGames: scored.count)
            averageLoss = sufficient && unknown * 4 <= n ? total / Double(n) : nil
        }
    }

    public private(set) var games = 0
    public private(set) var reviewedBothSides = 0
    public let yourReplies, theirReplies: Summary

    public init(items: [LibraryGame], analyses: [String: GameAnalysis], practice: Practice,
                pool: MaterialPool, days: Int? = nil, side: BoardPerspective? = nil, phase: Skill? = nil,
                clock: ConversionInsights.Clock? = nil, now: Date = .now) async {
        let sample = pool.insightGames(in: items, days: days, side: side, now: now)
        let verified = await EndgameTables.shared.confirmedChoices(items: sample, analyses: analyses, bothSides: true)
        var yours = [Example](), theirs = [Example]()
        for item in sample {
            if Task.isCancelled { break }
            guard ConversionInsights.Result(item) != nil else { continue }
            games += 1
            guard let job = analyses[item.id], job.gameID == item.id else { continue }
            let game = item.game
            let times = Dictionary(uniqueKeysWithValues: TimeUse(item).readings.map { ($0.id, $0) })
            var reviewedUs = false, reviewedThem = false
            for ply in game.moves.indices {
                if Task.isCancelled { break }
                let mistake = GameMoment(item: item, ply: ply)
                guard let review = job.reportMove(at: ply), !job.disputed(ply) else { continue }
                if mistake.ours { reviewedUs = true } else { reviewedThem = true }
                guard job.grade(at: ply) == .miss, mistake.position.legalMoves.count > 1,
                      !practice.pairDisputed(mistake.id),
                      let source = Evidence(mistake, review, job, practice, verified) else { continue }

                // Filters always describe the player's turn, even when Black made the first move.
                let ours = mistake.ours ? ply : ply + 1
                let time = times[ours]?.before
                let stage = TacticalProbe.phase(game.positions[ours], ply: ours)
                guard phase == nil || phase == stage, clock?.includes(time) != false else { continue }
                let reply = game.moves.indices.contains(ply + 1) ? GameMoment(item: item, ply: ply + 1) : nil
                let effect: ReplyEffect
                var loss: Double?
                if let reply {
                    if reply.position.legalMoves.count <= 1 {
                        effect = .forced
                    } else if let next = job.reportMove(at: reply.ply),
                              let response = Evidence(reply, next, job, practice, verified) {
                        (effect, loss) = source.compare(response)
                    } else {
                        effect = .unknown
                    }
                } else {
                    effect = .absent
                }
                let example = Example(mistake: mistake, reply: reply, effect: effect, loss: loss, phase: stage, time: time)
                if mistake.ours { theirs.append(example) } else { yours.append(example) }
            }
            if reviewedUs && reviewedThem { reviewedBothSides += 1 }
        }
        yourReplies = Summary(yours)
        theirReplies = Summary(theirs)
    }

    enum Evidence {
        case table(before: LabOutcome, after: LabOutcome)
        case engine(ReviewedMove, MatchedScores, Assessment.Grade)

        init?(_ moment: GameMoment, _ review: ReviewedMove, _ job: GameAnalysis, _ practice: Practice,
              _ verified: Set<Exercise>) {
            let ply = moment.ply
            let result = review.assessment
            guard result.playedLine.first == moment.item.game.moves[ply].uci,
                  let grade = job.grade(at: ply) else { return nil }
            if moment.ours, practice.contested(.skill(TacticalProbe.phase(moment.position, ply: ply)), at: moment.id) {
                return nil
            }
            if let ending = job.ending(at: ply) {
                guard verified.contains(moment.id), let before = ending.before?.labOutcome,
                      let played = ending.played?.labOutcome,
                      !moment.ours || !practice.contested(before == .win ? .conversion : .holding, at: moment.id)
                else { return nil }
                self = .table(before: before, after: played.opposite)
                return
            }
            guard result.exactReview != true, job.mixed?[ply]?.qualified?.exact != true,
                  job.episode(at: ply)?.exact != true, let scores = result.scores,
                  result.hasTrainingScores ? scores.stableValues : scores.usable,
                  grade != .miss || result.best != result.playedLine.first else { return nil }
            self = .engine(review, scores, grade)
        }

        func compare(_ response: Self) -> (ReplyEffect, Double?) {
            switch (self, response) {
            case let (.table(before, after), .table(best, obtained)) where after.opposite == best:
                return (EpisodeDetector.classify(baseline: before.opposite, best: best, obtained: obtained), nil)
            case let (.engine(source, prior, _), .engine(reply, next, grade)):
                // The roots face opposite ways. Compare at matching budgets and
                // require independent evidence that a meaningful gain was available.
                guard Self.engineName(source) == Self.engineName(reply),
                      source.assessment.searchProfile == reply.assessment.searchProfile,
                      source.assessment.comparisonBudgets == reply.assessment.comparisonBudgets,
                      abs(prior.earlyPlayed + next.earlyBest - 2000) <= 300,
                      abs(prior.played + next.best - 2000) <= 300,
                      prior.earlyBest + next.earlyBest > 2200, prior.best + next.best > 2200
                else { return (.unknown, nil) }
                // A sound human grade alone doesn't establish how much of the
                // engine's expected-score gain survived the reply.
                let early = next.earlyBest - next.earlyPlayed, late = next.best - next.played
                if grade == .sound, max(early, late) <= 60 { return (.full, next.loss) }
                guard min(early, late) > 200 else { return (.unknown, nil) }
                let effect = EpisodeDetector.classify(earlyGain: prior.earlyBest + next.earlyPlayed - 2000,
                                                      lateGain: prior.best + next.played - 2000)
                return (effect, effect.classified ? next.loss : nil)
            default:
                return (.unknown, nil)
            }
        }

        private static func engineName(_ review: ReviewedMove) -> Substring {
            // Only suspected misses receive the worker verification suffix.
            let suffix = WorkerReview.verification
            return review.engine.dropLast(review.engine.hasSuffix(suffix) ? suffix.count : 0)
        }
    }
}
