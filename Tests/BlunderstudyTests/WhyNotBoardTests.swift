import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

@MainActor
struct WhyNotBoardTests {
    private struct Feedback: View {
        let question: WhyNotQuestion
        @State private var selection: WhyNotQuestion?

        var body: some View {
            let position = question.line.board.playing(question.best)
            let turn = TrainingTurn(id: "feedback", position: position, phase: .feedback)
            TrainingLayout(inspectorWidth: TrainingInspector.practice, physical: turn) {
                ChessBoard(position: position, side: question.side)
            } inspector: {
                WhyNotButton { selection = question }
            }
            .whyNot($selection, physical: turn)
        }
    }

    @Test func repeatedArrowsUseTheLiveReplayStep() throws {
        _ = NSApplication.shared
        let replay = Replay(position: Position(), line: ["e2e4", "e7e5", "g1f3"], step: 1)
        var step = 1
        let host = NSHostingView(rootView: replay.controls(Binding(get: { step }, set: { step = $0 })))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 360, height: 80),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        for (text, code, expected) in [("\u{f703}", 124, 3), ("\u{f702}", 123, 1)] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: true, keyCode: UInt16(code)))
            for _ in 0..<2 { try #require(window.performKeyEquivalent(with: event)) }
            #expect(step == expected)
        }
    }

    @Test func jumpBetweenRevealedTurnsAndReturnToFeedback() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let line = try LabLine(start: Position())
        let moves = ["e2e4", "e7e5", "g1f3", "b8c6", "f1c4"]
        let question = try #require(WhyNotQuestion.after(line: line, solution: moves, ply: 4,
            revealed: true, replayStep: 5, solved: true))
        let host = NSHostingView(rootView: Feedback(question: question).environment(\.accessibilityEnabled, true)
            .environment(LocalEngine(preferences: defaults)).defaultAppStorage(defaults))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 940, height: 640),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        for (label, square) in [("Compare a move", "e2, White Pawn"), ("2. Nf3", "e5, Black Pawn"),
                                ("3. Bc4", "c6, Black Knight"), ("1. e4", "e2, White Pawn"),
                                ("Back to feedback", "e4, White Pawn")] {
            let control = try #require(whyNotControl(label, in: host), "Missing \(label)")
            try #require(control.accessibilityPerformPress?() == true)
            await Task.yield()
            #expect(whyNotControl(square, in: host) != nil, "After \(label)")
        }
    }

    @Test func screenExplorationKeepsChessnutMountedButIgnoresSensorMoves() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Synthetic notifications only. Never scan for or connect to a real board.
        let board = TrainingBoard(defaults: defaults, delay: .zero, connect: { _ in })
        board.select(true)
        board.manual = .black
        let root = try Position(fen: "4k3/8/8/3n4/2P1P3/8/8/4K3 w - - 0 1")
        let line = try LabLine(start: root)
        let question = try #require(WhyNotQuestion.after(line: line, solution: ["e4d5"], ply: 0, revealed: true))
        let host = NSHostingView(rootView: Feedback(question: question)
            .environment(\.trainingBoard, board).environment(\.chessnutEnabled, true)
            .environment(\.scenePhase, .active).environment(\.accessibilityEnabled, true)
            .environment(LocalEngine(preferences: defaults)).defaultAppStorage(defaults))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1140, height: 820),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func press(_ label: String) async throws {
            let control = try #require(whyNotControl(label, in: host), "Missing \(label)")
            try #require(control.accessibilityPerformPress?() == true)
            await Task.yield()
            host.layoutSubtreeIfNeeded()
        }
        host.layoutSubtreeIfNeeded()
        let owner = try #require(board.owner)
        try await press("Compare a move")
        #expect(whyNotControl("d5, Black Knight", in: host) != nil)
        try #require(board.owner != nil)
        let receive = try #require(board.connection.immediateInput)
        let other = try #require(question.otherCaptures.first)
        for position in [root, root.playing(other)] {
            let reading = try #require(ChessnutPlacement(pieces: Array(position.pieces)))
            receive(reading.oriented(.black), .zero)
            await board.waitForSettlement()
            #expect(board.status == .idle)
        }
        #expect(whyNotControl("d5, Black Knight", in: host) != nil)
        try await press("Back to feedback")
        #expect(whyNotControl("d5, White Pawn", in: host) != nil)
        #expect(board.owner == owner && board.enabled && board.manual == .black)
    }
}
