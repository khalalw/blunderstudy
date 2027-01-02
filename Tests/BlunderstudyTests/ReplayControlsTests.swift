import AppKit
import SwiftUI
import Testing
@testable import TrainerCore
@testable import Blunderstudy

struct ReplayControlsTests {
    @MainActor @Test(arguments: [273, 288])
    func practiceComparisonSharesOneRowWithReplay(width: Int) throws {
        var step = 1
        var best: Bool?
        let choice = PracticeComparison(move: "exd8=Q+", played: "exd8=N", showingBest: false,
                                        compare: { best = true }, yourLine: { best = false })
        let board = try Position(fen: "k2r4/4P3/7p/8/8/8/8/K7 w - - 0 1")
        let replay = Replay(position: board, line: ["e7d8n", "a8a7"], step: step)
        let controls = replay.practiceControls(Binding(get: { step }, set: { step = $0 }),
                                               playback: .constant(nil), comparison: choice)
        let window = window(controls.environment(\.accessibilityEnabled, true))
        defer { window.contentView = nil }
        window.setContentSize(NSSize(width: CGFloat(width), height: 60))
        let host = try #require(window.contentView)
        host.refreshHost()
        var frames: [CGRect] = []
        for label in ["Previous", "Compare exd8=Q+", "Your line", "Next move", "Replay line"] {
            let button = try #require(whyNotControl(label, in: host), "Missing \(label)")
            let frame = try #require(button.accessibilityFrame?())
            if let previous = frames.last {
                #expect(previous.maxX <= frame.minX)
                #expect(abs(previous.midY - frame.midY) <= 1)
            }
            frames.append(frame)
        }
        #expect(frames[4].maxX - frames[0].minX <= CGFloat(width))
        #expect(frames[1].width >= 64 && frames[2].width >= 64)
        #expect(!accessiblePracticeText(host).contains(replay.label))
        try #require(whyNotControl("Compare exd8=Q+", in: host)?.accessibilityPerformPress?() == true)
        #expect(best == true)
        try #require(whyNotControl("Your line", in: host)?.accessibilityPerformPress?() == true)
        #expect(best == false)
        try #require(try pressReplayArrow(NSRightArrowFunctionKey, in: window))
        #expect(step == 2)
    }

    @MainActor @Test(arguments: [["e2e4"], ["e2e4", "e7e5"]])
    func matchingPracticeMovesNeedOnlyOneLabel(line: [String]) throws {
        let choice = PracticeComparison(move: "e4", played: "e4", showingBest: true, compare: {}, yourLine: {})
        let replay = Replay(position: Position(), line: line, step: 1)
        let controls = replay.practiceControls(.constant(1), comparison: choice, played: "e4")
        let window = window(controls.environment(\.accessibilityEnabled, true))
        defer { window.contentView = nil }
        let host = try #require(window.contentView)
        host.refreshHost()
        let text = accessiblePracticeText(host)
        #expect(text.contains("e4") && !text.contains("Your move") && !text.contains("1 / 2"))
        #expect(whyNotControl("Your line", in: host) == nil)
        #expect(whyNotControl("Previous", in: host) != nil)
    }

    @MainActor @Test func comparisonButtonsHaveMatchingHitTargets() throws {
        _ = NSApplication.shared
        let view = CompareMoves(move: "Ne7+", compare: {}, yourLine: {}).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: -3000, y: -3000, width: 288, height: 44),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let frames = (host.accessibilityChildren() ?? []).compactMap { ($0 as AnyObject).accessibilityFrame?() }
        try #require(frames.count == 2)
        #expect(frames[0].height == frames[1].height && frames[1].height >= 40)
    }

    @Test func comparisonPausesButKeepsTheRemainingLineAvailable() throws {
        let start = Position()
        let root = start.playing(try #require(start.parse("e4")))
        let line = ["d7d5", "e4d5", "d8d5", "f1c4", "d5c4", "h2h3", "h7h6", "d2d3", "c4a6", "g1f3", "g8f6", "e1g1"]
        let frame = Replay(position: root, line: line, step: 5, comparisonFrom: 0)
        #expect(frame.pause?.materialChange == 3 && frame.pause?.isExchange == false)
        #expect(frame.playbackEnd(from: 0) == 5 && frame.label.contains("Qxc4"))
        #expect(frame.playbackEnd(from: 5) == line.count)
        let tail = Replay(position: root, line: line, step: line.count, comparisonFrom: 0)
        #expect(tail.label.contains("O-O") && tail.current == line.count)
        // Explicit solution playback is separate from engine comparisons.
        #expect(Replay(position: root, line: line, step: 0).playbackEnd(from: 0) == line.count)
    }

    @Test func opponentComparisonKeepsThePlayersPerspective() throws {
        let root = try Position(fen: "2r3k1/p5pp/6B1/8/4N3/8/P6P/6K1 w - - 0 1")
        let line = ["g6f7", "g8f7", "e4d6", "f7e6", "d6c8", "g7g6", "h2h3"]
        let replay = Replay(position: root, line: line, step: 5, comparisonFrom: 1)
        let pause = try #require(replay.pause)
        #expect(pause.summary(opponent: replay.opponentComparison) == "Gained the exchange")
    }

    @Test func quietPreviewRetainsManualMovesPastTwelvePlies() throws {
        let moves = ["e2e4", "e7e5", "g1f3", "b8c6", "f1c4", "f8c5", "c2c3", "g8f6", "d2d3", "d7d6",
                     "e1g1", "e8g8", "f1e1", "a7a6"]
        let replay = Replay(position: Position(), line: moves, step: 0, limit: 255, comparisonFrom: 0)
        #expect(replay.pause == nil && replay.playbackEnd(from: 0) == 12)
        #expect(replay.count == 14 && replay.playbackEnd(from: 12) == 14)
        let preview = Replay(position: Position(), line: moves, step: 13, limit: moves.count)
        #expect(preview.visibleMoves == Array(moves.prefix(13)))
        #expect(preview.nextMove?.uci == moves.last)
    }

    @MainActor private func window(_ view: some View) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 680),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        return window
    }

    @MainActor @Test(arguments: [0...4, 12...16])
    func heldArrowsRespectTheSourceAndHistoryBounds(range: ClosedRange<Int>) throws {
        _ = NSApplication.shared
        var ply = range.lowerBound + 2
        let controls = LabReplayControls(ply: Binding(get: { ply }, set: { ply = $0 }), range: range)
        let window = window(controls)
        defer { window.contentView = nil }
        window.contentView?.refreshHost()

        // Dispatch every repeat against the same rendered buttons, including one past each end.
        for (arrow, delta) in [(NSRightArrowFunctionKey, 1), (NSLeftArrowFunctionKey, -1)] {
            let end = delta > 0 ? range.upperBound : range.lowerBound
            while ply != end {
                let expected = ply + delta
                try #require(try pressReplayArrow(arrow, in: window, isRepeat: true))
                try #require(ply == expected)
            }
            _ = try pressReplayArrow(arrow, in: window, isRepeat: true)
            #expect(ply == end)
        }
    }

    @MainActor @Test func heldArrowsInAnalysisFollowTheGameAcrossAFork() throws {
        let pgn = "1.e4 e5 2.Nf3 Nc6 3.Bc4 Bc5 4.c3 Nf6 5.d3 d6 6.O-O O-O 7.Re1 a6 1-0"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let session = AnalysisSession(try AnalysisBoard(reviewing: game, ply: 7, continuation: ["d7d6"]))
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let view = AnalysisBoardView(session: session, perspective: .white, library: nil)
            .environment(LocalEngine(preferences: defaults))
        let window = window(view)
        defer { window.contentView = nil }
        window.contentView?.refreshHost()
        for ply in (1...8).reversed() {
            try #require(try pressReplayArrow(NSLeftArrowFunctionKey, in: window, isRepeat: true))
            #expect(session.tree.position == game.positions[ply - 1])
        }
        window.contentView?.refreshHost()
        for ply in game.moves.indices {
            try #require(try pressReplayArrow(NSRightArrowFunctionKey, in: window, isRepeat: true))
            #expect(session.tree.position == game.positions[ply + 1])
        }
    }

    @MainActor @Test func repertoirePreviewAndUndoSlideTheSameReplyWithoutSaving() async throws {
        let game = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 Nc6 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .now)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item])
        let pool = MaterialPool(item)
        let coverage = OpeningCoverage(games: [item], analyses: [:], practice: library.practice,
                                       pool: pool, side: .black, days: nil)
        let entry = try #require(coverage.entries.first)
        let reply = try #require(entry.position.parse("c5"))
        let chapter = try entry.makeChapter(adding: reply)
        try #require(library.saveStudy(chapter))
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(ReplaySpeed.slow.rawValue, forKey: "replaySpeed")
        let view = RepertoireView(library: library, scope: ReportScope(pool: pool, days: 0), side: .black, explore: { _ in })
        let window = window(view.environment(library).environment(\.accessibilityEnabled, true).defaultAppStorage(defaults))
        defer { window.contentView = nil }
        window.setContentSize(NSSize(width: 1140, height: 760))
        let host = try #require(window.contentView)
        try await host.waitForUI { whyNotControl("Try c5", in: host) != nil }

        for (button, square) in [("Try c5", "c5"), ("Undo", "c7")] {
            let previous = host.replaySurface
            let control = try #require(whyNotControl(button, in: host))
            try #require(control.accessibilityPerformPress?() == true)
            host.refreshHost()
            #expect(whyNotControl("\(square), Black Pawn", in: host) != nil)
            try host.expectSlide(replacing: previous, speed: .slow)
        }
        #expect(library.practice.repertoire?[entry.id] == nil)
    }

    @MainActor @Test func todayKeyboardReplayReachesBothEnds() throws {
        let pgn = Data("[Result \"0-1\"]\n\n1.f3 e5 2.g4 Qh4# 0-1".utf8)
        let game = try #require(PGN.parse(pgn).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .now)
        let library = Library()
        library.useTemporaryLibrary()
        let window = window(RecentBoard(item: item, library: library).environment(\.accessibilityEnabled, true))
        defer { window.contentView = nil }
        let host = try #require(window.contentView)
        host.refreshHost()
        for label in ["Start", "Back", "Forward", "End"] {
            let frame = try #require(whyNotControl(label, in: host)?.accessibilityFrame?(), "Missing \(label)")
            #expect(frame.width == 24 && frame.height == 32)
        }

        #expect(try !pressReplayArrow(NSLeftArrowFunctionKey, in: window))
        for key in [NSRightArrowFunctionKey, NSLeftArrowFunctionKey, NSRightArrowFunctionKey] {
            for _ in game.moves { #expect(try pressReplayArrow(key, in: window)) }
            #expect(try !pressReplayArrow(key, in: window))
        }
    }

    @MainActor @Test func reviewRefreshKeepsTheSlideAndReversingReplacesIt() async throws {
        let game = try #require(PGN.parse(Data("1.e4 d5 2.exd5 Qxd5 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .now)
        let library = Library()
        library.useTemporaryLibrary()
        library.confirmImport([item])
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(ReplaySpeed.slow.rawValue, forKey: "replaySpeed")
        let review = GameReview(item: item, library: library, startPly: 2, back: {})
        let window = window(review.environment(LocalEngine(preferences: defaults))
            .environment(library).environment(\.accessibilityEnabled, true).defaultAppStorage(defaults))
        window.setContentSize(NSSize(width: 1140, height: 760))
        window.setFrameOrigin(NSPoint(x: -3900, y: -3900))
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        let host = try #require(window.contentView)
        // Check the submitted animations directly so the test needs no frame-rate threshold.
        try #require(try pressReplayArrow(NSRightArrowFunctionKey, in: window))
        host.refreshHost()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            #expect(host.replaySurface == nil)
            return
        }
        let forward = try #require(host.replaySurface)
        let layers = try #require(forward.layer?.sublayers)
        try #require(layers.count == 2)
        let slide = try #require(layers[1].animation(forKey: "position") as? CABasicAnimation)
        #expect(slide.duration == ReplaySpeed.slow.duration)
        #expect(layers[0].animation(forKey: "opacity") != nil && layers[0].opacity == 0)
        #expect(layers[0].position == layers[1].position)
        let origin = try #require((slide.fromValue as? NSValue)?.pointValue)
        #expect(origin.x < layers[1].position.x && origin.y < layers[1].position.y)
        library.revealedSolution(.game(item.id, 1))
        host.refreshHost()
        #expect(host.replaySurface === forward)
        #expect(forward.layer?.sublayers?.last === layers[1])
        #expect(layers[1].animation(forKey: "position") === slide)

        try #require(try pressReplayArrow(NSLeftArrowFunctionKey, in: window))
        host.refreshHost()
        let reverse = try #require(host.replaySurface)
        #expect(reverse !== forward)
        let capture = try #require(reverse.layer?.sublayers?.first)
        let piece = try #require(reverse.layer?.sublayers?.last)
        #expect(capture.opacity == 1)
        #expect(piece.position == origin)

        // Only the capture fade may finish. Neither the old slide's cancellation
        // nor the nominal duration should remove the paused piece.
        piece.speed = 0
        for layer in layers { layer.removeAllAnimations() }
        try await host.waitForUI { capture.animation(forKey: "opacity") == nil }
        #expect(host.replaySurface === reverse)
        #expect(piece.animation(forKey: "position") != nil)
        piece.speed = 1
        try await host.waitForUI { host.replaySurface == nil }
        #expect(whyNotControl("e4, White Pawn", in: host) != nil)
        #expect(whyNotControl("d5, Black Pawn", in: host) != nil)
    }

    @MainActor @Test func steppingThroughFeedbackStopsAutomaticPlayback() throws {
        var step = 1
        var playback: UUID? = UUID()
        let replay = Replay(position: Position(), line: ["e2e4", "e7e5"], step: step)
        let controls = replay.controls(Binding(get: { step }, set: { step = $0 }),
                                       playback: Binding(get: { playback }, set: { playback = $0 }))
        let window = window(controls.environment(\.accessibilityEnabled, true))
        defer { window.contentView = nil }
        let host = try #require(window.contentView)
        host.refreshHost()
        #expect(whyNotControl("Previous", in: host) != nil)
        #expect(whyNotControl("Next move", in: host) != nil)
        try #require(try pressReplayArrow(NSRightArrowFunctionKey, in: window))
        #expect(step == 2 && playback == nil)
    }

    @MainActor @Test func puzzleHistoryShortcutsStepAndJumpWithinThePlayedLine() throws {
        let rewind = PuzzleRewind()
        let window = window(PuzzleMoveControls(rewind: rewind, count: 3))
        defer { window.contentView = nil }
        let left = NSLeftArrowFunctionKey, right = NSRightArrowFunctionKey

        #expect(try !pressReplayArrow(right, in: window))
        #expect(try !pressReplayArrow(right, in: window, modifiers: .command))
        #expect(try pressReplayArrow(left, in: window))
        #expect(rewind.distance == 1 && rewind.locked)
        #expect(try pressReplayArrow(left, in: window, modifiers: .command))
        #expect(rewind.distance == 3 && rewind.locked)
        #expect(try !pressReplayArrow(left, in: window))
        #expect(try !pressReplayArrow(left, in: window, modifiers: .command))
        #expect(try pressReplayArrow(right, in: window))
        #expect(rewind.distance == 2 && rewind.locked)
        #expect(try pressReplayArrow(right, in: window, modifiers: .command))
        #expect(rewind.distance == 0 && !rewind.locked)

        // During playback even the shortcuts normally available mid-line must be disabled.
        #expect(try pressReplayArrow(left, in: window))
        #expect(try pressReplayArrow(left, in: window))
        rewind.play()
        let playback = try #require(rewind.playback)
        for key in [left, right] {
            #expect(try !pressReplayArrow(key, in: window))
            #expect(try !pressReplayArrow(key, in: window, modifiers: .command))
        }
        #expect(rewind.playback == playback && rewind.locked)
    }

    @Test func solutionAdvancesOnePlyAtATime() throws {
        let root = try Position(fen: "r5k1/5ppp/8/8/8/1q6/4R3/4R1K1 w - - 0 1")
        let line = ["e2e8", "a8e8", "e1e8"]
        #expect(Replay(position: root, line: ["e2e8"], step: 0).label == "Decision")
        #expect(Replay(position: root, line: ["e2e8"], step: 1).label == "Re8+")
        let labels = ["Decision", "1 / 3   ·   Re8+", "2 / 3   ·   Rxe8", "3 / 3   ·   Rxe8#"]
        var board = root
        for index in 0...line.count {
            let frame = Replay(position: root, line: line, step: index)
            #expect(frame.current == index)
            #expect(frame.count == line.count)
            #expect(frame.label == labels[index])
            #expect(frame.position == board)
            #expect(frame.highlight?.uci == (index == 0 ? nil : line[index - 1]))
            if index < line.count {
                let move = try #require(board.legalMoves.first { $0.uci == line[index] })
                board = board.playing(move)
            }
        }
        #expect(Replay(position: root, line: line, step: 8).position == board)
        #expect(Replay(position: root, line: line, step: -1).position == root)
        #expect(Replay(position: root, line: ["e2e8", "a8a8"], step: 1).count == 0)
    }
}
