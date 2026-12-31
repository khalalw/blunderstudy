import Foundation

/// One opportunity per confirmed mistake, independent of how the next move was played.
public struct TacticalInsights: Sendable {
    /// A small available gain says nothing about the quality of the reply.
    public enum Outcome: Hashable, Sendable {
        case noChance
        case reply(ReplyEffect)

        public var label: String {
            switch self {
            case .noChance: "No real chance"
            case .reply(let effect): effect.rawValue
            }
        }
    }

    public struct Example: Identifiable, Sendable {
        public let mistake: GameMoment
        public let reply: GameMoment?
        public let outcome: Outcome
        public let loss: Double?
        public let phase: Skill
        public let time: Int?
        public var id: Exercise { mistake.id }
        /// A report link identifies the mistake. The practice board must belong to the player.
        package var practiceMoment: GameMoment? {
            guard effect?.classified == true else { return nil }
            return mistake.ours ? mistake : reply
        }
        public var effect: ReplyEffect? {
            guard case let .reply(effect) = outcome else { return nil }
            return effect
        }
    }

    public struct Summary: Sendable {
        public let examples: [Example]
        public let full, partial, missed, unknown, forced, absent, noChance: Int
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
            var counts = [Outcome: Int]()
            var graded = Set<String>(), scored = Set<String>()
            var total = 0.0, n = 0
            for example in examples {
                counts[example.outcome, default: 0] += 1
                guard example.effect?.classified == true else { continue }
                graded.insert(example.mistake.item.id)
                if let loss = example.loss {
                    scored.insert(example.mistake.item.id)
                    total += loss
                    n += 1
                }
            }
            full = counts[.reply(.full)] ?? 0
            partial = counts[.reply(.partial)] ?? 0
            missed = counts[.reply(.missed)] ?? 0
            unknown = counts[.reply(.unknown)] ?? 0
            forced = counts[.reply(.forced)] ?? 0
            absent = counts[.reply(.absent)] ?? 0
            noChance = counts[.noChance] ?? 0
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
                endgameType: EndgameType? = nil, clock: ConversionInsights.Clock? = nil,
                material: CompareInsights.Material? = nil, now: Date = .now) async {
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
            func grade(_ review: ReviewedMove, at ply: Int) -> Assessment.Grade? {
                let grade = job.grade(at: ply)
                if grade == .miss, !job.hasEnding(at: ply),
                   review.assessment.best == review.assessment.playedLine.first { return nil }
                return grade
            }
            var reviewedUs = false, reviewedThem = false
            for ply in game.moves.indices {
                if Task.isCancelled { break }
                let mistake = GameMoment(item: item, ply: ply)
                guard let review = job.reportMove(at: ply), !job.disputed(ply) else { continue }
                if mistake.ours { reviewedUs = true } else { reviewedThem = true }
                guard grade(review, at: ply) == .miss, mistake.position.legalMoves.count > 1,
                      !practice.pairDisputed(mistake.id),
                      let source = Evidence(mistake, review, job, practice, verified) else { continue }

                // Filters always describe the player's turn, even when Black made the first move.
                let ours = mistake.ours ? ply : ply + 1
                let time = times[ours]?.before
                let decision = GameMoment(item: item, ply: ours)
                guard clock?.includes(time) != false,
                      decision.matches(phase: phase, endgameType: endgameType, material: material) else { continue }
                let stage = game.phases.at(ours)
                let reply = game.moves.indices.contains(ply + 1) ? GameMoment(item: item, ply: ply + 1) : nil
                let outcome: Outcome
                var loss: Double?
                if let reply {
                    if reply.position.legalMoves.count <= 1 {
                        outcome = .reply(.forced)
                    } else if let next = job.reportMove(at: reply.ply),
                              let response = Evidence(reply, next, job, practice, verified) {
                        (outcome, loss) = source.compare(response, grade: grade(next, at: reply.ply))
                    } else {
                        outcome = .reply(.unknown)
                    }
                } else {
                    outcome = .reply(.absent)
                }
                let example = Example(mistake: mistake, reply: reply, outcome: outcome, loss: loss, phase: stage, time: time)
                if mistake.ours { theirs.append(example) } else { yours.append(example) }
            }
            if reviewedUs && reviewedThem { reviewedBothSides += 1 }
        }
        yourReplies = Summary(yours)
        theirReplies = Summary(theirs)
    }

    enum Evidence {
        case table(before: LabOutcome, after: LabOutcome)
        case engine(ReviewedMove)

        init?(_ moment: GameMoment, _ review: ReviewedMove, _ job: GameAnalysis, _ practice: Practice,
              _ verified: Set<Exercise>) {
            let ply = moment.ply
            let result = review.assessment
            guard !job.disputed(ply), result.playedLine.first == moment.item.game.moves[ply].uci else { return nil }
            if moment.ours, practice.contested(.skill(moment.item.game.phases.at(ply)), at: moment.id) {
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
                  result.reviewEvidence == nil ? scores.usable : scores.valid && result.reviewEvidence?.valid == true
            else { return nil }
            self = .engine(review)
        }

        func compare(_ response: Self, grade: @autoclosure () -> Assessment.Grade?) -> (Outcome, Double?) {
            let unclear: (Outcome, Double?) = (.reply(.unknown), nil)
            switch (self, response) {
            case let (.table(before, after), .table(best, obtained)) where after.opposite == best:
                let effect = EpisodeDetector.classify(baseline: before.opposite, best: best, obtained: obtained)
                return (.reply(effect), nil)
            case let (.engine(source), .engine(reply)):
                let prior = source.assessment, next = reply.assessment
                guard Self.engineName(source) == Self.engineName(reply),
                      prior.searchProfile == next.searchProfile,
                      prior.comparisonBudgets == next.comparisonBudgets else { return unclear }

                switch (prior.reviewEvidence, next.reviewEvidence) {
                case let (mistake?, response?):
                    let early = Gain(mistake.early, response.early)
                    let late = Gain(mistake.late, response.late)
                    guard early.agrees, late.agrees else { return unclear }
                    guard min(early.available, late.available) > 10 else { return (.noChance, nil) }
                    guard let grade = grade() else { return unclear }
                    if max(early.kept, late.kept) <= 3 { return (.reply(.missed), response.loss) }
                    let kept = min(early.kept, late.kept)
                    let close = max(response.early.loss, response.late.loss) <= 3
                    if grade == .sound, kept > 10 || close { return (.reply(.full), response.loss) }
                    if kept > 3 { return (.reply(.partial), response.loss) }
                    return unclear
                case (nil, nil):
                    guard let a = prior.scores, let b = next.scores, let grade = grade() else { return unclear }
                    return (.reply(Self.legacy(a, b, grade)), nil)
                default:
                    return unclear
                }
            default:
                return unclear
            }
        }

        // Both roots use the mover's point of view. Flip the earlier side
        // before comparing its best move and played move with the reply.
        private struct Gain {
            let agrees: Bool
            let available, kept: Double

            init(_ mistake: ReviewStanding, _ reply: ReviewStanding) {
                agrees = abs(mistake.played.chance + reply.best.chance - 100) <= 15
                available = mistake.best.chance + reply.best.chance - 100
                kept = mistake.best.chance + reply.played.chance - 100
            }
        }

        // Older reviews stored only 2W + D. Preserve their classifications,
        // but never mix their losses into the win-chance average.
        private static func legacy(_ prior: MatchedScores, _ next: MatchedScores,
                                   _ grade: Assessment.Grade) -> ReplyEffect {
            guard abs(prior.earlyPlayed + next.earlyBest - 2000) <= 300,
                  abs(prior.played + next.best - 2000) <= 300,
                  prior.earlyBest + next.earlyBest > 2200, prior.best + next.best > 2200 else { return .unknown }
            let early = next.earlyBest - next.earlyPlayed, late = next.best - next.played
            if grade == .sound, max(early, late) <= 60 { return .full }
            guard min(early, late) > 200 else { return .unknown }
            return EpisodeDetector.classify(earlyGain: prior.earlyBest + next.earlyPlayed - 2000,
                                            lateGain: prior.best + next.played - 2000)
        }

        private static func engineName(_ review: ReviewedMove) -> Substring {
            let suffix = WorkerReview.verification
            let name = review.engine.dropLast(review.engine.hasSuffix(suffix) ? suffix.count : 0)
            if name.hasPrefix("Stockfish "), let marker = name.range(of: " · remote · ") {
                return name[..<marker.lowerBound]
            }
            return name
        }
    }
}
