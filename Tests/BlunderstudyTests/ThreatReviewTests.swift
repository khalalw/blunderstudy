import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor @Suite(.serialized)
struct ThreatReviewTests {
    @Test(arguments: [ColorScheme.light, .dark])
    func practiceAnalysisExplainsOnlyTheSelectedPlayerMove(_ scheme: ColorScheme) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = try Position(fen: "5rk1/6p1/8/4P3/5B2/6Pq/3Q3P/R4R1K b - - 0 1")
        let session = try AnalysisSession(AnalysisBoard(line: LabLine(start: board),
                                                       continuation: ["g7g5", "f4g5"]))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1080, height: 740),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let engine = LocalEngine(preferences: defaults)
        func view(_ access: ThreatAccess) -> some View {
            AnalysisBoardView(session: session, perspective: .black, library: nil,
                              threatAccess: access, backTitle: "Back to practice", onBack: {})
                .environment(engine).defaultAppStorage(defaults)
                .environment(\.accessibilityEnabled, true).environment(\.colorScheme, scheme)
        }
        let host = NSHostingView(rootView: view(.feedback))
        window.contentView = host
        defer { window.contentView = nil }
        func hasIdea() -> Bool { accessiblePracticeText(host).contains("opens the f-file") }
        try await host.waitForUI { whyNotControl("Show threats", in: host) != nil }
        #expect(!hasIdea())
        try #require(try pressReplayArrow(NSLeftArrowFunctionKey, in: window))
        try await host.waitForUI { hasIdea() }
        #expect(accessiblePracticeText(host).contains("Qxf1#"))
        try await snapshot("practice-analysis", of: host, scheme: scheme)
        try #require(try pressReplayArrow(NSLeftArrowFunctionKey, in: window))
        try await host.waitForUI { !hasIdea() }
        try #require(try pressReplayArrow(NSRightArrowFunctionKey, in: window))
        try await host.waitForUI { hasIdea() }
        host.rootView = view(.hidden)
        try await host.waitForUI { !hasIdea() }
    }

    @Test func onlyTheThreeLargestGainsGetArrows() throws {
        let board = try Position(fen: "4k3/7q/1p1p1p2/8/1R1R1R1R/8/8/K7 w - - 0 1")
        let display = ThreatDisplay(position: board, map: ThreatMap(board), selected: nil) { _ in }
        #expect(display.map.threats.count == 4)
        #expect(display.arrows.map(\.gain) == [9, 1, 1])
        #expect(display.arrows.first?.move.uci == "h4h7")
    }

    @Test func practiceAnalysisHidesTheCaptureNoteWhenItAllowsMate() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = try Position(fen: "2r3k1/5ppp/p7/3n4/2P1P3/1P6/5PPP/2N3K1 w - - 0 1")
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1080, height: 740),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil }
        // Both moves take the knight. Only cxd5 opens the c-file for Rxc1#.
        for uci in ["e4d5", "c4d5"] {
            let note = try #require(PracticeLesson.line(from: board, moves: [uci]))
            let session = try AnalysisSession(AnalysisBoard(line: LabLine(start: board), continuation: [uci]))
            let host = NSHostingView(rootView: AnalysisBoardView(session: session, perspective: .white,
                                                                library: nil, threatAccess: .feedback)
                .environment(LocalEngine(preferences: defaults)).defaultAppStorage(defaults)
                .environment(\.accessibilityEnabled, true))
            window.contentView = host
            try await host.waitForUI { whyNotControl("Show threats", in: host) != nil }
            #expect(accessiblePracticeText(host).contains(note) == (uci == "e4d5"))
        }
    }

    @Test func matingCaptureReplacesTheGainButCheckDoesNot() throws {
        let start = try Position(fen: "2r3k1/5ppp/p7/3n4/2P1P3/1P6/5PPP/2N3K1 w - - 0 1")
        let board = start.playing(try #require(start.parse("cxd5")))
        let map = ThreatMap(board, previous: start)
        let display = ThreatDisplay(position: board, map: map, selected: nil) { _ in }
        let mate = try #require(display.arrows.first)
        #expect(mate.move.uci == "c8c1")
        #expect(mate.isNew && mate.mateSAN == "Rxc1#")
        #expect(display.outcome(mate) == "Checkmate")
        #expect(display.label(at: mate.target).contains("checkmate"))
        #expect(display.visibleHypothetical == nil)
        #expect(map.keeping([]).checkmates == [mate.move])

        // Without the h2 pawn, the king can escape the check.
        let escape = try Position(fen: "2r3k1/5ppp/p7/3P4/4P3/1P6/5PP1/2N3K1 b - - 0 1")
        let other = ThreatDisplay(position: escape, map: ThreatMap(escape), selected: nil) { _ in }
        let check = try #require(other.arrows.first)
        #expect(check.move.uci == "c8c1")
        #expect(other.outcome(check) == "+3")
    }

    @Test func oldMateComesBeforeNewThreatsAndLargerGains() throws {
        let start = try Position(fen: "2r3k1/p4ppp/1Q6/1p4p1/R7/7R/5PPP/2N3K1 w - - 0 1")
        let board = start.playing(try #require(start.parse("Rhh4")))
        let map = ThreatMap(board, previous: start)
        let display = ThreatDisplay(position: board, map: map, selected: nil) { _ in }
        #expect(display.arrows.first?.move.uci == "c8c1")
        #expect(display.arrows.first?.isNew == false)
        #expect(map.candidates.contains { $0.move.uci == "g5h4" && $0.isNew })
        #expect(map.capturesToCheck.allSatisfy { board.pieces[$0.move.from].isUppercase })
        #expect(display.visibleHypothetical == .white)
    }

    @Test func quietMateTargetsTheKingWhileTheArrowLandsOnAnEmptySquare() throws {
        let board = try Position(fen: "6k1/5ppp/8/8/8/8/5PPP/R5K1 b - - 0 1")
        let map = ThreatMap(board)
        let display = ThreatDisplay(position: board, map: map, selected: nil) { _ in }
        let mate = try #require(display.arrows.first)
        #expect(mate.move.uci == "a1a8")
        #expect(mate.target == 62)
        #expect(mate.mateSAN == "Ra8#")
        #expect(display.outcome(mate) == "Checkmate")
        #expect(display.visibleHypothetical == .white)
        #expect(map.capturesToCheck.isEmpty)
    }

    @Test func onlyVisibleHypotheticalThreatsGetTheTurnNote() throws {
        for (fen, side) in [
            ("2r3k1/5ppp/p7/3P4/4P3/1P6/5PPP/2N3K1 w - - 0 2", BoardPerspective.black),
            ("2n3k1/5ppp/1p6/4p3/3p4/P7/5PPP/2R3K1 b - - 0 2", .white)
        ] {
            let board = try Position(fen: fen)
            let map = ThreatMap(board)
            let display = ThreatDisplay(position: board, map: map, selected: nil) { _ in }
            let mate = try #require(display.arrows.first)
            #expect(display.outcome(mate) == "Checkmate")
            #expect(display.visibleHypothetical == side)
            let inspecting = ThreatDisplay(position: board, map: map, selected: mate.target) { _ in }
            #expect(inspecting.visibleHypothetical == nil)
        }
    }

    @Test func playAndPausedPracticeHideTheWholeInspector() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = Library()
        library.useTemporaryLibrary()
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 980, height: 680),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defer { window.contentView = nil }
        let engine = LocalEngine(preferences: defaults)
        defaults.set(true, forKey: "showThreats")
        let game = try LocalGame(line: LabLine(start: Position()), side: .white, opponent: .stockfish(skill: 3))
        let sparring = NSHostingView(rootView: LocalGameView(game: game, close: {})
            .environment(library).environment(engine).defaultAppStorage(defaults).environment(\.accessibilityEnabled, true))
        window.contentView = sparring
        #expect(whyNotControl("Show threats", in: sparring) == nil)
        let analyze = try #require(whyNotControl("Analyze from here", in: sparring))
        try #require(analyze.accessibilityPerformPress?() == true)
        await Task.yield()
        try #require(whyNotControl("Back to game", in: sparring) != nil)
        #expect(whyNotControl("Show threats", in: sparring) == nil)

        defaults.set(true, forKey: "play.browserHandoff")
        let online = OnlinePlay(defaults: defaults)
        let session = try AnalysisSession(AnalysisBoard())
        let host = NSHostingView(rootView: AnalysisBoardView(session: session, library: library)
            .environment(library).environment(engine).environment(online)
            .defaultAppStorage(defaults).environment(\.accessibilityEnabled, true))
        window.contentView = host
        #expect(online.locked)
        #expect(whyNotControl("Show threats", in: host) == nil)
        online.confirmPreviousGameEnded()
        await Task.yield()
        try #require(whyNotControl("Show threats", in: host) != nil)
        try await host.waitForUI { whyNotControl("Inspect a piece", in: host) != nil }
        try #require(library.edit { $0.start(items: [.sample(Sample.all[0].id)], minutes: 0) })
        await Task.yield()
        #expect(whyNotControl("Show threats", in: host) == nil)
        #expect(whyNotControl("Inspect a piece", in: host) == nil)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func analyzeInspectsAPinnedDefenderWithoutMovingIt(_ scheme: ColorScheme) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = Library()
        library.useTemporaryLibrary()
        let start = try Position(fen: "k3r3/8/8/3p4/8/2R5/4N3/4K3 b - - 0 1")
        let session = try AnalysisSession(AnalysisBoard(start: start))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1050, height: 732),
                              styleMask: .borderless, backing: .buffered, defer: false)
        defaults.set(BoardTheme.slate.rawValue, forKey: "boardTheme")
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let host = BoardEventHost(rootView: AnalysisBoardView(session: session, library: library)
            .environment(library).environment(LocalEngine(preferences: defaults)).defaultAppStorage(defaults)
            .environment(\.accessibilityEnabled, true).environment(\.colorScheme, scheme))
        window.contentView = host
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }

        func refresh() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            host.layoutSubtreeIfNeeded()
        }
        func press(_ label: String) async throws {
            let control = try #require(whyNotControl(label, in: host), "Missing \(label)")
            try #require(control.accessibilityPerformPress?() == true)
            try await refresh()
        }
        func mouse(_ type: NSEvent.EventType, at label: String) async throws {
            let cell = try #require(whyNotControl(label, in: host))
            let rect = try #require(cell.accessibilityFrame?())
            let point = window.convertPoint(fromScreen: CGPoint(x: rect.midX, y: rect.midY))
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.sendEvent(event)
            try await refresh()
        }
        try await refresh()
        #expect(whyNotControl("Inspect a piece", in: host) == nil)
        try await press("Show threats")
        try await host.waitForUI { text(in: host).contains("Counts trades on that square only. Not checked by Stockfish.") }
        try await mouse(.leftMouseDown, at: "d5, Black Pawn")
        try await mouse(.leftMouseDragged, at: "d4, Empty")
        try await mouse(.leftMouseUp, at: "d4, Empty")
        try #require(session.tree.ply == 1)
        try await host.waitForUI {
            whyNotControl("c3, White Rook, new threat from Pawn d4 if it were their turn", in: host) != nil
        }
        try await snapshot("easy-threat", of: host, scheme: scheme)
        try await mouse(.leftMouseDown, at: "c3, White Rook")
        try await mouse(.leftMouseUp, at: "c3, White Rook")
        try await snapshot("pinned-defender", of: host, scheme: scheme)
        #expect(whyNotControl("e2, White Knight, pinned", in: host) != nil)
        #expect(whyNotControl("d4, Black Pawn, attacker", in: host) != nil)
        #expect(session.tree.ply == 1)
        try await press("Done inspecting")
        let back = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{f702}", charactersIgnoringModifiers: "\u{f702}",
            isARepeat: false, keyCode: 123))
        try #require(window.performKeyEquivalent(with: back))
        try await refresh()
        #expect(session.tree.position == start)
        #expect(whyNotControl("c3, White Rook, new threat from Pawn d4 if it were their turn", in: host) == nil)
        try session.reset(to: Position(), side: .white)
        try await host.waitForUI { text(in: host).contains("No immediate captures win material.") }
        #expect(defaults.bool(forKey: "showThreats"))
        #expect(text(in: host).contains("Counts trades on that square only. Not checked by Stockfish."))
        try await snapshot("no-threats", of: host, scheme: scheme)
        #expect(whyNotControl("e2, White Pawn", in: host) != nil)

        let support = try Position(fen: "6k1/8/r2r1n2/6B1/7Q/8/8/6K1 w - - 0 1")
        try session.reset(to: support, side: .white)
        try await host.waitForUI { whyNotControl("Inspect a piece", in: host) != nil }
        try await mouse(.leftMouseDown, at: "f6, Black Knight")
        try await mouse(.leftMouseUp, at: "f6, Black Knight")
        #expect(whyNotControl("h4, White Queen, attacker behind the bishop on g5", in: host) != nil)
        #expect(whyNotControl("a6, Black Rook, defender behind the rook on d6", in: host) != nil)
        try await snapshot("supporting-pieces", of: host, scheme: scheme)
        try await press("Done inspecting")

        // After Bc4 it is Black's turn, but White threatens Qxf7#.
        session.tree = try AnalysisBoard(line: LabLine(start: Position()), continuation: [
            "e2e4", "e7e5", "d1h5", "b8c6", "f1c4"
        ])
        try await host.waitForUI { text(in: host).contains("Qxf7#") }
        let threats = text(in: host)
        #expect(threats.contains("Qxf7#") && threats.contains("Checkmate"))
        #expect(whyNotControl("e8, Black King, new threat from Queen h5 if it were their turn, checkmate with Qxf7#", in: host) != nil)
        #expect(!threats.contains("No immediate captures win material."))
        try await snapshot("scholars-mate", of: host, scheme: scheme)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil),
          arguments: [ColorScheme.light, .dark])
    func checkingFollowsTheVisiblePosition(_ scheme: ColorScheme) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "showThreats")
        defaults.set(BoardTheme.slate.rawValue, forKey: "boardTheme")
        let engine = LocalEngine(preferences: defaults)
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: path))
        defer { engine.disconnect() }
        let library = Library()
        library.useTemporaryLibrary()
        let trap = try AnalysisBoard(line: LabLine(start: Position()), continuation: [
            "e2e4", "e7e5", "g1f3", "b8c6", "f1b5", "f8c5", "d2d3", "g8f6", "b5c6", "d7c6"
        ])
        let session = AnalysisSession(trap)
        session.paused = true // Only the threat inspector should be searching.
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1050, height: 732),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: AnalysisBoardView(session: session, library: library)
            .environment(library).environment(engine).defaultAppStorage(defaults)
            .environment(\.accessibilityEnabled, true).environment(\.colorScheme, scheme))
        window.contentView = host
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }

        func waitFor(_ value: String, label: String? = nil) async throws {
            let end = ContinuousClock.now.advanced(by: .seconds(30))
            while ContinuousClock.now < end {
                host.layoutSubtreeIfNeeded()
                if text(in: host).contains(value),
                   label.map({ whyNotControl($0, in: host) != nil }) ?? true { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            Issue.record("Missing threat status: \(value)")
            throw LabError.invalid
        }
        func knightThreat() -> Bool {
            let label = whyNotControl("e5, Black Pawn", in: host)?.accessibilityLabel?() ?? ""
            return label.contains("threat from Knight f3")
        }

        // Leave while the search is in flight, keeping the same board identity.
        try await waitFor("Checking…")
        for _ in 0..<200 where !engine.interactiveAnalysisActive {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(engine.interactiveAnalysisActive)
        #expect(!knightThreat())
        session.tree.goBack(to: 0)
        try await waitFor("No immediate captures win material.")
        #expect(!text(in: host).contains("Nxe5 runs into"))
        session.tree = trap
        try await waitFor("Checking…")
        try await waitFor("Nxe5 runs into Qd4")
        #expect(!knightThreat())
        #expect(!text(in: host).contains("Not checked by Stockfish"))
        try await snapshot("nxe5-trap", of: host, scheme: scheme)

        let normal = try Position(fen: "k3r3/8/8/3p4/8/2R5/4N3/4K3 b - - 0 1")
        session.tree = try AnalysisBoard(line: LabLine(start: normal), continuation: ["d5d4"])
        try await waitFor("Checking…")
        #expect(!text(in: host).contains("Nxe5 runs into"))
        let rook = "c3, White Rook, new threat from Pawn d4 if it were their turn"
        #expect(whyNotControl(rook, in: host) == nil)
        try await waitFor("if it were their turn")
        #expect(whyNotControl(rook, in: host) != nil)
        #expect(!text(in: host).contains("Nxe5 runs into"))
        try await snapshot("normal-threat", of: host, scheme: scheme)

        // Reuse the verdicts, but derive "new" from the current predecessor.
        session.tree = try AnalysisBoard(start: session.tree.position)
        try await waitFor("if it were their turn", label: "c3, White Rook, threat from Pawn d4 if it were their turn")
        #expect(whyNotControl(rook, in: host) == nil)

        // The mating move is visible even while Stockfish checks the other side's capture.
        let mixed = try Position(fen: "7k/6pp/8/8/2pR4/1N6/8/K7 w - - 0 1")
        session.tree = try AnalysisBoard(start: mixed)
        try await waitFor("Checking material gains…")
        #expect(text(in: host).contains("Rd8#"))
        #expect(text(in: host).contains("Checkmate"))

        session.tree = trap
        try await waitFor("Nxe5 runs into Qd4")
        #expect(!knightThreat())
        engine.disconnect()
        try await waitFor("Not checked by Stockfish")
        #expect(knightThreat())
    }

    // SwiftUI can expose static text in a native scroll area only through
    // accessibility hit-testing. Probe the inspector just below the toggle.
    private func text(in view: NSView) -> String {
        guard let rect = whyNotControl("Show threats", in: view)?.accessibilityFrame?() else { return "" }
        var labels = [String]()
        for offset in stride(from: 8, through: 210, by: 9) {
            let point = CGPoint(x: rect.minX + 30, y: rect.minY - CGFloat(offset))
            guard let hit = view.accessibilityHitTest(point) as AnyObject?,
                  hit.accessibilityRole?() == .staticText else { continue }
            if let value: String = hit.accessibilityValue?() { labels.append(value) }
            if let label = hit.accessibilityLabel?() { labels.append(label) }
        }
        return labels.joined(separator: " ")
    }

    private func snapshot(_ name: String, of host: NSView, scheme: ColorScheme) async throws {
        guard let dir = ProcessInfo.processInfo.environment["THREAT_SCREENSHOTS"] else { return }
        try await Task.sleep(for: .milliseconds(350))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: URL(filePath: dir).appending(path: "\(name)-\(scheme == .dark ? "dark" : "light").png"))
    }
}
