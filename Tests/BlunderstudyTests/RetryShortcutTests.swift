import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct RetryShortcutTests {
    private func press(_ key: String, code: UInt16, in view: some View) throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        defer { window.contentView = nil }
        window.contentView?.layoutSubtreeIfNeeded()
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        try #require(window.performKeyEquivalent(with: event))
    }

    private func pressReturn(_ view: some View) throws {
        try press("\r", code: 36, in: view)
    }

    @Test func onlyTheFinalAnswerCompletesAFiniteSet() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let items = Sample.all.prefix(2).map { Exercise.sample($0.id) }
        try #require(library.edit { $0.start(items: items, minutes: 5) })
        for (index, item) in items.enumerated() {
            #expect(!library.practicePositionAnswered && !library.practiceSetAnswered)
            let decision = try #require(Decision(item, library: library.gamesByID))
            try #require(library.edit { _ = $0.submit(decision.example, library: []) })
            #expect(library.practicePositionAnswered)
            #expect(library.practiceSetAnswered == (index == items.count - 1))
            let session = try #require(library.practice.active)
            try pressReturn(SessionView(library: library, session: session, close: {})
                .environment(library).environment(LocalEngine()))
        }
        #expect(library.practiceSetAnswered)
        #expect(library.practice.active?.current == nil)
        let summary = try #require(library.practice.active)
        var closed = false
        try pressReturn(SessionView(library: library, session: summary) { closed = true }
            .environment(library).environment(LocalEngine()))
        #expect(closed && library.practice.active == nil)
        #expect(library.practice.attempts.map(\.exercise) == items)
    }

    @Test func practiceLettersUseOnlyTheVisibleAction() throws {
        var hints = 0, skips = 0, advances = 0, reveals = 0, retries = 0
        let prompt = MixPrompt(turn: .white, hint: { hints += 1 }, skip: { skips += 1 })
        try press("h", code: 4, in: prompt)
        #expect(hints == 1 && skips == 0)
        try press("s", code: 1, in: prompt)
        #expect(hints == 1 && skips == 1)
        let actions = PuzzleMissActions(retry: { retries += 1 }, show: { reveals += 1 },
                                        nextTitle: "Next", next: { advances += 1 }) { EmptyView() }
        try press("n", code: 45, in: actions)
        #expect(advances == 1 && reveals == 0 && retries == 0)
        try press("r", code: 15, in: actions)
        #expect(retries == 1 && reveals == 0)
        try press("v", code: 9, in: actions)
        #expect(retries == 1 && reveals == 1)
        let reviewed = Button("Next") { advances += 1 }
            .keyboardShortcut(.defaultAction).practiceKey("n") { advances += 1 }
        try press("n", code: 45, in: reviewed)
        try pressReturn(reviewed)
        #expect(advances == 3)
    }

    @Test func retryComparisonHasItsOwnRowOnlyAfterReveal() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let exercise = Exercise.sample(Sample.all[0].id)
        try #require(library.edit {
            $0.start(items: [exercise], minutes: 0)
            _ = $0.requestHint(for: exercise, expectedPly: 0, library: [], analyses: [:])
        })
        let session = try #require(library.practice.active)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 940, height: 640),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: SessionView(library: library, session: session, close: {})
            .environment(library).environment(LocalEngine()).environment(\.accessibilityEnabled, true))
        window.contentView = host
        defer { window.contentView = nil }
        #expect(whyNotControl("Compare a move", in: host) == nil)
        #expect(whyNotControl("Show threats", in: host) == nil)
        let reveal = try #require(whyNotControl("Show solution", in: host))
        try #require(reveal.accessibilityPerformPress?() == true)
        await Task.yield()
        let compare = try #require(whyNotControl("Compare a move", in: host))
        let frame = try #require(compare.accessibilityFrame?())
        #expect(frame.width >= TrainingInspector.practice - 1)
        #expect(frame.height >= 40)
        try #require(compare.accessibilityPerformPress?() == true)
        await Task.yield()
        #expect(whyNotControl("Back to feedback", in: host) != nil)
    }

    @Test func returnRetriesPersonalMissThenAdvancesAfterReview() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 2)
        library.confirmImport([item])
        library.edit { $0.start(items: [exercise], minutes: 5, games: [item]) }
        library.displayExercise(exercise, rate: 0)
        library.edit { $0.submit(game.moves[2], library: [item]) }
        let id = try #require(library.practice.answer?.id)
        let miss = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4", "d8h4"],
                              verdict: "Missed", detail: "", stable: true, grade: .miss)
        library.edit { $0.record(miss, for: id, library: [item]) }
        let due = try #require(library.practice.dueDate(exercise))
        let initial = try #require(library.practice.active)
        #expect(initial.retry == nil)
        #expect(library.practiceSetAnswered)
        var advances = 0
        func press(_ session: PracticeSet) throws {
            try pressReturn(SessionView(library: library, session: session, mixNext: { advances += 1 }, close: {})
                .environment(library).environment(LocalEngine()))
        }
        try press(initial)
        let retry = try #require(library.practice.active?.retry)
        #expect(advances == 0 && retry.outcome == nil && !retry.showingHint)
        #expect(!library.practiceSetAnswered)
        let correction = try #require(game.positions[2].parse("e4"))
        library.edit { $0.playRetry(correction, attempt: id, expectedPly: 0, library: [item]) }
        let reviewed = try #require(library.practice.active)
        #expect(reviewed.retry?.outcome == .matched)
        #expect(library.practiceSetAnswered)
        try press(reviewed)
        #expect(advances == 1)
        #expect(library.practice.attempts.count == 1 && library.practice.answer?.id == id)
        #expect(library.practice.answer?.score == .miss)
        #expect(library.practice.dueDate(exercise) == due)
    }

    @Test(arguments: [true, false])
    func puzzleDetailsExplainOnlyCountedGameMistakes(counted: Bool) async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.d4 d5 1/2-1/2".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        let exercise = Exercise.game(item.id, 0)
        let decision = try #require(Decision(exercise, library: [item]))
        let best = try #require(SearchLine("info depth 18 score cp 0 wdl 0 1000 0 pv e2e4"))
        let score = counted ? "cp -180 wdl 0 1000 0" : "cp -30 wdl 0 700 300"
        let played = try #require(SearchLine("info depth 18 score \(score) pv d2d4"))
        let pair = Comparison(best: best, played: played, practiceTolerance: false)
        var result = pair.assessment(earlier: pair)
        result.witness = SearchWitness(discovery: best.root, best: best.moves, played: played.moves)
        result.scores = MatchedScores(earlyBest: best.expected, earlyPlayed: played.expected,
                                      best: best.expected, played: played.expected, agreed: true)
        result.reviewEvidence = ReviewEvidence(early: ReviewStanding(pair), late: ReviewStanding(pair), playedWasBest: false)
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 0, in: item)
        try #require((result.grade == .miss) != counted && (job.grade(at: 0) == .miss) == counted)
        library.checkpoint([job])

        let attempt = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: best.root, san: "e4", puzzleSet: UUID())
        let host = NSHostingView(rootView: DecisionView(library: library, decision: decision, exercise: exercise,
                                                       answer: attempt, history: true)
            .environment(library).environment(LocalEngine()).environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1000, height: 900),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let details = try #require(whyNotControl("Details", in: host))
        try #require(details.accessibilityPerformPress?() == true)
        await Task.yield()
        #expect(whyNotControl("Full engine line · e4", in: host) != nil)
        #expect((whyNotControl("Why the original move fell short", in: host) != nil) == counted)
    }

    @Test func returnOnUnfamiliarMissDoesNotRevealOrAdvance() throws {
        var retried = false
        var revealed = false
        var advanced = false
        try pressReturn(VStack {
            PuzzleVerdict(feedback: .publishedMiss(at: 0, cached: nil), san: "g4")
            PuzzleMissActions(retry: { retried = true }, show: { revealed = true },
                              nextTitle: "Next puzzle", next: { advanced = true }) { EmptyView() }
        })
        #expect(retried && !revealed && !advanced)
    }

    @Test func retryQuestionDoesNotInventAThreat() {
        for cause in [PuzzleFeedback.strongerMove, .differentSolution, .winToDraw] {
            #expect(cause.retryQuestion == "What would you try instead?")
        }
        for cause in [PuzzleFeedback.allowsMate, .losingReply, .winToLoss, .drawToLoss] {
            #expect(cause.retryQuestion == "What’s your opponent’s best reply?")
        }
        #expect(PuzzleFeedback.goodAlternative.retryQuestion == nil && PuzzleFeedback.stillWinning.retryQuestion == nil)
    }

    @Test func feedbackSeparatesLineMatchingFromCheckedMoves() {
        let line = PuzzleFeedback.publishedMiss(at: 0, cached: nil)
        #expect(line.title == "Miss")
        #expect(line.explanation(graded: true) == "Your move differs from the published line.")
        let miss = Assessment(best: "d2d4", bestLine: ["d2d4"], playedLine: ["g2g4", "d8h4"],
                              verdict: "", detail: "", stable: true, grade: .miss, puzzleFeedback: .losingReply)
        #expect(PuzzleFeedback.publishedMiss(at: 0, cached: miss) == .losingReply)
        #expect(PuzzleFeedback.publishedMiss(at: 2, cached: miss) == line)
        #expect(PuzzleFeedback.miss(nil) == .strongerMove)
        #expect(PuzzleFeedback.miss(nil).title == "Miss")
        #expect(miss.practiceTitle == "Miss")
        #expect(miss.practiceDetail.contains("winning position"))
        #expect(PuzzleFeedback.miss(.allowsMate).title == "Miss")
        #expect(PuzzleFeedback.miss(.winToDraw).title == "Miss")
        let move = Assessment(best: "d2d4", bestLine: ["d2d4"], playedLine: ["e2e4"],
                              verdict: "", detail: "", stable: true, grade: .sound)
        #expect(move.practiceTitle == "Good alternative")
        #expect(PuzzleFeedback.publishedMiss(at: 0, cached: move) == line)
        let ungraded = Assessment(best: "d2d4", bestLine: ["d2d4"], playedLine: ["e2e4"],
                                  verdict: "Ungraded", detail: "", stable: false, puzzleFeedback: .stillWinning)
        #expect(ungraded.practiceTitle == "Still winning")
        #expect(PuzzleFeedback.publishedMiss(at: 0, cached: ungraded) == line)
        #expect(ungraded.practiceFeedback?.explanation(graded: false)?.contains("ungraded") == true)
    }
}
