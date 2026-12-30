import AppKit
import SwiftUI
import Testing
import TrainerCore
@testable import Blunderstudy

struct ReplayControlsTests {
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
    }

    @MainActor private func window(_ view: some View) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 680),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        return window
    }

    // Dispatch through SwiftUI's shortcut registration without showing a window.
    @MainActor private func press(_ key: Int, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
        window.contentView?.refreshHost()
        let character = String(try #require(Unicode.Scalar(key)))
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers.union([.function, .numericPad]),
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: character, charactersIgnoringModifiers: character,
            isARepeat: false, keyCode: key == NSLeftArrowFunctionKey ? 123 : 124))
        return window.performKeyEquivalent(with: event)
    }

    @MainActor @Test func todayKeyboardReplayReachesBothEnds() throws {
        let pgn = Data("[Result \"0-1\"]\n\n1.f3 e5 2.g4 Qh4# 0-1".utf8)
        let game = try #require(PGN.parse(pgn).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .now)
        let library = Library()
        library.useTemporaryLibrary()
        let window = window(RecentBoard(item: item, library: library))
        defer { window.contentView = nil }

        #expect(try !press(NSLeftArrowFunctionKey, in: window))
        for key in [NSRightArrowFunctionKey, NSLeftArrowFunctionKey, NSRightArrowFunctionKey] {
            for _ in game.moves { #expect(try press(key, in: window)) }
            #expect(try !press(key, in: window))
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
        defer { window.contentView = nil }
        window.setContentSize(NSSize(width: 1140, height: 760))
        let host = try #require(window.contentView)
        func surface(_ view: NSView) -> ReplayLayer.Surface? {
            if let overlay = view as? ReplayLayer.Surface { return overlay }
            return view.subviews.lazy.compactMap(surface).first
        }

        // Check the submitted animations directly so the test needs no frame-rate threshold.
        try #require(try press(NSRightArrowFunctionKey, in: window))
        host.refreshHost()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            #expect(surface(host) == nil)
            return
        }
        let forward = try #require(surface(host))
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
        #expect(surface(host) === forward)
        #expect(forward.layer?.sublayers?.last === layers[1])
        #expect(layers[1].animation(forKey: "position") === slide)

        try #require(try press(NSLeftArrowFunctionKey, in: window))
        host.refreshHost()
        let reverse = try #require(surface(host))
        #expect(reverse !== forward)
        #expect(reverse.layer?.sublayers?.first?.opacity == 1)
        #expect(reverse.layer?.sublayers?.last?.position == origin)
        try await host.waitForUI { surface(host) == nil }
        #expect(whyNotControl("e4, White Pawn", in: host) != nil)
        #expect(whyNotControl("d5, Black Pawn", in: host) != nil)
    }

    @MainActor @Test func puzzleHistoryShortcutsStepAndJumpWithinThePlayedLine() throws {
        let rewind = PuzzleRewind()
        let window = window(PuzzleMoveControls(rewind: rewind, count: 3))
        defer { window.contentView = nil }
        let left = NSLeftArrowFunctionKey, right = NSRightArrowFunctionKey

        #expect(try !press(right, in: window))
        #expect(try !press(right, in: window, modifiers: .command))
        #expect(try press(left, in: window))
        #expect(rewind.distance == 1 && rewind.locked)
        #expect(try press(left, in: window, modifiers: .command))
        #expect(rewind.distance == 3 && rewind.locked)
        #expect(try !press(left, in: window))
        #expect(try !press(left, in: window, modifiers: .command))
        #expect(try press(right, in: window))
        #expect(rewind.distance == 2 && rewind.locked)
        #expect(try press(right, in: window, modifiers: .command))
        #expect(rewind.distance == 0 && !rewind.locked)

        // During playback even the shortcuts normally available mid-line must be disabled.
        #expect(try press(left, in: window))
        #expect(try press(left, in: window))
        rewind.play()
        let playback = try #require(rewind.playback)
        for key in [left, right] {
            #expect(try !press(key, in: window))
            #expect(try !press(key, in: window, modifiers: .command))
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
