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

    @Test func rememberedPositionWaitsForACheckedReplacement() throws {
        let first = try fixture.game("1.d4 d5 2.c4", id: 1)
        let next = try fixture.game("1.e4 e5 2.Nf3", id: 2)
        let games = [first, next]
        var jobs = [first.id: try confirmedPracticeAnalysis(first)]
        var practice = Practice()
        let current = Exercise.game(first.id, 2)
        practice.start(items: [current], minutes: 5, games: games, analyses: jobs)
        #expect(practice.replaceRemembered(library: games, analyses: jobs) == false)
        #expect(practice.active?.current == current && practice.attempts.isEmpty)
        jobs[next.id] = try miss(next)
        try #require(practice.replaceRemembered(library: games, analyses: jobs) == true)
        let replacement = Exercise.game(next.id, 2)
        try #require(practice.requestHint(for: replacement, expectedPly: 0, library: games, analyses: jobs) == true)
        #expect(practice.answer?.hint == "b1c3")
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
                        exposed.id: attack(exposed, exposed: true), defended.id: attack(defended, exposed: false),
                        due.id: confirmedPracticeAnalysis(due), filler.id: confirmedPracticeAnalysis(filler),
                        duplicate.id: confirmedPracticeAnalysis(duplicate)]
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

extension PracticeSelectionTests {
    @MainActor @Test func dailyReportsFollowEvidenceAndCorrections() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let item = try fixture.game("1.e4 e5 2.Nf3", id: 1)
        let other = try fixture.game("1.d4 d5 2.Nf3", id: 2)
        library.games = [item, other]
        let job = try miss(item, paired: true)
        let pair = try #require(job.episode(at: 2))
        library.checkpoint([job, GameAnalysis(other)])
        let snapshot = DailyReports(library)
        library.checkpoint([try miss(other)])
        // An old plan finishing after a checkpoint must use its original versions.
        #expect(snapshot.report(items: library.games, confirmedEndings: [])?.checked == 1)
        func report() throws -> SkillReport {
            try #require(DailyReports(library).report(items: library.games, confirmedEndings: []))
        }
        #expect(try report().checked == 2)
        library.remove(other)
        #expect(try report().total == 2)
        #expect(try report().patterns.first?.examples.first?.reply == .absent)
        try #require(library.edit { $0.togglePairDispute(pair) })
        #expect(try report().patterns.first?.examples.first?.reply == nil)
        try #require(library.edit { $0.toggleFinding(.skill(.opening), at: pair.prevent) })
        #expect(try report().groups.first?.misses == 0)
        #expect(try report().patterns.first?.disputed == 1)
    }

    @MainActor @Test func dailyReportsFollowMixedDisputesAndConfirmedEndings() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let mixed = MixedDecisionTests()
        let game = try mixed.fixture(mixed.spanish)
        library.games = [game]
        library.checkpoint([try mixed.prepared(game)])
        func sampled() -> Bool {
            let report = DailyReports(library).report(items: [game], confirmedEndings: [])
            return report?.patterns.contains { $0.id == .sampled(.improvement) } == true
        }
        #expect(sampled())
        try #require(library.edit { $0.mixedDisputes = [.game(game.id, 4): mixed.now] })
        #expect(!sampled())

        let ending = try mixed.fixture("[SetUp \"1\"]\n[FEN \"1k6/8/8/K7/4P3/8/8/8 w - - 0 1\"]\n\n1.Kb4 Ka7 1-0")
        let move = GameReportTests().move(played: "a5b4", best: "a5b6", before: 2000, after: 1000)
        var job = GameAnalysis(ending)
        try job.record(move, at: 0, in: ending)
        job.add(EndingReview(rules: 1, catalog: EndgameTables.catalog, reviewed: move.checked,
                             checked: mixed.now, before: .win, best: nil, played: .draw), at: 0)
        library.games.append(ending)
        library.checkpoint([job])
        let reports = DailyReports(library)
        func conversions(_ confirmed: Set<Exercise>) -> Int? {
            reports.report(items: [ending], confirmedEndings: confirmed)?.patterns.first { $0.id == .conversion }?.misses
        }
        #expect(conversions([]) == nil)
        #expect(conversions([.game(ending.id, 0)]) == 1)
    }

    @MainActor @Test func partialReportsAndPreviousLibrariesCannotSupplyToday() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let item = try fixture.game("1.e4 e5 2.Nf3", id: 1)
        let library = Library()
        library.games = [item]
        library.analyses = [item.id: try miss(item)]
        let previous = DailyReports(library)
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return previous.report(items: [item], confirmedEndings: [])
        }
        #expect(await cancelled.value == nil)
        #expect(previous.report(items: [item], confirmedEndings: [])?.checked == 1)
        let file = folder.appendingPathComponent("different.sqlite")
        try LocalStore(file: file).save(adding: [item.record], practice: JSONEncoder().encode(Practice()),
                                        revision: 0, analyses: [GameAnalysis(item)])
        await library.open(file: file)
        try #require(library.ready && library.analysisVersion(for: item.id) == 0)
        #expect(DailyReports(library).report(items: library.games, confirmedEndings: [])?.checked == 0)
        let cache = library.dailyReportCache
        _ = try await library.compactHistory()
        #expect(cache !== library.dailyReportCache)
    }
}

extension PracticeSelectionTests {
    @MainActor @Test func parallelReportsPreserveTheFirstEncounterAndSeededDraw() throws {
        let (games, jobs) = try startupGames(count: 40, analyses: 40, plies: 24)
        let library = Library()
        library.useTemporaryLibrary()
        library.games = games
        library.checkpoint(jobs)
        let analyses = library.analyses
        let now = games[0].imported
        let practice = library.practice
        let snapshot = DailyReports(library)
        let parallel = try #require(snapshot.report(items: games, confirmedEndings: []))
        let serial = SkillReport(items: games, analyses: analyses)
        #expect(parallel.checked == serial.checked && parallel.total == serial.total)
        #expect(parallel.groups.map { $0.examples.map(\.id) } == serial.groups.map { $0.examples.map(\.id) })
        #expect(parallel.patterns.map(\.id) == serial.patterns.map(\.id))
        for (a, b) in zip(parallel.patterns, serial.patterns) {
            #expect(a.examples.map(\.id) == b.examples.map(\.id))
            #expect(a.eligibleForFocus == b.eligibleForFocus && a.misses == b.misses && a.repeats == b.repeats)
        }
        var left = DailyRandom(state: 57), right = left
        let ordered = practice.queue(personal: true, library: games, minutes: 20, now: now,
                                     analyses: analyses, using: &left)
        let cached = practice.queue(personal: true, library: games, minutes: 20, now: now,
                                    analyses: analyses, reports: snapshot, using: &right)
        #expect(!ordered.isEmpty && ordered == cached && left.state == right.state)
    }

    @MainActor @Test func lateReportCannotReplaceNewerDisputeEvidence() throws {
        let item = try fixture.game("1.e4 e5 2.Qh5 Nf6 3.Nc3", id: 3)
        let library = Library()
        library.useTemporaryLibrary()
        library.games = [item]
        var job = try attack(item, exposed: true)
        library.checkpoint([job])
        let old = DailyReports(library)
        job.toggleDispute(4)
        library.checkpoint([job])
        let current = DailyReports(library)
        let saved = try #require(current.report(items: [item], confirmedEndings: []))
        #expect(saved.disputed == 1)
        #expect(old.report(items: [item], confirmedEndings: [])?.disputed == 0)
        let reused = try #require(current.report(items: [item], confirmedEndings: []))
        #expect(reused.disputed == 1)
        // Getting the right count via a second rebuild would mask an eviction.
        let hit = saved.groups.withUnsafeBufferPointer { original in
            reused.groups.withUnsafeBufferPointer { original.baseAddress == $0.baseAddress }
        }
        #expect(hit)
    }
}
