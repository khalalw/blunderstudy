import Foundation
import Synchronization

/// Capture the job versions alongside the planner's analyses, before it awaits
/// table verification. A background calculation must never read live versions.
struct DailyReports: Sendable {
    fileprivate struct GameInput: Equatable {
        let id: String
        let version: Int?
        let playedAt: Date?
    }

    fileprivate struct Key: Equatable {
        let games: [GameInput]
        let patternEdits: [Exercise: [PatternEdit]]?
        let pairDisputes: [Exercise: Date]?
        let mixedDisputes: [Exercise: Date]?
        let endings: Set<Exercise>
    }

    final class Cache: Sendable {
        fileprivate let entries = Mutex<[MaterialPool: (key: Key, report: SkillReport, revision: Int)]>([:])
    }

    private let cache: Cache
    private let analyses: [String: GameAnalysis]
    private let practice: Practice
    private let versions: [String: Int]
    private let revision: Int

    @MainActor init(_ library: Library) {
        cache = library.dailyReportCache
        revision = library.changeNumber
        analyses = library.analyses
        practice = library.practice
        var versions = [String: Int]()
        for id in analyses.keys { versions[id] = library.analysisVersion(for: id) }
        self.versions = versions
    }

    func report(items: [LibraryGame], confirmedEndings: Set<Exercise>) -> SkillReport? {
        guard !Task.isCancelled, let first = items.first else { return nil }
        let pool = MaterialPool(first)
        let games = items.map { GameInput(id: $0.id, version: versions[$0.id], playedAt: $0.game.playedAt) }
        let key = Key(games: games, patternEdits: practice.patternEdits, pairDisputes: practice.pairDisputes,
                      mixedDisputes: practice.mixedDisputes, endings: confirmedEndings)
        if let (saved, report, _) = cache.entries.withLock({ $0[pool] }), saved == key {
            return Task.isCancelled ? nil : report
        }

        // SkillReport can stop with partial counts. Compute outside the lock
        // and only publish completed results, keeping one entry per pool.
        let report = SkillReport(items: items, analyses: analyses, practice: practice,
                                 confirmedEndings: confirmedEndings, workers: min(4, Library.validationWorkers))
        guard !Task.isCancelled else { return nil }
        // An older snapshot may finish last. It can answer its own caller
        // but must never evict a more recent result.
        cache.entries.withLock { entries in
            guard !Task.isCancelled, entries[pool]?.revision ?? revision <= revision else { return }
            entries[pool] = (key, report, revision)
        }
        return report
    }
}
