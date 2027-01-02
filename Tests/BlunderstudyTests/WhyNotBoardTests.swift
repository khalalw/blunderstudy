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
            .whyNot($selection, physical: turn, threatAccess: .feedback)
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

    private func surface(in view: NSView) -> BoardAnnotationLayer.Surface? {
        if let layer = view as? BoardAnnotationLayer.Surface, layer.acceptsEvents { return layer }
        return view.subviews.lazy.compactMap { self.surface(in: $0) }.first
    }

    @Test(arguments: [ReplaySpeed.slow, .off])
    func threatArrowsAndTargetsWaitForTheSameMove(speed: ReplaySpeed) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(speed.rawValue, forKey: "replaySpeed")
        let start = try Position(fen: "k3r3/8/8/3p4/8/2R5/4N3/4K3 b - - 0 1")
        let move = try #require(start.parse("d4"))
        let end = start.playing(move)
        let display = ThreatDisplay(position: end, map: ThreatMap(end, previous: start), selected: nil) { _ in }
        try #require(!display.arrows.isEmpty)
        func board(_ ply: Int) -> some View {
            // Supply the map alongside the new frame, without waiting for a search.
            ChessBoard(position: ply == 0 ? start : end, side: .black, highlight: ply == 0 ? nil : move, replayPly: ply)
                .environment(\.threatDisplay, ply == 0 ? nil : display).defaultAppStorage(defaults)
        }
        let host = NSHostingView(rootView: board(0))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 520, height: 520),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.refreshHost()
        let layer = try #require(surface(in: host))
        host.rootView = board(1)
        host.refreshHost()
        if speed != .off && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            #expect(layer.targets.isEmpty && layer.visibleArrows == nil)
        }
        try await host.waitForUI { !layer.targets.isEmpty || layer.visibleArrows != nil }
        #expect(layer.targets == display.map.threats)
        #expect(layer.visibleArrows == .threats(display.arrows))
        host.rootView = board(0)
        host.refreshHost()
        #expect(layer.targets.isEmpty && layer.visibleArrows == nil)
    }

    @Test func manualAndMissedPuzzleArrowsTakePriorityOverThreats() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let position = try Position(fen: Sample.all[2].fen)
        let display = ThreatDisplay(position: position, map: ThreatMap(position), selected: nil) { _ in }
        try #require(!display.arrows.isEmpty)
        func board(threats: Bool, lesson: [Move] = []) -> some View {
            ChessBoard(position: position, side: .white, lessonMoves: lesson)
                .environment(\.threatDisplay, threats ? display : nil).defaultAppStorage(defaults)
        }
        let host = BoardEventHost(rootView: board(threats: false))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 520, height: 520),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let layer = try #require(surface(in: host))
        func send(_ type: NSEvent.EventType, x: CGFloat) throws {
            let point = layer.convert(NSPoint(x: x, y: 150), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: .shift,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.sendEvent(event)
        }
        func draw() throws {
            try send(.rightMouseDown, x: 30)
            try send(.rightMouseDragged, x: 210)
            try send(.rightMouseUp, x: 210)
        }
        try draw()
        let marks = layer.annotations.marks
        try #require(marks.map(\.ink) == [.blue])
        for enabled in [true, false, true] {
            host.rootView = board(threats: enabled)
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            try #require(surface(in: host) === layer)
            #expect(layer.annotations.marks == marks)
            #expect(layer.visibleArrows == nil)
            #expect(layer.targets == (enabled ? display.map.threats : []))
        }
        try draw() // repeat to erase
        #expect(layer.annotations.marks.isEmpty)
        #expect(layer.visibleArrows == .threats(display.arrows))
        try send(.rightMouseDown, x: 30)
        try send(.rightMouseUp, x: 30)
        #expect(layer.visibleArrows == .threats(display.arrows))
        try draw()
        #expect(layer.visibleArrows == nil)
        try send(.leftMouseDown, x: 30)
        try send(.leftMouseUp, x: 30)
        #expect(layer.annotations.marks.isEmpty)
        #expect(layer.visibleArrows == .threats(display.arrows))
        let fork = try #require(position.replay(["d5e7", "g8h8", "e7c8"]))
        let lesson = [fork[0].move, fork[2].move]
        host.rootView = board(threats: true, lesson: lesson)
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        #expect(layer.visibleArrows == .lesson(lesson, .defaultArrow))
        #expect(layer.targets == display.map.threats)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func comparisonRepliesSurviveThreatsAndQuietPositions() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = LocalEngine(preferences: defaults)
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: path))
        defer { engine.disconnect() }
        // Both pawns can take the knight. Only cxd5 opens the c-file for Rxc1#.
        let root = try Position(fen: "2r3k1/5ppp/p7/3n4/2P1P3/1P6/5PPP/2N3K1 w - - 0 1")
        let line = try LabLine(start: root)
        let question = try #require(WhyNotQuestion.after(line: line, solution: ["e4d5"], ply: 0, revealed: true))
        let host = NSHostingView(rootView: Feedback(question: question).environment(engine)
            .defaultAppStorage(defaults).environment(\.accessibilityEnabled, true).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1100, height: 760),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        func waitFor(_ label: String) async throws -> AnyObject {
            let end = ContinuousClock.now + .seconds(60)
            while whyNotControl(label, in: host) == nil && ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(50))
            }
            return try #require(whyNotControl(label, in: host), "Missing \(label)")
        }
        func press(_ label: String) async throws {
            let control = try await waitFor(label)
            try #require(control.accessibilityPerformPress?() == true)
            await Task.yield()
        }
        try await press("Try another move")
        try await press("Try cxd5")
        _ = try await waitFor("Compare exd5")
        let layer = try #require(surface(in: host))
        let exposed = try line.continuing(["c4d5"]).board
        let reply = try #require(exposed.parse("c8c1"))
        #expect(layer.visibleArrows == .lesson([reply], .rose))
        try await press("Show threats")
        _ = try await waitFor("g1, White King, new threat from Rook c8, checkmate with Rxc1#")
        #expect(layer.visibleArrows == .lesson([reply], .rose))
        try await checkExplanationOrder("cxd5 allows Rxc1#.", in: host)
        if let directory = ProcessInfo.processInfo.environment["THREAT_SCREENSHOTS"] {
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: URL(filePath: directory).appending(path: "why-not-threats.png"))
        }
        try await press("Compare exd5")
        _ = try await waitFor("c4, White Pawn")
        let quiet = try line.continuing(["e4d5"]).board
        #expect(ThreatMap(quiet).threats.isEmpty)
        _ = try await waitFor("Inspect a piece")
        guard case let .lesson(moves, .seafoam) = layer.visibleArrows else {
            Issue.record("Missing solution arrow on the quiet line")
            return
        }
        #expect(moves.count == 1 && quiet.legalMoves.contains(moves[0]))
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
        for (label, square) in [("Try another move", "e2, White Pawn"), ("2. Nf3", "e5, Black Pawn"),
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
        try await press("Try another move")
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
