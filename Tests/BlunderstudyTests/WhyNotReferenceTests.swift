import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct WhyNotReferenceTests {
    @Test func referenceRoundCanStartBesideAPausedEndingAndSkipsItsBoard() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"))
        func save(_ fen: String, row: Int) async throws -> LabLine {
            let line = try LabLine(start: Position(fen: fen))
            let origin = ReferenceOrigin(digest: String(repeating: "a", count: 64), row: row, ply: 0, label: "Fixture")
            let candidate = ReferenceCandidate(line: line, origin: origin, priority: 9)
            let choices = ["a1a8", "a1a2"].map { move in
                Assessment(best: "a1a8", bestLine: ["a1a8"], playedLine: [move], verdict: "Fixture", detail: "",
                           stable: true, grade: move == "a1a8" ? .sound : .miss,
                           witness: SearchWitness(discovery: "a1a8", best: ["a1a8"], played: [move]),
                           comparisonBudgets: MixedSearch.budgets)
            }
            let proof = MixedProof(kind: .tactic, choices: choices, exact: false,
                                   uniqueness: .engine(gap: 300, runner: ["a1a2"]))
            let puzzle = try #require(ReferencePuzzle(candidate: candidate, proof: proof, engine: "Fixture"))
            try await store.finish(candidate, puzzle: puzzle)
            return line
        }
        _ = try await save("7k/6pp/8/8/3P4/8/6PP/R5K1 w - - 0 1", row: 1)
        let protected = try await save("7k/6pp/8/8/8/8/6PP/R5K1 w - - 0 1", row: 2)
        let library = Library()
        library.useTemporaryLibrary()
        try #require(library.startLab(LabExercise(source: .study("Hidden"), line: protected, goal: .win, evidence: "Fixture")))
        let run = try #require(library.standaloneLab)
        library.labOnScreen = true
        let view = ReferencePuzzles(sources: [], source: nil, rows: [], fromGame: false, store: store, close: {})
            .environment(library).environment(LocalEngine()).environment(PuzzleRefill(store: store))
            .environment(\.accessibilityEnabled, true)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1040, height: 720),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: view)
        window.contentView = host
        defer { window.contentView = nil }
        func button() -> AnyObject? { whyNotControl("Practice up to 5", in: host) }
        try await host.waitForUI { button()?.isAccessibilityEnabled?() == false }
        try #require(library.leaveLab(run.token, end: false))
        try await host.waitForUI { button()?.isAccessibilityEnabled?() == true }
        try #require(button()?.accessibilityPerformPress?() == true)
        try await host.waitForUI { whyNotControl("d4, White Pawn", in: host) != nil }
        #expect(accessiblePracticeText(host).contains("1 remaining"))
        #expect(library.hasPausedLab && library.standaloneLab?.id == run.id)
    }

    // ReferenceTurn records display and feedback in the shared store. Use the disposable test home.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil))
    func resumedDailyMissKeepsThreatsInAnalysisUntilReveal() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        var daily = DailySession(minutes: 10, count: 1, samples: false, seed: 1)
        let id = daily.nextID
        daily.slot = DailySlot(kind: .reference, due: false, reason: "")
        daily.current = .reference(id)
        try #require(library.edit { $0.daily = daily })
        let store = ReferencePuzzleStore.shared
        let history = try ReferenceExposure(games: [], practice: Practice())
        let invitation = try #require(try await store.invite(nil, focus: nil, excluding: history,
            source: .lichess, range: 1...5000, combinationsOnly: true, turnID: id))
        try await store.displayDailyReference(id)
        let puzzle = invitation.example.puzzle
        let miss = try #require(puzzle.board.legalMoves.first { $0 != puzzle.solution && !puzzle.board.san($0).hasSuffix("#") })
        try #require(try await store.playExample(invitation, at: 0, move: miss) == .missed)
        let turn = try #require(try await store.dailyReference(id))

        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "showThreats")
        var advances = 0
        let view = ReferenceTurn(seed: puzzle, sources: [], remaining: 1, directed: false, reason: nil,
                                 leave: {}, next: { _ in advances += 1 }, invitation: invitation, daily: turn, turnID: id)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1380, height: 1060),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: view.analysisHost("Back to practice").defaultAppStorage(defaults)
            .environment(library).environment(LocalEngine(preferences: defaults)).environment(\.accessibilityEnabled, true))
        window.contentView = host
        defer { window.contentView = nil }
        func press(_ label: String) async throws {
            let control = try #require(whyNotControl(label, in: host), "Missing \(label)")
            try #require(control.accessibilityPerformPress?() == true)
            await Task.yield()
        }
        func checkThreats(_ available: Bool, waitingFor label: String) async throws {
            try await host.waitForUI { whyNotControl(label, in: host) != nil }
            if available {
                try await host.waitForUI { whyNotControl("Inspect a piece", in: host) != nil }
            }
            #expect((whyNotControl("Show threats", in: host) != nil) == available)
            #expect((whyNotControl("Inspect a piece", in: host) != nil) == available)
        }
        try await checkThreats(false, waitingFor: "Analyze from here")
        #expect(!host.hasMoreMenu)
        let hint = try #require(whyNotControl("Hint", in: host)?.accessibilityFrame?())
        let reveal = try #require(whyNotControl("Show solution", in: host)?.accessibilityFrame?())
        #expect(hint.size == reveal.size && hint.height >= 40)
        #expect(hint.maxX < reveal.minX && hint.midY == reveal.midY)
        for (key, code) in [("s", UInt16(1)), ("n", UInt16(45))] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            try #require(window.performKeyEquivalent(with: event))
        }
        #expect(advances == 2)
        let line = try #require(invitation.example.solution)
        let expected = try #require(PracticeLesson.revealedMiss(for: puzzle, published: line, at: 0,
                                                               move: miss, checked: nil))
        #expect(!accessiblePracticeText(host).contains(expected))
        #expect(whyNotControl("Your line", in: host) == nil)
        try await press("Analyze from here")
        try await checkThreats(true, waitingFor: "Back to practice")
        try await press("Back to practice")
        try await checkThreats(false, waitingFor: "Show solution")
        // The shared store draws a different published position each time.
        // Only a saved or locally proven reply should be offered on resume.
        let preview = PracticeMiss(root: puzzle.line, prefix: [], move: miss.uci, expected: line[0],
                                   assessment: puzzle.cached(miss), published: true)
        #expect((whyNotControl("Show reply", in: host) != nil) == (preview?.localResponse?.arrow != nil))
        if preview != nil {
            try await press("Show reply")
            try await checkThreats(false, waitingFor: "Back to retry")
            try await press("Back to retry")
            try await checkThreats(false, waitingFor: "Show solution")
        }
        #expect(!accessiblePracticeText(host).contains(expected))
        #expect(whyNotControl("Your line", in: host) == nil)
        try await press("Show solution")
        try await host.waitForUI { whyNotControl("Your line", in: host) != nil }
        let first = try #require(puzzle.board.replay(line)?.first)
        #expect(whyNotControl("Compare \(first.san)", in: host) != nil)
        #expect(whyNotControl("Show threats", in: host) == nil)
        #expect(whyNotControl("Analyze from here", in: host) == nil)
        try await host.waitForUI { whyNotControl("Inspect a piece", in: host) != nil }
        let titles = try await host.moreMenuTitles()
        #expect(titles.contains("Analyze from here") && titles.contains("Show threats"))
        #expect(!titles.contains("Try again"))
        try await host.chooseMore("Show threats")
        try await host.waitForUI { whyNotControl("Inspect a piece", in: host) == nil }
        #expect(!defaults.bool(forKey: "showThreats"))
        try await host.chooseMore("Show threats")
        try await host.waitForUI { whyNotControl("Inspect a piece", in: host) != nil }
        try await host.chooseMore("Try another move…")
        try await host.waitForUI { whyNotControl("Back to feedback", in: host) != nil }
        try await press("Back to feedback")
        try await host.waitForUI { whyNotControl("Your line", in: host) != nil }
        #expect(whyNotControl("Stop replay", in: host) == nil)
        #expect(whyNotControl("Replay line", in: host) != nil)
        let done = try #require(whyNotControl("Done", in: host)?.accessibilityFrame?())
        #expect(!accessiblePracticeText(host).contains("What would you try instead?"))
        try await press("Your line")
        #expect(whyNotControl("Done", in: host)?.accessibilityFrame?() == done)
        for _ in 0..<30 {
            if accessiblePracticeText(host).contains(expected) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let text = accessiblePracticeText(host)
        #expect(text.contains(expected))
        #expect(!text.contains("What would you try instead?") && !text.contains("What’s your opponent’s best reply?"))
        #expect(defaults.bool(forKey: "showThreats"))
        try await press("Try again")
        try await checkThreats(false, waitingFor: "Show solution")
        #expect(whyNotControl("Your line", in: host) == nil)
    }

    @Test func lichessCombinationUsesRevealedSolverStepAndPreservesTheFirstMiss() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Re-import a published combination with a decision at the second solver move.
        let bundled = ReferencePuzzleStore(file: folder.appendingPathComponent("bundle.sqlite"), includeStarters: true)
        let examples = try await bundled.starterPuzzles()
        let row = try #require(examples.keys.sorted().lazy.compactMap { examples[$0] }.first { example in
            guard !example.puzzle.board.needsTables, let line = example.solution, line.count >= 3,
                  let frames = example.puzzle.board.replay(line) else { return false }
            return example.puzzle.board.legalMoves.count > 1 && frames[1].position.legalMoves.count > 1
        })
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("reference.sqlite"))
        try await store.cache(row)
        let id = UUID()
        let history = try ReferenceExposure(games: [], practice: Practice())
        let invitation = try #require(try await store.invite(nil, focus: nil, excluding: history,
            source: .lichess, range: 1...5000, turnID: id))
        try await store.displayDailyReference(id)
        let first = try #require(row.puzzle.solution)
        try #require(try await store.playExample(invitation, at: 0, move: first) == .reply)
        try #require(try await store.playExample(invitation, at: 2, move: nil) == .missed)
        let turn = try #require(try await store.dailyReference(id))
        let solution = try #require(turn.invitation?.example.solution)
        let frames = try #require(turn.puzzle.board.replay(solution))
        let ply = turn.cursor.ply
        #expect(ReferenceTurn.question(turn.puzzle, published: solution, ply: ply, revealed: false) == nil)
        let question = try #require(ReferenceTurn.question(turn.puzzle, published: solution, ply: ply, revealed: true))
        #expect(question.line.board == frames[1].position)
        #expect(question.best == frames[2].move)
        #expect(question.side == row.puzzle.board.turn)
        let start = question.choosing(question.turns[0].id)
        #expect(start.line.board == row.puzzle.board && start.best == first)
        let completed = try #require(ReferenceTurn.question(turn.puzzle, published: solution, ply: solution.count - 1,
            revealed: true, replayStep: solution.count, solved: true))
        #expect(completed.selected.ply == 0 && completed.turns[1].ply == 2)
        let proof = try #require(ReferenceTurn.question(row.puzzle, published: nil, ply: 0, revealed: true))
        #expect(proof.best == first && proof.line.board == row.puzzle.board)
        let restored = try #require(try await store.dailyReference(id))
        #expect(restored.cursor.ply == 2 && restored.cursor.retry && !restored.cursor.solved)
        #expect(try await store.difficulty().graded == 1)

        // Finish the retry and reopen the daily turn at the accepted move.
        for index in stride(from: ply, to: frames.count, by: 2) {
            _ = try await store.playExample(invitation, at: index, move: frames[index].move)
        }
        let saved = try #require(try await store.dailyReference(id))
        try #require(saved.cursor.solved)
        let library = Library()
        library.useTemporaryLibrary()
        let view = ReferenceTurn(seed: saved.puzzle, sources: [], remaining: 1, directed: false, reason: nil,
                                 leave: {}, next: { _ in }, invitation: saved.invitation, daily: saved, turnID: id, store: store)
        let host = NSHostingView(rootView: view.environment(library).environment(LocalEngine())
            .environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1180, height: 850),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await host.waitForUI { accessiblePracticeText(host).contains("Correct move") }
        #expect(whyNotControl("Done", in: host) != nil)
        #expect(whyNotControl("Try again", in: host) == nil)
        let titles = try await host.moreMenuTitles()
        #expect(!titles.contains("Try again"))
        #expect(try await store.difficulty().graded == 1)
    }
}
