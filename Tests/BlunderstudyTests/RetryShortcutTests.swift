import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
func accessiblePracticeText(_ host: NSView) -> String {
    var fields = Set<String>()
    func collect(_ element: AnyObject) {
        if let label = element.accessibilityLabel?() { fields.insert(label) }
        if element.accessibilityRole?() == .staticText, let value: String = element.accessibilityValue?() {
            fields.insert(value)
        }
        if let help = element.accessibilityHelp?() { fields.insert(help) }
    }
    host.layoutSubtreeIfNeeded()
    for child in host.accessibilityChildren() ?? [] { collect(child as AnyObject) }
    // SwiftUI omits scroll contents from the root's accessibility children.
    // Hit-test leading text, the inset move comparison and both columns of actions.
    if let window = host.window, host.bounds.width >= 860 {
        let left = host.bounds.maxX - 24 - TrainingInspector.practice
        for x in [left + 10, left + 36, left + 84, left + 120, left + 220] {
            for y in stride(from: CGFloat(4), to: host.bounds.height, by: 10) {
                let point = window.convertPoint(toScreen: host.convert(CGPoint(x: x, y: y), to: nil))
                if let hit = host.accessibilityHitTest(point) { collect(hit as AnyObject) }
            }
        }
    }
    return fields.sorted().joined(separator: "\n")
}

@MainActor
struct RetryShortcutTests {
    private func press(_ key: String, code: UInt16, in view: some View, handled: Bool = true) throws {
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
        try #require(window.performKeyEquivalent(with: event) == handled)
    }

    private func pressReturn(_ view: some View) throws {
        try press("\r", code: 36, in: view)
    }

    @Test func noLessonOnPromptPartialCombinationMissOrUncheckedMove() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let pgn = """
        [SetUp "1"]
        [FEN "2q2rk1/pp3ppp/2p5/3N4/8/2P5/PP3PPP/3R2K1 w - - 0 26"]
        [Result "1/2-1/2"]

        26.Nb4 a6 1/2-1/2
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        let exercise = Exercise.game(item.id, 0)
        let decision = try #require(Decision(exercise, library: [item]))
        let moves = ["d5e7", "g8h8", "e7c8"]
        let plan = try #require(PuzzlePlan(root: decision.position, best: moves, earlier: moves))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1140, height: 820),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil }
        func inspect(_ view: some View, waitingFor label: String) async throws -> String {
            let host = NSHostingView(rootView: view.environment(library).environment(LocalEngine())
                .environment(\.accessibilityEnabled, true))
            window.contentView = host
            var text = ""
            try await host.waitForUI {
                text = accessiblePracticeText(host)
                return text.contains(label)
            }
            return text
        }
        for ply in [0, 2] {
            let prompt = PuzzlePlayer(library: library, exercise: exercise, decision: decision,
                                      run: PuzzleRun(line: moves, ply: ply), next: {})
            let text = try await inspect(prompt.environment(\.blindMix, true), waitingFor: "Hint")
            #expect(!text.contains("Nxc8") && !text.contains("Nb4") && !text.contains("fork"))
            #expect(!text.contains("Open game") && !text.contains("Replay game"))
            if ply == 0 { #expect(!text.contains("Ne7+") && !text.contains("Kh8")) }
        }
        var run = PuzzleRun(line: moves, ply: 2)
        run.pending = "e7d5"
        let puzzle = PuzzleResult(run: run, plan: plan, root: decision.position, retry: false)
        var answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: moves[0], san: "Nd5", puzzle: puzzle)
        let unchecked = try await inspect(
            DecisionView(library: library, decision: decision, exercise: exercise, answer: answer),
            waitingFor: "Replay solution")
        #expect(!unchecked.contains("Nxc8") && !unchecked.contains(decision.note))
        answer.assessment = Assessment(best: moves[0], bestLine: moves, playedLine: puzzle.moves,
                                       verdict: "Miss", detail: plan.explanation, stable: true, grade: .miss)
        answer.assessment?.puzzleEngine = "Stockfish 19 SmallNet"
        let miss = try await inspect(
            DecisionView(library: library, decision: decision, exercise: exercise, answer: answer),
            waitingFor: "Try again")
        #expect(!miss.contains("Nxc8") && !miss.contains(decision.note) && !miss.contains("SmallNet"))
        #expect(miss.contains("Replay game from move 26, white to move"))
        let history = try await inspect(
            DecisionView(library: library, decision: decision, exercise: exercise, answer: answer, history: true),
            waitingFor: "Your move · Stockfish 19 SmallNet estimate")
        #expect(!history.contains("Stockfish estimate"))
    }

    @Test func yourLineExplainsTheSubmittedMissOnlyAfterReveal() async throws {
        _ = NSApplication.shared
        for (pgn, ply, best) in [("1.f3 e5 2.g4 Qh4# 0-1", 2, "e2e4"),
                                 ("1.e4 e5 2.Bc4 Nc6 3.Qh5 Nf6 4.Qxf7# 1-0", 5, "g7g6")] {
            let library = Library()
            library.useTemporaryLibrary()
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            let item = LibraryGame(game: game, side: game.positions[ply].turn, imported: .distantPast)
            library.confirmImport([item])
            let exercise = Exercise.game(item.id, ply)
            let decision = try #require(Decision(exercise, library: [item]))
            let played = game.moves[ply...].map(\.uci)
            let mate = game.san[ply + 1]
            let result = Assessment(best: best, bestLine: [best], playedLine: played,
                                    verdict: "Miss", detail: "", stable: true, grade: .miss)
            let answer = Attempt(id: UUID(), exercise: exercise, submitted: .distantPast, uci: played[0],
                                 san: game.san[ply], assessment: result)
            let host = NSHostingView(rootView: DecisionView(library: library, decision: decision,
                                                           exercise: exercise, answer: answer)
                .environment(library).environment(LocalEngine()).environment(\.accessibilityEnabled, true))
            let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1140, height: 820),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            let before = accessiblePracticeText(host)
            #expect(before.contains("Try again") && !before.contains(mate))
            #expect(before.contains("Your opponent can checkmate in one move."))
            #expect(whyNotControl("Your line", in: host) == nil)
            for label in ["Show solution", "Your line"] {
                let button = try #require(whyNotControl(label, in: host))
                try #require(button.accessibilityPerformPress?() == true)
                await Task.yield()
                host.layoutSubtreeIfNeeded()
            }
            let expected = "After \(game.san[ply]), \(mate) is checkmate."
            for _ in 0..<30 {
                if accessiblePracticeText(host).contains(expected) { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let shown = accessiblePracticeText(host)
            #expect(shown.contains(expected))
            #expect(!shown.contains("What would you try instead?") && !shown.contains("Stockfish estimate"))
            try await host.chooseMore("Position details")
            #expect(whyNotControl("In the game   " + game.san[ply], in: host) == nil)
            #expect(!accessiblePracticeText(host).contains(decision.note))
        }
    }

    @Test func revealedAlternativeAndSolutionUseTheirOwnAccessibleNotes() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let exercise = Exercise.sample("sample-03")
        let decision = try #require(Decision(exercise, library: library.gamesByID))
        let moves = ["d5e7", "g8h8", "e7c8"]
        let plan = try #require(PuzzlePlan(root: decision.position, best: moves, earlier: moves))
        var run = PuzzleRun(line: moves, ply: 2)
        run.pending = "e7g6"
        let puzzle = PuzzleResult(run: run, plan: plan, root: decision.position, retry: false)
        let result = Assessment(best: moves[0], bestLine: moves, playedLine: puzzle.moves,
                                verdict: "Good alternative", detail: "", stable: true, grade: .sound)
        let answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: moves[0], san: "Ng6+",
                             assessment: result, puzzle: puzzle)
        func view(_ ply: Int, solution: Bool) -> some View {
            PracticeIdea(library: library, decision: decision, answer: answer, fallback: "",
                         ply: ply, showingSolution: solution).environment(\.accessibilityEnabled, true)
        }
        let host = NSHostingView(rootView: view(2, solution: false))
        // Keep the window at its test size while the initial empty lesson loads.
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 320, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        for (ply, solution, san) in [(2, false, "Ng6+"), (2, true, "Nxc8"), (0, true, "Ne7+"), (2, false, "Ng6+")] {
            host.rootView = view(ply, solution: solution)
            for _ in 0..<100 {
                if accessiblePracticeText(host).contains(san) { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let text = accessiblePracticeText(host)
            #expect(text.contains(san))
            if !solution { #expect(!text.contains("Nxc8")) }
        }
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
        let actions = VStack {
            PracticeReveal(show: { reveals += 1 }) { EmptyView() }
            PracticeActions(retry: { retries += 1 }, nextTitle: "Next", next: { advances += 1 }, retryByDefault: true)
        }
        try press("n", code: 45, in: actions)
        #expect(advances == 1 && reveals == 0 && retries == 0)
        try press("r", code: 15, in: actions)
        #expect(retries == 1 && reveals == 0)
        try press("v", code: 9, in: actions)
        #expect(retries == 1 && reveals == 1)
        let reviewed = PracticeActions(retry: nil, nextTitle: "Next", next: { advances += 1 })
        try press("n", code: 45, in: reviewed)
        try pressReturn(reviewed)
        #expect(advances == 3)
    }

    @Test func retryActionsShareOneMenuOnlyAfterReveal() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let exercise = Exercise.sample("sample-09")
        try #require(library.edit {
            $0.start(items: [exercise], minutes: 0)
            _ = $0.requestHint(for: exercise, expectedPly: 0, library: [], analyses: [:])
        })
        let session = try #require(library.practice.active)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 940, height: 640),
                              styleMask: .borderless, backing: .buffered, defer: false)
        var host = NSHostingView(rootView: SessionView(library: library, session: session, close: {})
            .environment(library).environment(LocalEngine()).environment(\.accessibilityEnabled, true))
        window.contentView = host
        defer { window.contentView = nil }
        #expect(whyNotControl("Try another move", in: host) == nil)
        #expect(!host.hasMoreMenu)
        #expect(whyNotControl("Show threats", in: host) == nil)
        #expect(!accessiblePracticeText(host).contains("Re8"))
        func revealSolution() async throws {
            let reveal = try #require(whyNotControl("Show solution", in: host))
            try #require(reveal.accessibilityPerformPress?() == true)
            try await host.waitForUI { accessiblePracticeText(host).contains("Re8#") }
        }
        try await revealSolution()
        let menu = try await host.moreMenuTitles()
        #expect(!menu.contains("Try again") && whyNotControl("Try again", in: host) != nil)
        for title in ["Try another move…", "Analyze from here", "Play this out against Maia", "Add note…", "Position details"] {
            #expect(menu.contains(title))
        }
        #expect(whyNotControl("Details", in: host) == nil)
        #expect(whyNotControl("Explore", in: host) == nil)
        #expect(whyNotControl("What happened?", in: host) == nil)
        #expect(whyNotControl("Review original attempt", in: host) == nil)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "3", charactersIgnoringModifiers: "3", isARepeat: false, keyCode: 20))
        try #require(window.performKeyEquivalent(with: key))
        try await host.waitForUI { library.practice.answer?.reflection == "Rushed" }
        if #unavailable(macOS 26) {
            // The offscreen menu keeps its first titles. Reopen the same
            // session to read the updated label from a fresh menu.
            host = NSHostingView(rootView: host.rootView)
            window.contentView = host
            try await revealSolution()
        }
        #expect(try await host.moreMenuTitles().contains("Edit note…"))
        #expect(whyNotControl("Review original attempt", in: host) == nil)
        try await host.chooseMore("Position details")
        try await host.waitForUI { whyNotControl("Review original attempt", in: host) != nil }
        #expect(whyNotControl("Misjudged it", in: host) == nil)
        try await host.chooseMore("Position details")
        try await host.waitForUI { whyNotControl("Review original attempt", in: host) == nil }
        try await host.chooseMore("Try another move…")
        try await host.waitForUI { whyNotControl("Back to feedback", in: host) != nil }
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
        func view(_ session: PracticeSet) -> some View {
            SessionView(library: library, session: session, mixNext: { advances += 1 }, close: {})
                .environment(library).environment(LocalEngine())
        }
        try pressReturn(view(initial))
        let retry = try #require(library.practice.active?.retry)
        #expect(advances == 0 && retry.outcome == nil && !retry.showingHint)
        #expect(!library.practiceSetAnswered)
        let correction = try #require(game.positions[2].parse("e4"))
        library.edit { $0.playRetry(correction, attempt: id, expectedPly: 0, library: [item]) }
        let reviewed = try #require(library.practice.active)
        #expect(reviewed.retry?.outcome == .matched)
        #expect(library.practiceSetAnswered)
        try press("r", code: 15, in: view(reviewed), handled: false)
        try pressReturn(view(reviewed))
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
        try await host.chooseMore("Position details")
        try await host.waitForUI { whyNotControl("Full engine line · e4", in: host) != nil }
        #expect(whyNotControl("Full engine line · e4", in: host) != nil)
        #expect((whyNotControl("Why the original move fell short", in: host) != nil) == counted)
    }

    @Test func returnOnUnfamiliarMissDoesNotRevealOrAdvance() throws {
        var retried = false
        var revealed = false
        var advanced = false
        try pressReturn(VStack {
            PuzzleVerdict(feedback: .publishedMiss(at: 0, cached: nil), san: "g4")
            PracticeReveal(show: { revealed = true }) { EmptyView() }
            PracticeActions(retry: { retried = true }, nextTitle: "Next puzzle", next: { advanced = true }, retryByDefault: true)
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
