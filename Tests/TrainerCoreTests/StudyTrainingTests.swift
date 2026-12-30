import Foundation
import Testing
@testable import TrainerCore

@MainActor
struct StudyTrainingTests {
    private func chapter() throws -> Study {
        var value = try Study.importing("1. e4 (1. d4 d5 2. c4) e5 2. Nf3 *", metadata: LabMetadata(title: "Two openings"))
        value.repertoireSide = .white
        value.go([])
        return value
    }

    @Test func sharedPromptsDoNotOverwriteTheOtherPathOrAddAttempts() throws {
        let study = try chapter()
        let paths = [["e2e4","e7e5","g1f3"], ["d2d4","d7d5","c2c4"]]
        let drill = try StudyDrill(study: study, item: nil, side: .white, start: [], lines: paths)
        #expect(drill.decisions.count == 3)
        #expect(drill.decisions[0].answers == ["e2e4", "d2d4"])
        #expect(drill.continuations(at: ["e2e4"]) == ["e7e5"])
        let library = Library()
        library.useTemporaryLibrary()
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill))
        let ids = library.practice.studyCards?.map(\.id)
        try #require(library.enrollStudy(drill))
        #expect(library.practice.studyCards?.map(\.id) == ids)
        #expect(library.practice.attempts.isEmpty)
        #expect(library.practice.schedule.isEmpty)
        let narrower = try StudyDrill(study: study, item: nil, side: .white, start: [], lines: [paths[0]])
        #expect(library.practice.changedResponses(in: narrower) == 1)
        try #require(library.enrollStudy(narrower))
        #expect(library.practice.studyCards?.first?.id != ids?.first)
        #expect(library.practice.studyCards?.last?.id == ids?.last)
        #expect(library.stopStudyReviews(study.id))
        #expect(library.practice.studyCards?.isEmpty == true)
        #expect(library.practice.studies.first?.nodes == study.nodes)
    }

    @Test func todayEnrollmentIsOptInAndRestartKeepsOneGrade() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("practice.sqlite")
        let references = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"))
        var library = Library()
        await library.open(file: file)
        var value = try chapter()
        try #require(library.saveStudy(value))
        let drill = try StudyDrill(study: value, item: nil, side: .black, start: ["e2e4"], lines: [value.mainLine])
        try #require(library.enrollStudy(drill))
        let off = await library.practice.dueReviews(games: [], analyses: [:], linked: [], store: references)
        let on = await library.practice.dueReviews(games: [], analyses: [:], linked: [],
                                                   store: references, includeStudies: true)
        #expect(off.newStudies.isEmpty && off.studies.isEmpty)
        #expect(on.newStudies.count == 1 && on.studies.isEmpty && on.count == 0)
        #expect(!library.beginStudyReviews(minutes: 10, group: .due))
        let samples = try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: true,
            linked: [], range: 900...1300, store: references, includeStudies: true))
        #expect(samples.daily?.first.slot.kind != .study)
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: false, samples: false,
            linked: [], range: 900...1300, store: references, includeStudies: true))
        #expect(plan.daily?.first.slot.kind == .study && plan.due == 0)
        try #require(await library.beginToday(plan))
        let pending = try #require(library.practice.daily)
        #expect(!pending.isScheduledReview)
        #expect(!library.canBrowse(value))
        #expect(!library.advanceToday(pending, seconds: 2))
        library = Library()
        await library.open(file: file)
        let prompt = try #require(library.studyPrompt)
        #expect(prompt.position.turn == .black)
        let reply = try #require(prompt.position.parse("e7e5"))
        try #require(library.answerStudy(prompt, move: reply, session: pending))
        #expect(!library.answerStudy(prompt, move: nil, session: pending))
        #expect(library.practice.daily?.studyAnswered == true)
        #expect(library.practice.studyCards?.first?.card?.reps == 1)
        let due = try #require(library.practice.studyCards?.first?.due)
        library = Library()
        await library.open(file: file)
        let result = try #require(library.practice.daily)
        #expect(result.studyAnswer == "e7e5")
        try #require(library.advanceToday(result, seconds: 15, finish: true))
        #expect(library.practice.daily?.results.first?.kind == .study)
        #expect(library.practice.daily?.results.first?.due == false)
        #expect(library.practice.attempts.isEmpty)
        value.title = "Changed"
        value.go(["e2e4"])
        value.note = "King pawn"
        try #require(library.saveStudy(value))
        #expect(library.practice.studyCards?.first?.due == due)
        value.go(value.mainLine)
        value.removeBranch()
        try #require(library.saveStudy(value))
        #expect(library.practice.studyCards?.first?.due == due)
        value.removeBranch()
        try #require(library.saveStudy(value))
        #expect(library.practice.studyCards?.isEmpty == true)
    }

    @Test func resumedUnlimitedTodayOffersTheSameStudyAtItsNextDueDate() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("practice.sqlite")
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"))
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        var library = Library()
        await library.open(file: file)
        let study = try chapter()
        let drill = try StudyDrill(study: study, item: nil, side: .white, start: [], lines: [["e2e4"]])
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill, now: now))
        let plan = try #require(await library.todayPlan(minutes: 10, unlimited: true, samples: false,
            linked: [], range: 900...1300, store: store, now: now, includeStudies: true))
        try #require(await library.beginMixedToday(plan, preview: #require(plan.daily), now: now))
        let first = try #require(library.practice.daily)
        let prompt = try #require(library.studyPrompt)
        try #require(library.answerStudy(prompt, move: nil, session: first, now: now))
        try #require(library.advanceToday(first, seconds: 5, now: now))

        library = Library()
        await library.open(file: file)
        let resumed = try #require(library.practice.daily)
        let due = now.addingTimeInterval(86400)
        #expect(resumed.id == first.id)
        #expect(library.practice.availableStudyPrompts(games: [:], at: due).map(\.id) == [prompt.id])
        try #require(try await library.nextToday(resumed, linked: [], range: 900...1300, store: store,
                                                now: due, includeStudies: true))
        let review = try #require(library.practice.daily)
        let returning = try #require(library.studyPrompt)
        #expect(returning.id == prompt.id && review.isScheduledReview)
        try #require(library.answerStudy(returning, move: returning.answers[0], session: review, now: due))
        #expect(library.practice.availableStudyPrompts(games: [:], at: due).isEmpty)
        #expect(library.practice.studyCards?.first?.card?.reps == 2)
    }

    @Test func hintAndDifferentMoveReturnTomorrowOnlyOnce() throws {
        for hint in [true, false] {
            let library = Library()
            library.useTemporaryLibrary()
            let study = try chapter()
            let drill = try StudyDrill(study: study, item: nil, side: .white, start: [], lines: [["e2e4"]])
            let now = Date.now
            try #require(library.saveStudy(study))
            try #require(library.enrollStudy(drill, now: now))
            try #require(library.beginStudyReviews(minutes: 10, now: now))
            let daily = try #require(library.practice.daily)
            let prompt = try #require(library.studyPrompt)
            let other = try #require(prompt.position.parse("d4"))
            try #require(library.answerStudy(prompt, move: hint ? nil : other, session: daily, now: now))
            #expect(!library.answerStudy(prompt, move: prompt.answers[0], session: daily))
            #expect(library.practice.studyCards?.first?.due == now.addingTimeInterval(86400))
            #expect(library.practice.attempts.isEmpty && library.practice.schedule.isEmpty)
            #expect(library.practice.daily?.studyAnswered == true)
            #expect(library.advanceToday(daily, seconds: 9))
            #expect(!library.answerStudy(prompt, move: other, session: daily))
        }
    }

    @Test func repeatedBoardsPreserveSeparateMoveOrderWhileRecallAcceptsBoth() throws {
        var study = try Study.importing("1. Nf3 (1. g3 d5 2. Nf3 Nf6 3. Bg2) d5 2. g3 Nf6 3. d4 *",
                                        metadata: LabMetadata(title: "Move orders"))
        let first = study.mainLine
        let second = ["g2g3", "d7d5", "g1f3", "g8f6", "f1g2"]
        let drill = try StudyDrill(study: study, item: nil, side: .white, start: [], lines: [first, second])
        #expect(drill.decisions.count == 4)
        #expect(drill.decisions.contains { Set($0.answers) == ["d2d4", "f1g2"] })
        study.go(["g2g3"])
        study.note = "Second branch"
        study.reorderBranch(by: -1)
        #expect(study.mainLine == second)
        #expect(study.note == "Second branch")
        #expect(throws: (any Error).self) {
            _ = try StudyDrill(study: study, item: nil, side: .black, start: [], lines: [["e2e4"]])
        }
    }

    @Test func blindChaptersShareAnswersAndKeepIndependentIntervals() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let now = Date.now
        func enroll(_ pgn: String, at time: Date) throws {
            let study = try Study.importing(pgn, metadata: LabMetadata(title: "Opening"))
            let drill = try StudyDrill(study: study, item: nil, side: .white, start: [], lines: [study.mainLine])
            try #require(library.saveStudy(study))
            try #require(library.enrollStudy(drill, now: time))
        }
        func answer(_ san: String, at time: Date) throws {
            try #require(library.beginStudyReviews(minutes: 10, now: time))
            let daily = try #require(library.practice.daily)
            let prompt = try #require(library.studyPrompt)
            let move = try #require(prompt.position.parse(san))
            #expect(prompt.answers.contains(move))
            try #require(library.answerStudy(prompt, move: move, session: daily, now: time))
            #expect(!library.answerStudy(prompt, move: nil, session: daily, now: time))
            if let other = library.practice.studies.first(where: { $0.id != prompt.studyID }) {
                #expect(!library.stopStudyReviews(other.id))
                #expect(!library.edit { $0.removeStudy(other.id) })
                #expect(library.practice.studyCards?.count == 2)
            }
            try #require(library.advanceToday(daily, seconds: 4, finish: true, now: time))
            let end = try #require(library.practice.daily)
            try #require(library.endToday(end))
        }
        try enroll("1. e4 *", at: now)
        try answer("e4", at: now)
        let firstDate = try #require(library.practice.studyCards?.first?.due)
        try enroll("1. d4 *", at: now)
        let ready = library.practice.availableStudyPrompts(games: [:], at: now)
        #expect(ready.count == 1)
        #expect(ready.first?.group == .new)
        #expect(ready.first?.linkedIDs.isEmpty == true)
        #expect(Set(ready.first?.answers.map(\.uci) ?? []) == ["d2d4", "e2e4"])
        try answer("e4", at: now)
        #expect(library.practice.studyCards?.first?.due == firstDate)
        #expect(library.practice.studyCards?.compactMap { $0.card?.reps } == [1, 1])
        let secondDate = try #require(library.practice.studyCards?.last?.due)
        let date = max(firstDate, secondDate)
        let together = library.practice.availableStudyPrompts(games: [:], at: date)
        #expect(together.count == 1)
        #expect(together.first?.group == .due)
        #expect(together.first?.linkedIDs.count == 1)
        var query = LabSearch()
        query.activity = .due
        let due = try await library.practice.searchStudies(query, games: [:], now: date)
        #expect(due.count == 2)
        try answer("d4", at: date)
        #expect(library.practice.studyCards?.compactMap { $0.card?.reps } == [2, 2])
        #expect(library.practice.availableStudyPrompts(games: [:], at: date).isEmpty)
        #expect(library.practice.measurements?.studyViews?.count == 3)
        query.activity = .attempted
        let attempted = try await library.practice.searchStudies(query, games: [:], now: date)
        #expect(attempted.count == 2)
    }

    @Test func pruningOneReplyKeepsTheOtherScheduledAndUndoRestoresBoth() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let value = try chapter()
        let drill = try StudyDrill(study: value, item: nil, side: .white, start: [], lines: [["e2e4"], ["d2d4"]])
        try #require(library.saveStudy(value))
        try #require(library.enrollStudy(drill))
        let saved = try #require(library.practice.studies.first)
        let original = try #require(library.practice.studyCards?.first)
        let snapshot = library.checkpointStudy(saved)
        var changed = saved
        changed.go(["e2e4"])
        changed.removeBranch()
        try #require(library.saveStudy(changed, replacing: saved.updated))
        let remaining = try #require(library.practice.studyCards?.first)
        #expect(remaining.id != original.id)
        #expect(remaining.decision.answers == ["d2d4"])
        let current = try #require(library.practice.studies.first)
        try #require(library.saveStudy(saved, replacing: current.updated, restoring: snapshot))
        let restored = try #require(library.practice.studyCards?.first)
        #expect(restored.id == original.id)
        #expect(restored.decision.answers == ["e2e4", "d2d4"])
        #expect(restored.due == original.due)
    }

    @Test func undoBranchRestoresReviewedCardAndRefusesStaleEdits() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let value = try chapter()
        let drill = try StudyDrill(study: value, item: nil, side: .white, start: [], lines: [["e2e4"]])
        try #require(library.saveStudy(value))
        try #require(library.enrollStudy(drill))
        try #require(library.beginStudyReviews(minutes: 10))
        let daily = try #require(library.practice.daily)
        let prompt = try #require(library.studyPrompt)
        try #require(library.answerStudy(prompt, move: prompt.answers[0], session: daily))
        try #require(library.advanceToday(daily, seconds: 5, finish: true))
        let old = try #require(library.practice.studyCards?.first)
        var changed = try #require(library.practice.studies.first)
        let checkpoint = library.checkpointStudy(changed)
        changed.go(["e2e4"])
        changed.removeBranch()
        try #require(library.saveStudy(changed, now: changed.updated.addingTimeInterval(1), replacing: changed.updated))
        #expect(library.practice.studyCards?.isEmpty == true)
        #expect(!library.saveStudy(checkpoint.value, replacing: checkpoint.value.updated))
        let current = try #require(library.practice.studies.first)
        try #require(library.saveStudy(checkpoint.value, replacing: current.updated, restoring: checkpoint))
        let restored = try #require(library.practice.studyCards?.first)
        #expect(restored.id == old.id)
        #expect(restored.due == old.due)
        #expect(restored.card?.reps == 1)
    }
}
