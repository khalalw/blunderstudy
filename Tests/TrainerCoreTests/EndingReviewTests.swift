import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct EndingReviewTests {
    private func fixture(_ pgn: String, side: BoardPerspective = .white) throws -> LibraryGame {
        LibraryGame(game: try #require(PGN.parse(Data(pgn.utf8)).games.first), side: side, imported: .distantPast)
    }

    private func review(_ item: LibraryGame, ply: Int, date: Date = .now) throws -> ReviewedMove {
        let d = try #require(Decision(.game(item.id,ply), library: [item]))
        let move = d.example.uci
        let targets = MaterialProbe(position: d.position, previous: d.previous).targets
        let result = Assessment(best: move, bestLine: [move], playedLine: [move], verdict: "Fixture",
                                detail: "", stable: true, material: .init(targets, targets.isEmpty ? .clear : .uncertain, "Fixture"))
        return ReviewedMove(assessment: result, engine: "Fixture", checked: date)
    }

    @Test func engineLeaderCannotOverrideAnExactMiss() throws {
        let item = try fixture("[SetUp \"1\"]\n[FEN \"1k6/8/8/K7/4P3/8/8/8 w - - 0 1\"]\n\n1.Kb4 Ka7 1-0")
        let original = GameReportTests().move(played: "a5b4", best: "a5b4", before: 2000, after: 2000)
        var job = GameAnalysis(item)
        try job.record(original, at: 0, in: item)
        job.add(EndingReview(rules: 1, catalog: EndgameTables.catalog, reviewed: original.checked,
                             checked: .now, before: .win, best: nil, played: .draw), at: 0)
        let jobs = [item.id: job]
        #expect(GameMoment(item: item, ply: 0).grade(in: jobs) == .miss)
        let report = GameReport(item: item, analysis: job)
        #expect(report.turningPoints == [0] && !report.canPractice(0, item: item))
        var practice = Practice()
        practice.start(items: [.game(item.id, 0)], minutes: 5)
        practice.submit(item.game.moves[0], library: [item], analyses: jobs)
        #expect(practice.answer?.uci == "a5b4" && practice.answer?.score == nil)
        #expect(job.results[0]?.assessment.grade == .sound)
    }

    @Test func evidenceTiedToOriginalAnalysisAndPreservedOnReplacement() throws {
        let item = try fixture("[SetUp \"1\"]\n[FEN \"k7/8/1K6/8/8/8/8/7R w - - 0 1\"]\n\n1.Rh8# 1-0")
        var job = GameAnalysis(item)
        let first = try review(item, ply: 0, date: .distantPast)
        try job.record(first, at: 0, in: item)
        let evidence = EndingReview(rules: EndingReview.version, catalog: EndgameTables.catalog,
                                    reviewed: first.checked, checked: .now, before: .win, best: nil, played: .loss)
        job.add(evidence, at: 0)
        job.add(evidence, at: 0)
        #expect(job.endings?[0]?.count == 1)
        try job.record(review(item, ply: 0), at: 0, in: item)
        #expect(!job.hasEnding(at: 0))
        #expect(job.earlier?[0]?.first?.checked == first.checked)
        #expect(job.endings?[0]?.first == evidence)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func conversionCountsOnlyVerifiedOutcomesFromThePlayersSide() async throws {
        let item = try fixture("[SetUp \"1\"]\n[FEN \"1k6/8/8/K7/4P3/8/8/8 w - - 0 1\"]\n\n1.Kb4 Ka7 1-0")
        let key = Exercise.game(item.id, 0)
        var job = GameAnalysis(item)
        let original = try review(item, ply: 0)
        try job.record(original, at: 0, in: item)
        let correct = EndingReview(rules: 1, catalog: EndgameTables.catalog, reviewed: original.checked,
                                   checked: .now, before: .win, best: nil, played: .draw)
        job.add(correct, at: 0)
        let jobs = [item.id: job]
        let checked = await EndgameTables.shared.confirmedChoices(items: [item], analyses: jobs)
        #expect(checked == [key])
        let report = SkillReport(items: [item], analyses: jobs, confirmedEndings: checked)
        #expect(report.patterns.first { $0.id == .conversion }?.misses == 1)
        #expect(!SkillReport(items: [item], analyses: jobs).patterns.contains { $0.id == .conversion })
    }

    @Test func rulesChangeRechecksOnlyOutdatedMovesOnce() throws {
        let item = try fixture("1.e4 e5 2.Nf3 Nc6 1-0")
        var job = GameAnalysis(item)
        for ply in item.playerPlies {
            try job.record(review(item, ply: ply), at: ply, in: item)
        }
        var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String:Any])
        saved["requestedRules"] = 0
        var results = try #require(saved["results"] as? [String:[String:Any]])
        results["2"]?["rules"] = 0
        saved["results"] = results
        var old = try JSONDecoder().decode(GameAnalysis.self, from: JSONSerialization.data(withJSONObject: saved))
        let queued = old.queueUpgrade(in: item)
        #expect(queued)
        #expect(old.pending(in: item) == [2])
        old.set(.paused)
        let requeued = old.queueUpgrade(in: item)
        #expect(!requeued && old.state == .paused)
        old.set(.queued)
        try old.record(review(item, ply: 2), at: 2, in: item)
        #expect(old.state == .idle && old.pending(in: item).isEmpty)
        #expect(old.earlier?[2]?.first?.checked == job.results[2]?.checked)
        #expect(old.earlier?[0] == nil)
        let repeated = old.queueUpgrade(in: item)
        #expect(!repeated)
    }

    @Test func disputedLegacyQueueRestoresWithoutReviewingTheDispute() async throws {
        let item = try fixture("1.e4 e5 2.Qh5 Nf6 3.Nc3 1-0")
        var job = GameAnalysis(item)
        for ply in item.playerPlies {
            try job.record(review(item, ply: ply), at: ply, in: item)
        }
        job.toggleDispute(4)
        try #require(job.disputed(4))
        var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String:Any])
        var results = try #require(saved["results"] as? [String:[String:Any]])
        results["4"]?["compared"] = nil
        saved["results"] = results
        for state in [GameAnalysis.State.queued, .paused] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("Library.sqlite")
            saved["state"] = state.rawValue
            let old = try JSONDecoder().decode(GameAnalysis.self, from: JSONSerialization.data(withJSONObject: saved))
            try LocalStore(file: file).save(adding: [item.record], practice: JSONEncoder().encode(Practice()),
                                            revision: 0, analyses: [old])
            let library = Library()
            await library.open(file: file)
            try #require(library.ready)
            #expect(!library.hasQueuedAnalysis)
            #expect(library.analyses[item.id]?.disputed(4) == true)
            library.toggleDispute(gameID: item.id, ply: 4)
            #expect(library.analyses[item.id]?.state == state)
            #expect(library.analyses[item.id]?.pending(in: item) == [4])
        }
    }

    @Test func endingScanStaysCurrentAcrossPracticeSavesOnly() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library()
        await library.open(file: folder.appendingPathComponent("test.sqlite"))
        let tables = EndgameTables(directory: folder)
        let item = try fixture("1.e4 e5 1-0")
        library.confirmImport([item], analyze: false)
        let scanned = try #require(await library.refreshEndings(using: tables))
        try #require(library.edit { $0.scheduleReview(.game(item.id, 0), days: 1) })
        #expect(library.analysisChangeNumber == scanned)
        #expect(await library.refreshEndings(using: tables) == scanned)

        var job = GameAnalysis(item)
        try job.record(review(item, ply: 0), at: 0, in: item)
        library.checkpoint([job])
        #expect(library.analysisChangeNumber != scanned)
        let latest = try #require(await library.refreshEndings(using: tables))
        #expect(latest == library.analysisChangeNumber)
        library.remove(item)
        #expect(library.analysisChangeNumber != latest)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERIFY_SYZYGY"] == "1"))
    func automaticRecheckIsScopedAndDurable() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Library.sqlite")
        let ending = try fixture("[SetUp \"1\"]\n[FEN \"k7/8/1K6/8/8/8/8/7R w - - 0 1\"]\n\n1.Rh8# 1-0")
        let other = try fixture("1.e4 e5 1-0")
        let pending = try fixture("1.d4 d5 1-0")
        let store = try LocalStore(file: file)
        var practice = Practice()
        let exercise = Exercise.game(ending.id,0)
        practice.scheduleReview(exercise, days: 3)
        let raw = try JSONEncoder().encode(practice)
        let jobs = try [ending,other].map { item in
            var job = GameAnalysis(item)
            try job.record(review(item, ply: 0), at: 0, in: item)
            return job
        }
        try store.save(adding: [ending.record,other.record], practice: raw, revision: 0, analyses: jobs)
        let library = Library()
        await library.open(file: file)
        library.confirmImport([pending], analyze: true)
        #expect(await library.refreshEndings() == nil)
        #expect(library.nextAnalysis(session: UUID())?.gameID == pending.id)
        library.setAnalysis(.paused, for: [pending])
        let missing = EndgameTables(directory: folder)
        let revision = library.analysisChangeNumber
        #expect(await library.refreshEndings(using: missing) == revision)
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await library.refreshEndings()
        }
        #expect(await cancelled.value == nil)
        let practiceBefore = try store.read().practice
        #expect(await library.refreshEndings() == revision+1)
        let endingJob = try #require(library.analyses[ending.id])
        #expect(endingJob.ending(at: 0)?.before == .win)
        #expect(endingJob.ending(at: 0)?.played == .loss)
        #expect(await missing.comparison(item: ending, job: endingJob, index: 0) == nil)
        #expect(await EndgameTables.shared.comparison(item: ending, job: endingJob, index: 0) != nil)
        #expect(library.analyses[other.id]?.generation == jobs[1].generation)
        #expect(library.analyses[pending.id]?.state == .paused)
        let reopened = Library()
        await reopened.open(file: file)
        #expect(await reopened.refreshEndings() == reopened.analysisChangeNumber)
        #expect(reopened.analyses[ending.id]?.endings?[0]?.count == 1)
        #expect(reopened.practice.dueDate(exercise) == practice.dueDate(exercise))
        #expect(try store.read().practice == practiceBefore)
        reopened.remove(ending)
        _ = await reopened.refreshEndings()
        #expect(reopened.analyses[ending.id] == nil)
    }
}
