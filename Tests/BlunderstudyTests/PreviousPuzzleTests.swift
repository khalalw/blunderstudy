import AppKit
import SwiftUI
import Testing
@testable import TrainerCore
@testable import Blunderstudy

@MainActor
struct PreviousPuzzleTests {
    private struct TodayHost: View {
        let library: Library
        let answered: DailySession
        let recall: PuzzleRecall
        let workspace: WorkspaceNavigation

        var body: some View {
            TodayPractice(library: library, session: answered, close: {})
                .puzzleRecallHost(recall).workspaceHost(workspace).environment(library)
        }
    }

    @Test(arguments: ["c5", "d5", nil])
    func advancingStudyKeepsTheFirstAnswerAndEachSavedReply(response: String?) async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let study = try Study.importing("1.e4 e5 (1...c5) *", metadata: LabMetadata(title: "Replies"))
        let drill = try StudyDrill(study: study, item: nil, side: .black, start: ["e2e4"],
                                   lines: [["e2e4", "e7e5"], ["e2e4", "c7c5"]])
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill))
        try #require(library.beginStudyReviews(minutes: 5))
        let prompt = try #require(library.studyPrompt)
        let session = try #require(library.practice.daily)
        #expect(PreviousPuzzle(study: library) == nil)
        let move = try response.map { text in try #require(prompt.position.parse(text)) }
        try #require(library.answerStudy(prompt, move: move, session: session))
        let answered = try #require(library.practice.daily)
        let due = try #require(library.practice.studyCards?.first?.due)

        // Return advances through the actual Today callback before the slot is cleared.
        let recall = PuzzleRecall()
        let workspace = WorkspaceNavigation()
        let view = TodayHost(library: library, answered: answered, recall: recall, workspace: workspace)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        defer { window.contentView = nil }
        window.contentView?.layoutSubtreeIfNeeded()
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        try #require(window.performKeyEquivalent(with: event))
        let previous = try #require(recall.previous)
        #expect(library.practice.daily?.current == nil)
        #expect(previous.root.moves.map(\.uci) == ["e2e4"])
        #expect(previous.root.board.turn == .black && !previous.available(during: prompt.position))
        #expect(!previous.available(during: Position())) // The board would highlight e4.
        #expect(previous.played == (move.map { [$0.uci] } ?? []))
        #expect(previous.solution.isEmpty && previous.answerID == nil)
        #expect(previous.savedReplies.map(\.uci) == ["e7e5", "c7c5"])
        for reply in previous.savedReplies {
            let tree = try AnalysisBoard(line: previous.root, continuation: [reply.uci])
            #expect(tree.position == prompt.position.playing(reply))
        }
        let revision = library.changeNumber
        let host = try #require(window.contentView)
        recall.open()
        try await host.waitForUI { !workspace.isEmpty }
        recall.close()
        try await host.waitForUI { workspace.isEmpty }
        #expect(library.changeNumber == revision)
        #expect(library.practice.studyCards?.first?.due == due)
        #expect(library.practice.studyCards?.first?.card?.reps == 1)
        #expect(library.practice.attempts.isEmpty)
    }

    @Test func recallFreezesOnlyTimeSpentInReview() throws {
        let recall = PuzzleRecall()
        recall.open(at: 5)
        #expect(recall.opened == nil && recall.uptime(at: 10) == 10)
        recall.previous = PreviousPuzzle(root: try LabLine(start: Position()), played: ["e2e4"])
        recall.open(at: 12)
        recall.open(at: 18)
        #expect(recall.uptime(at: 30) == 12)
        recall.close(at: 32)
        recall.close(at: 35)
        #expect(recall.uptime(at: 37) == 17)
        recall.open(at: 40)
        #expect(recall.uptime(at: 65) == 20)
        recall.close(at: 70)
        #expect(recall.uptime(at: 75) == 25)
    }

    @Test func sameVisibleBoardStaysBlindDespiteDifferentHistory() throws {
        let root = Position()
        let previous = PreviousPuzzle(root: try LabLine(start: root), played: ["e2e4"], reference: true)
        let pieces = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR"
        let changedRights = try Position(fen: "\(pieces) w - - 8 12")
        let changedSide = try Position(fen: "\(pieces) b - - 8 12")
        let different = root.playing(try #require(root.parse("e4")))
        #expect(!previous.available(during: root))
        #expect(!previous.available(during: changedRights))
        #expect(previous.available(during: changedSide))
        #expect(previous.available(during: different))
    }

    @Test func overlappingLinesCannotShowTheNextAnswer() throws {
        let root = try LabLine(start: Position())
        let previous = PreviousPuzzle(root: root, played: ["e2e4", "c7c5"], solution: ["d2d4", "d7d5"])
        let afterE4 = try #require(root.board.replay(["e2e4"])?.last?.position)
        let afterD4 = try #require(root.board.replay(["d2d4"])?.last?.position)
        let afterReply = try #require(root.board.replay(previous.played)?.last?.position)
        #expect(!previous.available(during: afterE4))
        #expect(!previous.available(during: afterD4))
        #expect(previous.available(during: afterReply))
    }

    @Test func blackDecisionCanBeReplayedAfterAdvancingWithoutRegrading() throws {
        let game = try #require(PGN.parse(Data("1.e4 c5 2.Nf3 d6 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        let first = Exercise.game(item.id, 1), next = Exercise.game(item.id, 3)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item])
        library.edit { $0.start(items: [first, next], minutes: 5, games: [item]) }
        library.displayExercise(first, rate: 0)
        #expect(PreviousPuzzle(personal: library) == nil)
        let move = try #require(game.positions[1].parse("a6"))
        library.edit { $0.submit(move, library: [item]) }
        let id = try #require(library.practice.answer?.id)
        let result = Assessment(best: "c7c5", bestLine: ["c7c5", "g1f3"], playedLine: ["a7a6", "g1f3"],
                                verdict: "Fixture", detail: "", stable: true, grade: .miss)
        library.edit { $0.record(result, for: id, library: [item]) }
        let due = try #require(library.practice.dueDate(first))
        let original = try #require(PreviousPuzzle(personal: library))
        #expect(original.played == ["a7a6"] && original.solution == result.bestLine)

        // A correct retry changes the line the player wants to revisit, but the miss still counts.
        library.edit { $0.retryNow(id, library: [item]) }
        library.edit { $0.playRetry(game.moves[1], attempt: id, expectedPly: 0, library: [item]) }
        let recall = PuzzleRecall()
        recall.previous = PreviousPuzzle(personal: library)
        library.edit { $0.advance() }
        library.displayExercise(next, rate: 0)
        let revision = library.changeNumber
        #expect(PreviousPuzzle(personal: library) == nil)

        recall.open(at: 100)
        let snapshot = try #require(recall.previous)
        #expect(recall.opened == 100 && snapshot.available(during: game.positions[3]))
        #expect(snapshot.gameID == item.id && !snapshot.reference)
        #expect(snapshot.root.moves.map(\.uci) == ["e2e4"] && snapshot.played == ["c7c5"])
        let replay = Replay(position: snapshot.root.board, line: snapshot.played, step: 1)
        #expect(snapshot.root.board.turn == .black && replay.position.turn == .white)
        #expect(replay.position == game.positions[2])
        let analysis = try AnalysisBoard(line: snapshot.root, continuation: snapshot.played)
        #expect(analysis.history.moves.map(\.uci) == ["e2e4", "c7c5"] && analysis.continuations.isEmpty)
        recall.close(at: 110)
        #expect(recall.opened == nil && library.changeNumber == revision)
        #expect(library.practice.active?.current == next && library.practice.answer == nil)
        #expect(library.practice.attempts.map(\.score) == [.miss])
        #expect(library.practice.dueDate(first) == due)
    }

    @Test func finishedEndingReplaysOnlyMovesAfterTheSeed() throws {
        let start = try Position(fen: "7k/5K2/8/8/8/8/8/R7 b - - 0 1")
        let first = try #require(start.parse("Kh7"))
        let line = try LabLine(start: start, moves: [first])
        let seed = LabExercise(source: .study("Fixture"), line: line, goal: .win, evidence: "Fixture")
        var run = LabRun(seed: seed, selection: .chosen, now: .now)
        #expect(PreviousPuzzle(ending: run) == nil)
        let mate = try #require(line.board.parse("Rh1"))
        run.push(mate, now: .now)
        let snapshot = try #require(PreviousPuzzle(ending: run))
        #expect(snapshot.root.moves == line.moves && snapshot.played == ["a1h1"])
        #expect(try AnalysisBoard(line: snapshot.root, continuation: snapshot.played).position == run.line.board)
        run.checks = [LabCheck(id: UUID(), ply: run.start, submitted: .now)]
        #expect(PreviousPuzzle(ending: run) == nil)
    }
}
