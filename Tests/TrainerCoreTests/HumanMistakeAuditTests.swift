import CSQLite
import Foundation
import Testing
@testable import TrainerCore

/// MISTAKE_AUDIT_COPY must point to a private directory containing a disposable snapshot.sqlite.
/// Only MISTAKE_AUDIT_EXAMPLES=1 also writes private examples alongside it.
struct HumanMistakeAuditTests {
    private enum Failure: Error {
        case invalidCopy, readOrWrite, upgrade, games, grades, history, schedule, selection
    }

    private enum Bucket: String {
        case both, originalOnly, humanOnly, neither, unavailable

        init(_ assessment: Assessment) {
            guard assessment.reviewEvidence?.valid == true, assessment.scores?.valid == true,
                  assessment.exactReview != true else { self = .unavailable; return }
            // An abstention is not a flag on that scale. Missing scores are excluded above.
            switch (assessment.grade == .miss, assessment.humanMistake == true) {
            case (true, true): self = .both
            case (true, false): self = .originalOnly
            case (false, true): self = .humanOnly
            case (false, false): self = .neither
            }
        }
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MISTAKE_AUDIT_COPY"] != nil))
    func compareSavedSearches() async throws {
        // Keep paths and model values out of test failure diagnostics as well as stdout.
        do { try await audit() }
        catch let failure as Failure { throw failure }
        catch { throw Failure.readOrWrite }
    }

    @MainActor private func audit() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MISTAKE_AUDIT_COPY"], !path.isEmpty else { throw Failure.invalidCopy }
        let examples = env["MISTAKE_AUDIT_EXAMPLES"] == "1"
        let folder = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        let file = folder.appendingPathComponent("snapshot.sqlite")
        guard file.resolvingSymlinksInPath() == file else { throw Failure.invalidCopy }
        let scratch = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: scratch) }
        let copy = scratch.appendingPathComponent("upgrade.sqlite")
        let before = try Connection.open(path: file.path, flags: SQLITE_OPEN_READONLY) { db in
            try db.transaction(readOnly: true) { db in
                let version = try db.number("PRAGMA user_version")
                guard version == LocalStore.schemaVersion else { throw Failure.invalidCopy }
                try db.backup(to: copy)
                return try LocalStore.snapshot(db, recover: false)
            }
        }
        guard before.failureCount == 0, before.protected.isEmpty else { throw Failure.invalidCopy }
        let library = Library()
        await library.open(file: copy)
        guard library.ready, !library.temporary, library.problem == nil else { throw Failure.upgrade }
        let games = library.games, analyses = library.analyses, practice = library.practice
        let after = try LocalStore(file: copy).snapshot()
        guard before.games == after.games, games.map(\.record) == before.games else { throw Failure.games }
        let original = before.practice ?? Practice()
        guard before.rawPractice == after.rawPractice, practice.attempts == original.attempts,
              practice.thoughts == original.thoughts, practice.measurements?.records == original.measurements?.records
        else { throw Failure.history }
        let schedule = practice.schedule
        guard schedule.count == original.schedule.count, original.schedule.allSatisfy({ item, prior in
            guard let current = schedule[item] else { return false }
            return current.due == prior.due && current.manual == prior.manual && current.card == prior.card
        }) else { throw Failure.schedule }
        let saved = Dictionary(uniqueKeysWithValues: after.analyses.map { ($0.gameID, $0) })
        guard before.analyses.count == analyses.count, saved.count == analyses.count else { throw Failure.grades }
        for job in before.analyses {
            guard let game = library.gamesByID[job.gameID], let live = analyses[job.gameID],
                  let stored = saved[job.gameID] else { throw Failure.grades }
            for ply in game.game.moves.indices {
                let score = job.reportMove(at: ply)?.assessment
                guard score == live.reportMove(at: ply)?.assessment, score == stored.reportMove(at: ply)?.assessment
                else { throw Failure.grades }
            }
        }

        var totals = try reviewCounts(practice, games: games, analyses: analyses)
        totals["upgrade.games"] = games.count
        totals["upgrade.answers"] = practice.attempts.count
        totals["removedBy75"] = 0
        totals["originalMisses"] = 0
        totals["humanMisses"] = 0
        var samples = [Bucket: [String]]()
        for item in games {
            guard let job = analyses[item.id] else { continue }
            let pool = item.isSparring ? "sparring" : "personal"
            totals["\(pool).games", default: 0] += 1
            var sampled = Set<Bucket>()
            for ply in item.playerPlies {
                guard !job.disputed(ply), let result = job.results[ply]?.assessment else { continue }
                let bucket = Bucket(result)
                totals["\(pool).\(bucket.rawValue)", default: 0] += 1
                if bucket == .originalOnly || bucket == .both { totals["originalMisses", default: 0] += 1 }
                if bucket == .humanOnly || bucket == .both { totals["humanMisses", default: 0] += 1 }
                let moment = GameMoment(item: item, ply: ply)
                if moment.grade(in: analyses) == .miss, !moment.position.smallEnding,
                   item.automaticPractice, result.hasTrainingScores,
                   moment.id.eligibleForStudy(in: library.gamesByID, analyses: analyses) {
                    guard let decision = Decision(moment.id, library: library.gamesByID),
                          decision.originalAnswer(decision.example, in: analyses)?.grade == .miss
                    else { throw Failure.selection }
                    totals["verifiedReplays", default: 0] += 1
                }
                if bucket == .humanOnly && result.grade == nil {
                    totals["previouslyUngraded", default: 0] += 1
                }
                if bucket == .originalOnly && result.humanMistake == nil {
                    totals["oldOnlyAbstained", default: 0] += 1
                }
                guard let evidence = result.reviewEvidence,
                      let early = evidence.early.humanLoss, let late = evidence.late.humanLoss,
                      let scores = result.scores else { continue }
                if min(early, late) > 10 && !scores.stableValues {
                    totals["unstable", default: 0] += 1
                }
                if min(early, late) > 10 && result.humanMistake == false {
                    totals["removedBy75", default: 0] += 1
                    totals["\(pool).removedBy75", default: 0] += 1
                }

                // Five different games per group. No names, game IDs, PGNs or ratings.
                guard examples, bucket != .neither, bucket != .unavailable, !item.isSparring, !job.hasEnding(at: ply),
                      samples[bucket, default: []].count < 5, !sampled.contains(bucket),
                      scores.usable, !result.alreadyLostForStudy else { continue }
                let board = item.game.positions[ply]
                guard let best = board.parse(result.best) else { throw EngineProbe.Failure.invalidResponse }
                let old = [scores.earlyBest - scores.earlyPlayed, scores.best - scores.played]
                let fields = [bucket.rawValue, board.fen, item.game.san[ply], board.san(best),
                              String(Double(old[0]) / 20), String(Double(old[1]) / 20), String(early), String(late)]
                samples[bucket, default: []].append(fields.joined(separator: "\t"))
                sampled.insert(bucket)
            }
        }
        guard !analyses.isEmpty else { throw Failure.invalidCopy }
        if examples {
            let rows = samples.values.flatMap { $0 }.sorted()
            let output = folder.appendingPathComponent("examples.tsv")
            try Data(rows.joined(separator: "\n").utf8).write(to: output, options: .withoutOverwriting)
        }
        print(totals.keys.sorted().map { "\($0)=\(totals[$0] ?? 0)" }.joined(separator: " "))
    }

    private func reviewCounts(_ practice: Practice, games: [LibraryGame],
                              analyses: [String: GameAnalysis]) throws -> [String: Int] {
        let now = Date.now, index = games.indexed, prior = StudyAttempts(practice.attempts)
        let due = Set(practice.due(at: now))
        let dropped = Set(practice.reviewList.filter {
            practice.droppedGameReview($0, in: index, analyses: analyses, prior: prior)
        })
        // Reconstruct the previous selection filter, including existing holds and lost positions.
        let eligible = Set(practice.availableReviews(in: games, analyses: analyses, now: now).filter {
            $0.eligibleForStudy(in: index, analyses: analyses, prior: prior[$0])
        })
        let newlyOut = dropped.intersection(eligible)
        let today = practice.todayDecisions(in: games, analyses: analyses, now: now, prior: prior)
        guard Set(today) == eligible.intersection(due).subtracting(dropped) else { throw Failure.selection }
        return [
            "reviews.saved": practice.reviewList.count,
            "reviews.dropped": dropped.count,
            "reviews.droppedDue": dropped.intersection(due).count,
            "reviews.previouslyExcluded": dropped.subtracting(eligible).count,
            "reviews.newlyOut": newlyOut.count,
            "reviews.newlyOutDue": newlyOut.intersection(due).count,
            "reviews.remainingDue": today.count
        ]
    }
}
