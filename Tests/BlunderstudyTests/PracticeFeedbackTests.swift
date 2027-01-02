import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor
struct PracticeFeedbackTests {
    private func scrollViews(_ view: NSView) -> [NSScrollView] {
        [view as? NSScrollView].compactMap { $0 } + view.subviews.flatMap { scrollViews($0) }
    }

    @Test(arguments: [CGSize(width: 860, height: 545), CGSize(width: 1280, height: 860)])
    func longExplanationScrollsIndependently(size: CGSize) async throws {
        _ = NSApplication.shared
        let text = String(repeating: "After g4, Qh4# is checkmate. ", count: 40)
        let host = NSHostingView(rootView: TrainingLayout(inspectorWidth: TrainingInspector.practice,
                                                          practice: true, feedback: true) {
            ChessBoard(position: Position(), side: .white)
        } inspector: {
            VStack(alignment: .leading, spacing: PracticeResult.spacing) {
                PracticeResult(title: "Best move", san: "e4")
                Text(text).practiceExplanation()
                PracticeComparison(move: "e4", played: "g4", showingBest: true, compare: {}, yourLine: {})
                PracticeMore { Button("Action") {} }
            }
        } footer: {
            FeedbackActions { PracticeActions(retry: nil, nextTitle: "Done", next: {}) }
        }.environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -3900, y: -3900), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await host.waitForUI { host.hasMoreMenu }
        func frame(_ label: String) throws -> NSRect {
            try #require(whyNotControl(label, in: host)?.accessibilityFrame?(), "Missing \(label)")
        }
        let scrolls = scrollViews(host)
        let movable = scrolls.filter { ($0.documentView?.frame.height ?? 0) > $0.contentSize.height + 1 }
        let area = try #require(movable.first)
        #expect(movable.count == 1)
        let viewport = window.convertToScreen(area.convert(area.bounds, to: nil))
        let labels = ["Best move", "Compare e4", "Done"]
        let before = try labels.map { try frame($0) }
        let boardTop = try frame("a8").maxY
        #expect(abs(before[0].maxY - boardTop) < 7)
        #expect(viewport.maxY < before[0].minY)
        #expect(viewport.minY > before[1].maxY)
        #expect(before[2].minY > window.frame.minY)
        let document = try #require(area.documentView)
        document.scroll(NSPoint(x: 0, y: document.bounds.height - area.contentSize.height))
        try await host.waitForUI { area.documentVisibleRect.maxY >= document.bounds.maxY - 1 }
        #expect(try labels.map { try frame($0) } == before)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func localStockfishFindsReplyForAnUncachedMiss() async throws {
        let executable = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        let engine = LocalEngine()
        try await engine.connect(URL(fileURLWithPath: executable))
        defer { engine.disconnect() }
        let root = try LabLine(start: Position(fen: "6k1/5ppp/8/8/8/8/5PPP/r2R2K1 w - - 0 1"))
        let miss = try #require(PracticeMiss(root: root, prefix: [], move: "d1c1", expected: "d1a1", assessment: nil))
        #expect(miss.saved == nil)
        let comparison = try await engine.whyNot(miss.line, move: miss.move, best: miss.expected)
        let response = try #require(miss.response(to: comparison))
        #expect(miss.localResponse == response)
        #expect(response.arrow?.uci == "a1c1")
        #expect(response.message == "Black can checkmate with Rxc1#.")
    }

    @Test func publishedReplyStopsAfterLocalEvidence() throws {
        let root = try LabLine(start: Position())
        #expect(PracticeMiss(root: root, prefix: [], move: "a2a3", expected: "e2e4",
                             assessment: nil, published: true) == nil)
        let mate = try #require(PracticeMiss(root: root, prefix: ["f2f3", "e7e5"], move: "g2g4", expected: "e2e4",
                                             assessment: nil, published: true))
        #expect(mate.localResponse?.arrow?.uci == "d8h4")
        let personal = try #require(PracticeMiss(root: root, prefix: [], move: "a2a3", expected: "e2e4", assessment: nil))
        #expect(personal.localResponse == nil)
    }

    @Test func onlyLegalReplyNeedsNoEngineOrEvaluation() throws {
        let root = try LabLine(start: Position(fen: "r5k1/5ppp/8/8/8/1q6/4R3/4R1K1 w - - 0 1"))
        for published in [true, false] {
            let miss = try #require(PracticeMiss(root: root, prefix: [], move: "e2e8", expected: "e2a2",
                                                 assessment: nil, published: published))
            #expect(miss.localResponse?.arrow?.uci == "a8e8")
            #expect(miss.localResponse?.message == "The only legal reply is Rxe8.")
        }
    }

    @Test func laterMissUsesOnlyTheSubmittedBranch() throws {
        let root = try LabLine(start: Position())
        let prefix = ["f2f3", "e7e5"]
        func miss(_ line: [String], stable: Bool = true, grade: Assessment.Grade? = .miss) throws -> PracticeMiss {
            let saved = Assessment(best: "f2f3", bestLine: prefix + ["e2e4"], playedLine: line,
                                   verdict: "", detail: "", stable: stable, grade: grade)
            return try #require(PracticeMiss(root: root, prefix: prefix, move: "g2g4", expected: "e2e4", assessment: saved))
        }
        let moves = prefix + ["g2g4", "d8h4"]
        let actual = try miss(moves)
        #expect(try miss([]).localResponse == actual.saved)
        #expect(actual.line.moves.map(\.uci) == prefix)
        #expect(actual.saved?.arrow?.uci == "d8h4")
        #expect(actual.saved?.message == "Black can checkmate with Qh4#.")
        #expect(try miss(moves, stable: false, grade: nil).saved == nil)
        #expect(try miss(moves, grade: .sound).saved?.arrow == nil)
        #expect(try miss(["g2g4", "d8h4"]).saved == nil)
        #expect(try miss(prefix + ["e2e4", "d8h4"]).saved == nil)
        #expect(try miss(prefix + ["g2g4", "a7a4"]).saved == nil)
        #expect(try miss(prefix + ["g2g4", "b8c6"]).saved == nil)
        #expect(PracticeMiss(root: root, prefix: ["a1a7", "e7e5"], move: "g2g4",
                             expected: "e2e4", assessment: nil) == nil)
    }

    @Test func savedAlternativeCanExplainADifferentMissOffline() throws {
        let root = try LabLine(start: Position(fen: "2r3k1/5ppp/p7/3n4/2P1P3/1P6/5PPP/2N3K1 w - - 0 1"))
        func check(_ line: [String]) -> Assessment {
            Assessment(best: "e4d5", bestLine: ["e4d5"], playedLine: line,
                       verdict: "Miss", detail: "", stable: true, grade: .miss)
        }
        let miss = try #require(PracticeMiss(root: root, prefix: [], move: "c4d5", expected: "e4d5",
                                             assessment: check(["c4c5"]), alternative: check(["c4d5", "c8c1"])))
        #expect(miss.saved?.arrow?.uci == "c8c1")
        #expect(miss.saved?.message == "Black can checkmate with Rxc1#.")
    }

    @Test func keepsBlackAtBottomAndDistinguishesPromotions() throws {
        let line = try LabLine(start: Position(fen: "6k1/1P5p/8/8/8/8/1p5P/6K1 b - - 0 1"))
        let miss = try #require(PracticeMiss(root: line, prefix: [], move: "b2b1n", expected: "b2b1q", assessment: nil))
        #expect(miss.line.board.turn == .black && miss.after.turn == .white)
        #expect(miss.after.pieces[1] == "n")
    }

    @Test(arguments: BoardPerspective.allCases, [ResultBadge.correct, .miss, .crown, .checkmate])
    func onlyTheTopRightBadgeShrinks(side: BoardPerspective, badge: ResultBadge) {
        let topRight = side == .white ? 63 : 0 // h8 or a1
        let practice = badge == .correct || badge == .miss
        let (normal, corner): (CGFloat, CGFloat) = practice ? (0.35, 0.28) : (0.49, 0.39)
        for square in 0..<64 {
            let diameter = badge.boardDiameter(square: square, side: side, size: 100)
            #expect(diameter == 100 * (square == topRight ? corner : normal))
            let center = badgeCenter(square: square, side: side, size: 100, diameter: diameter)
            let bounds = (diameter / 2)...(800 - diameter / 2)
            #expect(bounds.contains(center.x) && bounds.contains(center.y))
        }
    }

    @Test(arguments: BoardPerspective.allCases)
    func moveBadgesKeepTheirCornerOffsetWithinTheBoardPadding(side: BoardPerspective) {
        let size: CGFloat = 100
        let diameter: CGFloat = 35
        func center(_ cell: Int, padding: CGFloat = 20) -> CGPoint {
            badgeCenter(square: side.square(at: cell), side: side, size: size, diameter: diameter, padding: padding)
        }

        let right = center(47) // h3 for White, a6 for Black
        #expect(right.x == center(46).x + size)
        #expect(right.x + diameter / 2 > 8 * size)
        let corner = center(7)
        #expect(corner.x == right.x)
        #expect(corner.y + size == center(15).y)
        #expect(corner.y < diameter / 2)

        let tight = center(7, padding: 4)
        #expect(tight.x + diameter / 2 == 8 * size + 4)
        #expect(tight.y - diameter / 2 == -4)
    }

    private struct Session: View {
        let library: Library

        var body: some View {
            if let active = library.practice.active {
                SessionView(library: library, session: active, close: {})
            }
        }
    }

    private func startDecisions(_ plies: [Int], in item: LibraryGame, library: Library) throws {
        library.confirmImport([item])
        var job = GameAnalysis(item)
        for ply in plies {
            let played = [item.game.moves[ply].uci]
            let result = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: played,
                                    verdict: "Miss", detail: "", stable: true, grade: .miss,
                                    witness: .init(discovery: "e2e4", best: ["e2e4"], played: played))
            try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: ply, in: item)
        }
        library.checkpoint([job])
        try #require(library.beginDecisions(plies.map { .game(item.id, $0) }, minutes: 5))
    }

    @Test func finalCheckStaysOnTheAcceptedMoveUntilAdvance() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 0)
        let next = Exercise.game(item.id, 2)
        try startDecisions([0, 2], in: item, library: library)
        library.displayExercise(exercise, rate: 0)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Include the optional input row beneath the short lesson and replay controls.
        let board = TrainingBoard(defaults: defaults, delay: .zero, connect: { _ in })
        let host = NSHostingView(rootView: Session(library: library)
            .environment(\.trainingBoard, board).environment(\.chessnutEnabled, true)
            .environment(library).environment(LocalEngine()).environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1990, height: 1209),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await host.waitForUI { accessiblePracticeText(host).contains("Hint") }
        let move = try #require(game.positions[0].parse("e4"))
        let line = [move.uci, "d7d5", "e4d5"]
        let sound = Assessment(best: move.uci, bestLine: line, playedLine: line,
                               verdict: "Best move", detail: "The pawn also opens the path for the bishop and queen.",
                               stable: true, grade: .sound)
        try #require(library.edit {
            $0.submit(move, library: [item])
            if let id = $0.answer?.id { $0.record(sound, for: id, library: [item]) }
        })
        let label = "e4, White Pawn, Correct move"
        try await host.waitForUI { whyNotControl(label, in: host) != nil }
        try await Task.sleep(for: .seconds(1))
        try await host.waitForUI { accessiblePracticeText(host).contains("exd5 takes the pawn") }
        let heading = try #require(whyNotControl("Best move", in: host)?.accessibilityFrame?())
        let boardTop = try #require(whyNotControl("a8", in: host)?.accessibilityFrame?()).maxY
        #expect(abs(heading.maxY - boardTop) < 7)
        #expect(whyNotControl(label, in: host) != nil)
        #expect(whyNotControl("Try again", in: host) == nil)
        #expect(try await !host.moreMenuTitles().contains("Try again"))
        for (control, square) in [("Previous", "e2, White Pawn"), ("Next move", label),
                                  ("Your game", "f3, White Pawn"), ("Next move", "e5, Black Pawn")] {
            try await host.waitForUI { whyNotControl(control, in: host) != nil }
            let button = try #require(whyNotControl(control, in: host), "Missing \(control)")
            try #require(button.accessibilityPerformPress?() == true)
            await Task.yield()
            try await host.waitForUI { whyNotControl(square, in: host) != nil }
        }
        #expect(whyNotControl("f3, White Pawn, Correct move", in: host) == nil)
        try await host.chooseMore("Position details")
        #expect(whyNotControl("In the game   f3", in: host) == nil)
        try #require(whyNotControl("Compare e4", in: host)?.accessibilityPerformPress?() == true)
        try await host.waitForUI { whyNotControl("e4, White Pawn", in: host) != nil }
        // Resuming practice creates a fresh session view with the same saved answer.
        let resumed = NSHostingView(rootView: host.rootView)
        window.contentView = resumed
        try await resumed.waitForUI { whyNotControl(label, in: resumed) != nil }
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "n", charactersIgnoringModifiers: "n", isARepeat: false, keyCode: 45))
        try #require(window.performKeyEquivalent(with: key))
        try await resumed.waitForUI { library.practice.active?.current == next }
        #expect(!accessiblePracticeText(resumed).contains("Correct move"))
    }

    @Test func quickRetryKeepsTheScoreAndRevealsOnlyTheReplyOnRequest() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 2)
        try startDecisions([2], in: item, library: library)
        library.displayExercise(exercise, rate: 0)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(ReplaySpeed.slow.rawValue, forKey: "replaySpeed")
        // Give the reply inspector room above the covered retry scroll area on macOS 15.
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1380, height: 980),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: Session(library: library).defaultAppStorage(defaults)
            .environment(library).environment(LocalEngine()).environment(\.accessibilityEnabled, true))
        window.contentView = host
        defer { window.contentView = nil }
        func press(_ title: String) async throws {
            try await host.waitForUI { whyNotControl(title, in: host) != nil }
            let button = try #require(whyNotControl(title, in: host))
            try #require(button.accessibilityPerformPress?() == true)
            await Task.yield()
        }
        func board(in view: NSView) -> BoardAnnotationLayer.Surface? {
            if let surface = view as? BoardAnnotationLayer.Surface { return surface }
            return view.subviews.lazy.compactMap { board(in: $0) }.first
        }
        func promptTop() throws -> CGFloat {
            let scroll = try #require(scrollViews(host).first)
            return scroll.documentVisibleRect.minY
        }
        try await host.waitForUI { accessiblePracticeText(host).contains("Hint") }
        let initialTop = try promptTop()
        let miss = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4", "d8h4"],
                              verdict: "Miss", detail: "", stable: true, grade: .miss)
        try #require(library.edit {
            $0.submit(game.moves[2], library: [item])
            if let id = $0.answer?.id { $0.record(miss, for: id, library: [item]) }
        })
        host.refreshHost()
        try host.expectSlide(speed: .slow)
        let id = try #require(library.practice.answer?.id)
        let due = try #require(library.practice.dueDate(exercise))
        try await host.waitForUI { whyNotControl("g4, White Pawn, Miss", in: host) != nil }
        let submittedBoard = try #require(board(in: host))
        #expect(abs(try promptTop() - initialTop) < 1)
        let firstMiss = accessiblePracticeText(host)
        #expect(firstMiss.contains("White to move") && firstMiss.contains("Hint"))
        #expect(!firstMiss.contains("Qh4") && !firstMiss.contains("Try again"))
        #expect(whyNotControl("Show solution", in: host) == nil)
        // The board needs both frames to animate the pawn back from g4.
        try await host.waitForUI { whyNotControl("g2, White Pawn", in: host) != nil }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            #expect(board(in: host) === submittedBoard)
        }
        try await press("Show reply")
        try await host.waitForUI { accessiblePracticeText(host).contains("Qh4#") }
        let text = accessiblePracticeText(host).replacingOccurrences(of: "e4, Empty", with: "")
        #expect(!text.contains("e4"))
        try await press("Back to retry")
        try await host.waitForUI { whyNotControl("Show reply", in: host) != nil }
        #expect(!accessiblePracticeText(host).contains("Qh4"))
        try #require(library.edit { $0.playRetry(game.moves[2], attempt: id, expectedPly: 0, library: [item]) })
        try await host.waitForUI { whyNotControl("g4, White Pawn, Miss", in: host) != nil }
        #expect(whyNotControl("Show reply", in: host) != nil)
        #expect(whyNotControl("Try again", in: host) == nil)
        try await host.waitForUI { library.practice.active?.retry?.outcome == nil }
        try await host.waitForUI { whyNotControl("Show reply", in: host) != nil }
        let correction = try #require(game.positions[2].parse("e4"))
        try #require(library.edit { $0.playRetry(correction, attempt: id, expectedPly: 0, library: [item]) })
        try await host.waitForUI { whyNotControl("e4, White Pawn, Correct move", in: host) != nil }
        try await Task.sleep(for: .seconds(1))
        #expect(whyNotControl("e4, White Pawn, Correct move", in: host) != nil)
        #expect(library.practice.active?.retry?.outcome == .matched)
        #expect(whyNotControl("Try again", in: host) == nil)
        #expect(try await !host.moreMenuTitles().contains("Try again"))
        try await press("Your game")
        try await host.waitForUI { whyNotControl("g4, White Pawn", in: host) != nil }
        #expect(whyNotControl("g4, White Pawn, Correct move", in: host) == nil)
        try #require(try pressReplayArrow(NSRightArrowFunctionKey, in: window))
        try await host.waitForUI { whyNotControl("h4, Black Queen", in: host) != nil }
        try await press("Compare e4")
        try await host.waitForUI { whyNotControl("e4, White Pawn", in: host) != nil }
        #expect(library.practice.attempts.count == 1 && library.practice.answer?.id == id)
        #expect(library.practice.answer?.score == .miss)
        #expect(library.practice.dueDate(exercise) == due)
    }

    @Test(arguments: [false, true])
    func revealShortcutFollowsTheRetryControlsWhenCheckingIsBlocked(ending: Bool) async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let exercise = Exercise.sample(ending ? "sample-11" : "sample-03")
        let decision = try #require(Decision(exercise, library: []))
        let move = try #require(decision.position.parse(ending ? "c7c8q" : "d5b4"))
        try #require(library.edit {
            $0.start(items: [exercise], minutes: 0)
            $0.requestHint(for: exercise, expectedPly: 0, library: [], analyses: [:])
        })
        let id = try #require(library.practice.answer?.id)
        try #require(library.edit { $0.playRetry(move, attempt: id, expectedPly: 0, library: []) })
        let request = try #require(library.practice.active?.retry?.run.requestID)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1100, height: 800),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: Session(library: library)
            .environment(library).environment(LocalEngine()).environment(\.accessibilityEnabled, true))
        window.contentView = host
        defer { window.contentView = nil }
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
        if ending {
            // Before yielding to the table probe, the check is still active.
            #expect(accessiblePracticeText(host).contains("Checking your move"))
            #expect(!window.performKeyEquivalent(with: key))
            // Installed tables can resolve this move without an error.
            if await EndgameTables.shared.hasSelection { return }
        }
        try await host.waitForUI { whyNotControl("Show solution", in: host) != nil }
        #expect(whyNotControl(ending ? "Retry check" : "Connect Stockfish", in: host) != nil)
        #expect(whyNotControl("Show threats", in: host) == nil)
        try #require(window.performKeyEquivalent(with: key))
        try await host.waitForUI { accessiblePracticeText(host).contains("Solution") }
        #expect(library.practice.active?.retry?.run.requestID == request)
        #expect(library.practice.answer?.id == id && library.practice.answer?.score == .miss)
    }

    @Test func coveringTheBoardForSettingsResumesTakebackOnlyOnce() async throws {
        _ = NSApplication.shared
        let root = Position()
        let move = try #require(root.parse("e4"))
        let flash = PracticeFlash(mark: .miss)
        var retries = 0
        func board(covered: Bool) -> some View {
            ChessBoard(position: root.playing(move), side: .white, highlight: move)
                .practiceFlash(flash) { retries += 1 }
                .workspaceCovered(covered)
                .environment(\.accessibilityEnabled, true)
        }
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 480, height: 480),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: board(covered: false))
        window.contentView = host
        defer { window.contentView = nil }
        try await host.waitForUI { whyNotControl("e4, White Pawn, Miss", in: host) != nil }
        host.rootView = board(covered: true)
        host.refreshHost()
        try await Task.sleep(for: .milliseconds(1100))
        #expect(retries == 0)
        host.rootView = board(covered: false)
        try await host.waitForUI { retries == 1 }
        host.rootView = board(covered: true)
        host.refreshHost()
        await Task.yield()
        host.rootView = board(covered: false)
        host.refreshHost()
        try await Task.sleep(for: .milliseconds(1100))
        #expect(retries == 1)
    }

    @Test func disappearingBoardCancelsAutomaticTakeback() async throws {
        _ = NSApplication.shared
        var fired = false
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 480, height: 480),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let root = Position()
        let move = try #require(root.parse("e4"))
        let host = NSHostingView(rootView: ChessBoard(position: root.playing(move), side: .white, highlight: move)
            .practiceFlash(PracticeFlash(mark: .miss)) { fired = true }.environment(\.accessibilityEnabled, true))
        window.contentView = host
        defer { window.contentView = nil }
        try await host.waitForUI { whyNotControl("e4, White Pawn, Miss", in: host) != nil }
        window.contentView = nil
        try await Task.sleep(for: .milliseconds(1100))
        #expect(!fired)
    }
}
