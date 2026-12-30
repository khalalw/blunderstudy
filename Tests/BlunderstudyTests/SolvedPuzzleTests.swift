import AppKit
import SwiftUI
import Testing
@testable import TrainerCore
@testable import Blunderstudy

@MainActor
struct SolvedPuzzleTests {
    @Test func manualPuzzleHistoryAnimatesOnlyThePlayedPrefix() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let exercise = Exercise.sample("sample-03")
        let decision = try #require(Decision(exercise, library: []))
        let run = PuzzleRun(line: ["d5e7", "g8h8", "e7c8"], ply: 2)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(ReplaySpeed.slow.rawValue, forKey: "replaySpeed")
        let prompt = PuzzlePlayer(library: library, exercise: exercise, decision: decision, run: run, next: {})
        let host = NSHostingView(rootView: prompt.defaultAppStorage(defaults)
            .environment(library).environment(LocalEngine(preferences: defaults)).environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1140, height: 820),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await host.waitForUI { whyNotControl("h8, Black King", in: host) != nil }
        for (back, square) in [(true, "g8, Black King, in check"), (true, "d5, White Knight"), (false, "e7, White Knight")] {
            let old = host.replaySurface
            try #require(try pressReplayArrow(back ? NSLeftArrowFunctionKey : NSRightArrowFunctionKey, in: window))
            host.refreshHost()
            try host.expectSlide(replacing: old, speed: .slow)
            #expect(whyNotControl(square, in: host) != nil)
            #expect(!accessiblePracticeText(host).contains("Nxc8"))
        }
        #expect(library.practice.attempts.isEmpty)
    }

    @Test func personalPickReasonRequiresTheMatchingAnswerAndStaysOffBlindRetries() throws {
        let game = try #require(PGN.parse(Data("1.e4 c5 2.Nf3 d6 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 0)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item])
        let move = try #require(game.positions[0].parse("d4"))
        let miss = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: [move.uci],
                              verdict: "", detail: "", stable: true, grade: .miss)
        for first in [true, false] {
            library.edit {
                $0.start(items: [exercise], minutes: 5, games: [item])
                if first { $0.active?.weaknessReason = "Why this position" }
            }
            let saved = try JSONEncoder().encode(library.practice)
            let resumed = try JSONDecoder().decode(Practice.self, from: saved)
            library.edit { $0 = resumed }
            #expect(library.personalPickReason() == nil)
            library.edit { $0.submit(move, library: [item]) }
            let answer = try #require(library.practice.answer)
            #expect(library.personalPickReason() == nil)
            library.edit { $0.record(miss, for: answer.id, library: [item]) }
            let expected = first ? "Why this position" : nil
            #expect(library.personalPickReason() == expected)
            library.edit { $0.retryNow(answer.id, library: [item]) }
            #expect(library.personalPickReason() == nil)
            #expect(library.personalPickReason(showingSolution: true) == expected)
            library.edit { $0.finish() }
        }
    }

    @Test func replyKeepsSolverSideAndOnlyUsesVisibleHistory() throws {
        let game = try #require(PGN.parse(Data("1.e4 c5 2.Nf3 d6 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        let exercise = Exercise.game(item.id, 1)
        let decision = try #require(Decision(exercise, library: [item]))
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item])
        library.edit { $0.start(items: [exercise], minutes: 5, games: [item]) }
        #expect(library.practice.awaitingFirstDisplay)
        library.displayExercise(exercise, rate: 0)
        #expect(!library.practice.awaitingFirstDisplay)
        let move = try #require(decision.position.parse("e5"))
        library.edit { $0.submit(move, library: [item]) }
        let id = try #require(library.practice.answer?.id)
        let result = Assessment(best: "c7c5", bestLine: ["c7c5", "g1f3"], playedLine: ["e7e5", "g1f3"],
                                verdict: "Sound alternative", detail: "", stable: true, grade: .sound)
        library.edit { $0.record(result, for: id, library: [item]) }
        let answer = try #require(library.practice.answer)
        #expect(answer.score == .sound)
        let tree = try AnalysisBoard(decision: decision, continuation: answer.moves)
        let reply = try #require(tree.position.parse("Bc4"))
        var active: LinkedAnalysis?
        let destination = Binding(get: { active }, set: { active = $0 })
        try destination.openAnalysis(tree, adding: reply, from: tree.position, side: decision.position.turn,
                                     library: library, gameID: item.id)
        let link = try #require(active)
        #expect(link.side == .black && link.gameID == item.id && link.library === library && !link.reference)
        #expect(link.session.tree.history.moves.map(\.uci) == ["e2e4", "e7e5", "f1c4"])
        link.session.tree.goBack(to: 1)
        #expect(link.session.tree.continuations == [reply])
        #expect(tree.continuations.isEmpty)
        #expect(library.practice.answer == answer && library.practice.attempts.count == 1)
        active = nil
        try destination.openAnalysis(tree, side: .black)
        #expect(active?.session.tree.ply == 1 && active?.session.tree.continuations.isEmpty == true)
    }

    @Test func rejectsStaleIllegalAndTerminalRepliesWithoutPresenting() throws {
        var active: LinkedAnalysis?
        let destination = Binding(get: { active }, set: { active = $0 })
        let tree = try AnalysisBoard()
        let move = try #require(tree.position.parse("e4"))
        let other = tree.position.playing(move)
        let illegal = try #require(other.parse("c5"))
        #expect(throws: LabError.invalid) {
            try destination.openAnalysis(tree, adding: move, from: other, side: .white)
        }
        #expect(throws: LabError.invalid) {
            try destination.openAnalysis(tree, adding: illegal, from: tree.position, side: .white)
        }
        let draw = try AnalysisBoard(start: Position(fen: "7k/8/8/8/8/8/8/7K w - - 0 1"))
        let king = try #require(draw.position.legalMoves.first)
        #expect(!draw.canPlay)
        #expect(throws: LabError.invalid) {
            try destination.openAnalysis(draw, adding: king, from: draw.position, side: .black, reference: true)
        }
        #expect(active == nil)
    }
}
