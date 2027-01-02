import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct GameWorkspaceTests {
    private let pgn = """
    [White "Alpha"]
    [Black "Beta"]
    [WhiteElo "1786"]
    [BlackElo "1817"]
    [Opening "Fool's Mate"]
    [TimeControl "600+0"]
    [Result "0-1"]

    1.f3 {[%clk 0:09:55]} e5 {[%clk 0:09:51]} 2.g4 {[%clk 0:09:47]} Qh4# {[%clk 0:09:45]} 0-1
    """

    private func mounted(_ view: some View, library: Library, storage: UserDefaults? = nil, engine: LocalEngine? = nil,
                         run: (NSWindow) async throws -> Void) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(storage ?? UserDefaults(suiteName: suite))
        defer { if storage == nil { defaults.removePersistentDomain(forName: suite) } }
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1140, height: 760),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = BoardEventHost(rootView: view.defaultAppStorage(defaults)
            .environment(\.accessibilityEnabled, true)
            .environment(engine ?? LocalEngine(preferences: defaults)).environment(library))
        defer { window.contentView = nil }
        window.contentView?.layoutSubtreeIfNeeded()
        try await run(window)
    }

    private func key(_ window: NSWindow, _ text: String, code: UInt16) async throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: false, keyCode: code))
        let handled = window.performKeyEquivalent(with: event)
        await refresh(window)
        return handled
    }

    private func controls(_ window: NSWindow) -> [String: AnyObject] {
        guard let host = window.contentView else { return [:] }
        var result: [String: AnyObject] = [:]
        func collect(_ element: AnyObject) {
            guard let role = element.accessibilityRole?() else { return }
            if role == .button || role == .checkBox || role == .unknown,
               let label = element.accessibilityLabel?() {
                result[label] = element
            }
        }
        for child in host.accessibilityChildren() ?? [] { collect(child as AnyObject) }
        // SwiftUI can omit lazy rows from the root's accessibility children.
        // Hit-test down the middle of the visible game buttons, clear of the menus.
        for y in stride(from: CGFloat(10), to: host.bounds.height, by: 20) {
            let point = window.convertPoint(toScreen: host.convert(CGPoint(x: host.bounds.midX, y: y), to: nil))
            if let hit = host.accessibilityHitTest(point) { collect(hit as AnyObject) }
        }
        return result
    }

    // Include static text and the inspectors inside native scroll areas.
    private func labels(_ view: NSView) -> [String] {
        let text = (view.accessibilityChildren() ?? []).compactMap { child -> String? in
            let element = child as AnyObject
            // A styled native menu exposes its title as attributed text on macOS 26.
            if element.accessibilityRole?() == .menuButton, let menu = child as? NSObject,
               menu.responds(to: NSSelectorFromString("accessibilityTitle")),
               let title = menu.value(forKey: "accessibilityTitle") {
                return (title as? NSAttributedString)?.string ?? title as? String
            }
            if element.accessibilityRole?() == .staticText { return element.accessibilityValue?() }
            return element.accessibilityLabel?()
        }
        return text + view.subviews.flatMap { labels($0) }
    }

    private func press(_ window: NSWindow, _ label: String) async throws {
        let host = try #require(window.contentView)
        let element = try #require(controls(window)[label] ?? whyNotControl(label, in: host), "Missing \(label)")
        try #require(element.accessibilityPerformPress?() == true)
        await refresh(window)
    }

    private func play(_ from: String, to: String, in window: NSWindow) async throws {
        let host = try #require(window.contentView)
        for square in [from, to] {
            let cell = try #require(whyNotControl(square, in: host))
            let actions = try #require(cell.accessibilityCustomActions?())
            let select = try #require(actions.first { $0.name == "Select \(square)" })
            try #require(select.handler?() == true)
            await refresh(window)
        }
    }

    private func refresh(_ window: NSWindow) async {
        window.contentView?.layoutSubtreeIfNeeded()
        await Task.yield()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func input<T: NSControl>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let control = view as? T, (control as? NSTextField)?.isEditable != false { return control }
        for child in view.subviews {
            if let control = input(type, in: child) { return control }
        }
        return nil
    }

    private func select(_ label: String, in window: NSWindow) async throws {
        let host = try #require(window.contentView)
        try host.pressSegment(label)
        await refresh(window)
    }

    private func enter(_ value: String, in window: NSWindow) async throws {
        let text = try #require(input(NSTextField.self, in: window.contentView))
        text.stringValue = value
        text.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: text))
        try await waitForSearch(window)
    }

    private func waitForSearch(_ window: NSWindow) async throws {
        let host = try #require(window.contentView)
        let deadline = ContinuousClock.now + .seconds(3)
        await refresh(window)
        while labels(host).contains("Searching games…"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            await refresh(window)
        }
        try #require(!labels(host).contains("Searching games…"))
    }

    private func expectBottom(_ side: BoardPerspective, in controls: [String: AnyObject]) throws {
        // Accessibility frames use AppKit's screen coordinates, increasing upward.
        let white = try #require(controls["h1, White Rook"]?.accessibilityFrame?())
        let black = try #require(controls["h8, Black Rook"]?.accessibilityFrame?())
        #expect(side == .white ? white.midY < black.midY : black.midY < white.midY)
    }

    @Test(arguments: [BoardPerspective.black, .white])
    func reviewTracksOnlyThePlayersDecisions(side: BoardPerspective) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: side, imported: .distantPast)
        library.confirmImport([item])
        var closed = false
        let review = GameReview(item: item, library: library) { closed = true }
        try await mounted(review, library: library) { window in
            #expect(try await !key(window, "\u{f702}", code: 123))
            for ply in 0...game.moves.count {
                if ply > 0 { try #require(try await key(window, "\u{f703}", code: 124)) }
                let visible = controls(window)
                try expectBottom(side, in: visible)
                if ply == game.moves.count {
                    #expect(visible["e1, White King, checkmate"] != nil)
                    #expect(visible["e8, Black King, winner by checkmate"] != nil)
                }
                let decisions = item.playerPlies.filter { $0 <= ply }.map { Exercise.game(item.id, $0) }
                #expect((library.practice.mixedViews ?? []).map(\.exercise) == decisions)
            }
            #expect(try await !key(window, "\u{f703}", code: 124))
            for _ in game.moves { try #require(try await key(window, "\u{f702}", code: 123)) }
            #expect(try await !key(window, "\u{f702}", code: 123))
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(closed)
            #expect(library.practice.mixedViews?.count == 2)
            #expect(library.practice.attempts.isEmpty)
            #expect(library.practice.measurements?.reveals.isEmpty != false)
        }
    }

    @Test func gamePhasesNavigateTheRecordedPositionsWithoutEngineScores() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let raw = """
        [SetUp "1"]
        [FEN "rn1qk1nr/8/8/8/8/8/8/RN1QKBNR w - - 0 17"]
        [Result "1-0"]

        17.Qxd8+ Kxd8 18.Rxa8 Kc7 19.Rxb8 Kxb8 20.Nf3 1-0
        """
        let game = try #require(PGN.parse(Data(raw.utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        library.confirmImport([item])
        try await mounted(GameReview(item: item, library: library, back: {}), library: library) { window in
            let host = try #require(window.contentView)
            #expect(labels(host).contains("Opening"))
            try await press(window, "Game report")
            try await press(window, "Middlegame, after 17. Qxd8+")
            #expect(whyNotControl("d8, White Queen", in: host) != nil)
            try await press(window, "Endgame, after 19… Kxb8")
            #expect(whyNotControl("b8, Black King", in: host) != nil)
            try await press(window, "Move list")
            #expect(labels(host).contains("Endgame"))
            try #require(try await key(window, "\u{f702}", code: 123))
            #expect(labels(host).contains("Middlegame"))
            #expect(whyNotControl("b8, White Rook", in: host) != nil)
            try await press(window, "Game report")
            try await press(window, "Opening, starting position")
            #expect(whyNotControl("d8, Black Queen", in: host) != nil)
            #expect(library.practice.attempts.isEmpty)
        }
    }

    @Test func recordedReplyStaysDistinctFromTheEngineLine() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Nc6 0-1".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        library.confirmImport([item])
        let result = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4", "d8h4"],
                                verdict: "Miss", detail: "", stable: true, grade: .miss,
                                witness: .init(discovery: "e2e4", best: ["e2e4"], played: ["g2g4", "d8h4"]))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 2, in: item)
        library.checkpoint([job])
        let view = GameReview(item: item, library: library, startPly: 3, backTitle: "Games", back: {})
        try await mounted(view, library: library) { window in
            let host = try #require(window.contentView)
            await refresh(window)
            #expect(accessiblePracticeText(host).contains("In the game · g4 Nc6"))
            try await press(window, "Played, g4 Qh4#")
            #expect(labels(host).contains { $0.contains("Stockfish line") })
            try #require(try await key(window, "\u{f703}", code: 124))
            #expect(controls(window)["h4, Black Queen"] != nil)
            try await press(window, "Back to game")
            #expect(labels(host).contains { $0.contains("Recorded moves") })
            try #require(try await key(window, "\u{f703}", code: 124))
            #expect(controls(window)["c6, Black Knight"] != nil)
            #expect(library.practice.attempts.isEmpty)
        }
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func opponentReplayFollowsTheSelectedMoveThroughTheFinalTurn(side: BoardPerspective) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let white = side == .white
        let raw = white ? "1.f3 e5 2.g4 Qh4# 0-1" : "1.f3 e5 2.g4 0-1"
        let game = try #require(PGN.parse(Data(raw.utf8)).games.first)
        let item = LibraryGame(game: game, side: side, imported: .distantPast)
        library.confirmImport([item])
        let index = white ? 1 : 0
        let best = white ? ["d7d5", "d2d4"] : ["e2e4", "c7c5"]
        let played = white ? ["e7e5", "g2g4"] : ["f2f3", "e7e5"]
        var job = GameAnalysis(item)
        func saved(_ moves: [String], better: [String]? = nil) -> ReviewedMove {
            let top = better ?? moves
            let result = Assessment(best: top[0], bestLine: top, playedLine: moves, verdict: "", detail: "",
                                    stable: true, scores: .init(earlyBest: 1100, earlyPlayed: 1000,
                                                                 best: 1100, played: 1000, agreed: true))
            return ReviewedMove(assessment: result, engine: "Fixture", checked: .now)
        }
        try job.recordReply(saved(played, better: best), at: index, in: item)
        try job.record(saved([played[1]]), at: index + 1, in: item)
        try job.recordReply(saved([game.moves[index + 2].uci]), at: index + 2, in: item)
        library.checkpoint([job])

        try await mounted(GameReview(item: item, library: library, startPly: index + 1, back: {}), library: library) { window in
            window.setContentSize(NSSize(width: 1300, height: 1000))
            let host = try #require(window.contentView)
            @MainActor func choose(_ label: String) async throws {
                let control = try #require(whyNotControl(label, in: host), "Missing \(label)")
                try #require(control.accessibilityPerformPress?() == true)
                await refresh(window)
            }
            for mode in ["Game report", "Move list"] {
                try await choose(white ? "Best, d5 d4" : "Best, e4 c5")
                #expect(!labels(host).contains { $0.hasPrefix("Opening,") || $0 == "Opening" })
                try expectBottom(side, in: controls(window))
                #expect(controls(window)[white ? "d5, Black Pawn" : "e4, White Pawn"] != nil)
                try #require(try await key(window, "\u{f703}", code: 124))
                #expect(controls(window)[white ? "d4, White Pawn" : "c5, Black Pawn"] != nil)
                try await choose(white ? "Played, e5 g4" : "Played, f3 e5")
                try #require(try await key(window, "\u{f702}", code: 123))
                #expect(controls(window)[white ? "e7, Black Pawn" : "f2, White Pawn"] != nil)
                try await choose("Back to game")
                #expect(controls(window)[white ? "e5, Black Pawn" : "f3, White Pawn"] != nil)
                #expect(whyNotControl("Try another move", in: host) == nil)
                #expect(!labels(host).contains("Save for review"))
                try await press(window, mode)
            }
            try await press(window, "End")
            try await choose("Played · best, \(game.san[index + 2])")
            try await choose("Back to game")
            try await press(window, "Next alternative (1)")
            #expect(whyNotControl(white ? "Best, d5 d4" : "Best, e4 c5", in: host) != nil)
            #expect(library.practice.measurements?.reveals.isEmpty != false)
            #expect(library.practice.attempts.isEmpty)
            try #require(library.edit { $0.start(items: [.game(item.id, index + 1)], minutes: 0) })
            await refresh(window)
            for mode in ["Game report", "Move list"] {
                #expect(whyNotControl("Played", in: host) == nil)
                #expect(whyNotControl("Best", in: host) == nil)
                #expect(whyNotControl("Opening, starting position", in: host) == nil)
                #expect(!labels(host).contains("Opening"))
                #expect(controls(window)["Next alternative (1)"] == nil)
                try await press(window, mode)
            }
        }
    }

    private func gameWithScoredReply(centipawns: Int = 0) throws -> (Library, LibraryGame, GameAnalysis) {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item], analyze: true)
        var job = try #require(library.analyses[item.id])
        let generation = job.generation
        let line = try #require(SearchLine("info depth 12 score cp \(centipawns) wdl 0 1000 0 pv e7e5"))
        let pair = ReviewStanding(Comparison(best: line, played: line, practiceTolerance: false))
        let result = Assessment(best: line.root, bestLine: line.moves, playedLine: line.moves,
                                verdict: "", detail: "", stable: true, grade: .sound,
                                scores: .init(earlyBest: 1000, earlyPlayed: 1000, best: 1000, played: 1000, agreed: true),
                                reviewEvidence: .init(early: pair, late: pair, playedWasBest: true))
        try job.recordReply(.init(assessment: result, engine: "Fixture", checked: .now), at: 1, in: item, screening: true)
        try #require(job.generation == generation)
        return (library, item, job)
    }

    @Test func focusShowsSavedScoreWhileAnalysisIsOn() async throws {
        _ = NSApplication.shared
        let (library, item, job) = try gameWithScoredReply(centipawns: 150)
        library.checkpoint([job])
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "evaluationBar")
        let engine = LocalEngine(preferences: defaults)
        if let path = ProcessInfo.processInfo.environment["STOCKFISH_PATH"] {
            try await engine.connect(URL(fileURLWithPath: path))
            engine.interactive.preset = .max
        }
        defer { engine.disconnect() }
        let review = GameReview(item: item, library: library, startPly: 2, back: {})
            .defaultAppStorage(defaults)
            .environment(OnlinePlay(defaults: defaults)).environment(engine).environment(library)
            .environment(\.accessibilityEnabled, true)
        let controller = NSHostingController(rootView: review)
        let window = NSWindow(contentViewController: controller)
        window.setFrame(NSRect(x: -3500, y: -3500, width: 1140, height: 760), display: true)
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentViewController = nil }
        let host = controller.view
        let score = "White evaluation -1.5"
        try await host.waitForUI { labels(host).contains(score) }
        try await press(window, "Engine")
        #expect(try analysisEnabled(in: host))
        if engine.url != nil {
            try await host.waitForUI { engine.interactiveAnalysisActive }
        }
        let button = try #require(window.toolbar?.items.first { $0.label == "Focus mode" }?.view)
        try #require((whyNotControl("Focus mode", in: button) ?? button).accessibilityPerformPress?() == true)
        try await host.waitForUI { whyNotControl("Exit Focus", in: host) != nil && !engine.interactiveAnalysisActive }
        #expect(labels(host).contains(score))

        try await play("b1", to: "c3", in: window)
        try await host.waitForUI { whyNotControl("c3, White Knight", in: host) != nil }
        #expect(!labels(host).contains { $0.hasPrefix("White evaluation ") })
        try #require(try await key(window, "\u{f702}", code: 123))
        #expect(labels(host).contains(score))
        #expect(!engine.interactiveAnalysisActive)
        try await press(window, "Exit Focus")
        #expect(try analysisEnabled(in: host))
    }

    @Test func moveListUpdatesOpponentAnalysisAndHidesItDuringPractice() async throws {
        let (library, item, job) = try gameWithScoredReply()

        try await mounted(GameReview(item: item, library: library, back: {}), library: library) { window in
            let host = try #require(window.contentView)
            let plain = "Move 1, black, e5, Clock 0:09:51"
            let scored = "Move 1, black, e5, Best, White evaluation 0.0, Clock 0:09:51"
            try await host.waitForUI { whyNotControl(plain, in: host) != nil }
            library.checkpoint([job])
            try await host.waitForUI { whyNotControl(scored, in: host) != nil }
            let move = try #require(whyNotControl(scored, in: host))
            try #require(move.accessibilityPerformPress?() == true)
            try await host.waitForUI { whyNotControl("e5, Black Pawn", in: host) != nil }

            try #require(library.edit { $0.start(items: [.game(item.id, 2)], minutes: 0) })
            try await host.waitForUI { whyNotControl(plain, in: host) != nil }
            #expect(whyNotControl(scored, in: host) == nil)
        }
    }

    @Test func currentMissAndOpponentCommentFollowReplayButStayOutOfPractice() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        let top = try #require(SearchLine("info depth 12 score cp 0 wdl 0 1000 0 pv e2e4"))
        let actual = try #require(SearchLine("info depth 12 score cp -180 wdl 0 1000 0 pv f2f3 e7e5"))
        let pair = ReviewStanding(Comparison(best: top, played: actual, practiceTolerance: false))
        let assessment = Assessment(best: top.root, bestLine: top.moves, playedLine: actual.moves,
                                    verdict: "Unclear", detail: "", stable: false,
                                    witness: .init(discovery: top.root, best: top.moves, played: actual.moves),
                                    scores: .init(earlyBest: 1000, earlyPlayed: 1000, best: 1000, played: 790, agreed: false),
                                    reviewEvidence: .init(early: pair, late: pair, playedWasBest: false))
        try #require(assessment.trainingGrade == .miss && assessment.grade == nil)
        var job = GameAnalysis(item)
        try job.record(.init(assessment: assessment, engine: "Fixture", checked: .now), at: 0, in: item)
        library.checkpoint([job])
        let explanation = try #require(game.reviewExplanation(at: 0, analysis: job))
        try #require(GameReport(item: item, analysis: job).measured == 0)
        try await mounted(GamesView(library: library, sync: .constant(SyncRequests())), library: library) { window in
            #expect(controls(window).keys.contains { $0.hasPrefix(item.title) && $0.contains("1 key moment") })
        }
        let today = StartView(library: library, sync: .constant(SyncRequests()), manual: false, training: .constant(false),
                              page: .constant(.today), focus: .constant(.games), startCoordinates: { _ in })
        try await mounted(today, library: library) { window in
            let host = try #require(window.contentView)
            // SwiftUI exposes the latest game's text inside the scroll area through hit-testing.
            let frame = try #require(whyNotControl("Review game", in: host)?.accessibilityFrame?())
            let count = stride(from: frame.minX - 20, through: frame.minX - 300, by: -20).contains { x in
                let point = CGPoint(x: x, y: frame.midY - 10)
                guard let hit = host.accessibilityHitTest(point) as AnyObject?,
                      hit.accessibilityRole?() == .staticText else { return false }
                return hit.accessibilityValue?() == "1 key moment"
            }
            #expect(count)
        }
        try await mounted(GameReview(item: item, library: library, startPly: 1, back: {}), library: library) { window in
            let host = try #require(window.contentView)
            try await checkExplanationOrder(explanation, in: host)
            try #require(try await key(window, "\u{f703}", code: 124))
            try await checkExplanationOrder("e5 controls d4 and opens a diagonal for the bishop on f8.", in: host)
            try #require(try await key(window, "\u{f702}", code: 123))
            try await press(window, "Game report")
            try await checkExplanationOrder(explanation, in: host)
            #expect(whyNotControl("What happened?", in: host) != nil)
            #expect(whyNotControl("1. f3, You, Mistake", in: host) != nil)
            #expect(controls(window)["Learn from mistakes (1)"] != nil)
            let retry = try #require(whyNotControl("Retry blind", in: host))
            try #require(retry.accessibilityPerformPress?() == true)
            await refresh(window)
            #expect(labels(host).contains("UNSCORED REVIEW"))
            #expect(!labels(host).contains(explanation))
            try #require(try await key(window, "\u{1b}", code: 53))
            try #require(library.edit { $0.start(items: [.game(item.id, 0)], minutes: 0) })
            await refresh(window)
            for button in ["Move list", "Game report"] {
                #expect(!library.showsOpeningNames)
                #expect(!labels(host).contains(explanation))
                #expect(whyNotControl("Show threats", in: host) == nil)
                try await press(window, button)
            }
            #expect(library.practice.attempts.isEmpty)
        }
    }

    @Test func commentaryFollowsOnlyItsMoveAndPublishedInputs() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let raw = Data("1.e4 e5 2.Bc4 a6 3.Nc3 Bb4 4.Qh5 Nf6 5.Qxf7# 1-0".utf8)
        let item = LibraryGame(game: try #require(PGN.parse(raw).games.first), side: .white, imported: .distantPast)
        let other = LibraryGame(game: try #require(PGN.parse(Data(pgn.utf8)).games.first), side: .white, imported: .distantPast)
        library.confirmImport([item, other], analyze: true)
        let view = GameCommentary(item: item, library: library, index: 6)
        let initial = view.request(refuted: [])
        library.setAnalysis(.paused, for: [other])
        #expect(view.request(refuted: []) == initial)
        #expect(GameCommentary(item: other, library: library, index: 6).request(refuted: []) != initial)
        #expect(GameCommentary(item: item, library: library, index: 5).request(refuted: []) != initial)
        #expect(GameCommentary(item: item, library: library, index: 6, showCapture: { _ in }).request(refuted: []) != initial)
        #expect(view.request(refuted: [item.game.moves[7]]) != initial)

        var job = try #require(library.analyses[item.id])
        let generation = job.generation
        let result = Assessment(best: "g1f3", bestLine: ["g1f3"], playedLine: ["d1h5"], verdict: "",
                                detail: "", stable: true, material: .init([18], .uncertain, "Fixture"))
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 6, in: item, screening: true)
        library.checkpoint([job])
        let screened = view.request(refuted: [])
        #expect(job.generation == generation && screened != initial)
        let reply = Assessment(best: "e7e5", bestLine: ["e7e5"], playedLine: ["e7e5"], verdict: "", detail: "",
                               stable: true, scores: .init(earlyBest: 1000, earlyPlayed: 1000,
                                                           best: 1000, played: 1000, agreed: true))
        try job.recordReply(.init(assessment: reply, engine: "Fixture", checked: .now), at: 1, in: item, screening: true)
        library.checkpoint([job])
        let reviewed = view.request(refuted: [])
        #expect(job.generation == generation && reviewed != screened)
        let note = try #require(await reviewed.load(game: item.game, analysis: job))
        #expect(note.fallback == item.game.reviewNote(at: 6, analysis: nil, inReport: false)?.text)
        library.toggleDispute(gameID: item.id, ply: 6)
        let disputed = view.request(refuted: [])
        #expect(disputed != note.request)
        #expect(await disputed.load(game: item.game, analysis: library.analyses[item.id]) == nil)
        library.toggleDispute(gameID: item.id, ply: 6)
        let restored = view.request(refuted: [])
        #expect(restored != disputed)
        try #require(library.edit { $0.start(items: [.game(item.id, 6)], minutes: 5) })
        let hidden = view.request(refuted: [])
        #expect(hidden != restored)
        #expect(await hidden.load(game: item.game, analysis: job) == nil)
    }

    @Test func keyMomentsShowMoveLabelsEvenWhenExpectedScoreLossIsZero() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        var job = GameAnalysis(item)
        for (ply, best) in ["e2e4", "d7d5"].enumerated() {
            let played = game.moves[ply].uci
            let top = try #require(SearchLine("info depth 12 score cp 0 wdl 0 1000 0 pv \(best)"))
            func standing(_ cp: Int) throws -> ReviewStanding {
                let line = try #require(SearchLine("info depth 12 score cp \(cp) wdl 0 1000 0 pv \(played)"))
                return ReviewStanding(Comparison(best: top, played: line, practiceTolerance: false))
            }
            // Both searches count a miss, but only the opponent's searches agree on severity.
            let evidence = try ReviewEvidence(early: standing(ply == 0 ? -180 : -300), late: standing(-300), playedWasBest: false)
            let assessment = Assessment(best: best, bestLine: [best], playedLine: [played], verdict: "", detail: "",
                                        stable: false, scores: .init(earlyBest: 1000, earlyPlayed: 1000,
                                                                    best: 1000, played: 1000, agreed: true),
                                        reviewEvidence: evidence)
            let review = ReviewedMove(assessment: assessment, engine: "Fixture", checked: .distantPast)
            if ply == 0 {
                try job.record(review, at: ply, in: item)
                library.checkpoint([job])
            } else {
                try job.recordReply(review, at: ply, in: item)
            }
        }
        // A reply can add a key moment without changing the analysis generation.
        try await mounted(GamesView(library: library, sync: .constant(SyncRequests())), library: library) { window in
            #expect(controls(window).keys.contains { $0.hasPrefix(item.title) && $0.contains("1 key moment") })
            library.checkpoint([job])
            await refresh(window)
            #expect(controls(window).keys.contains { $0.hasPrefix(item.title) && $0.contains("2 key moments") })
        }
        try #require(game.quality(at: 0, analysis: job) == nil)
        try #require(game.quality(at: 1, analysis: job) == .blunder)
        try await mounted(GameReview(item: item, library: library, back: {}), library: library) { window in
            let host = try #require(window.contentView)
            try await press(window, "Game report")
            #expect(whyNotControl("1. f3, You, Mistake", in: host) != nil)
            #expect(whyNotControl("1… e5, Opponent, Blunder", in: host) != nil)
        }
    }

    @Test(arguments: [false, true])
    func dailyFeedbackChecksEachBoardAgainstThePausedEnding(overlap: Bool) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "showThreats")
        let library = Library()
        library.useTemporaryLibrary()
        let exercise = Exercise.sample("sample-09")
        let root = try #require(Decision(exercise, library: [])?.position)
        let move = try #require(root.parse("h3"))
        // A legal daily answer can transpose into a reserved ending even when
        // the exercise itself was correctly selected from a different board.
        let ending = try overlap ? root.playing(move) : Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1")
        let seed = LabExercise(source: .study("Fixture"), line: try LabLine(start: ending), goal: .draw, evidence: "Fixture")
        try #require(library.startLab(seed))
        let run = try #require(library.lab.current)
        try #require(library.leaveLab(run.token, end: false))
        try #require(library.edit { $0.start(items: [exercise], minutes: 0) })
        var daily = DailySession(minutes: 10, count: 1, samples: true, seed: 1)
        daily.slot = DailySlot(kind: .sample, due: false, reason: "")
        daily.current = .personal(try #require(library.practice.active?.observationID))
        try #require(library.edit { $0.daily = daily })
        library.displayExercise(exercise, rate: 0)
        try await mounted(TodayPractice(library: library, session: daily, close: {}), library: library, storage: defaults) { window in
            let host = try #require(window.contentView)
            // On macOS 15 a covered practice scroll area can intercept accessibility
            // hit tests. Keep the daily and linked inspectors fully visible.
            window.setContentSize(NSSize(width: 1380, height: 960))
            @MainActor func has(_ label: String) -> Bool { whyNotControl(label, in: host) != nil }
            try await host.waitForUI { has("h2, White Pawn") }
            #expect(!host.hasMoreMenu && !has("Show threats") && !has("Inspect a piece"))
            try #require(library.edit { $0.submit(move, library: []) })
            try await host.waitForUI { host.hasMoreMenu && has("h3, White Pawn") }
            #expect(!has("Analyze from here") && !has("Show threats"))
            if !overlap { try await host.waitForUI { has("Inspect a piece") } }
            let titles = try await host.moreMenuTitles()
            #expect(titles.contains("Show threats") == !overlap && has("Inspect a piece") == !overlap)
            try await host.chooseMore("Analyze from here")
            try await host.waitForUI { has("Back to practice") }
            #expect(has("Show threats") == !overlap)
            try #require(try await key(window, "\u{f702}", code: 123))
            try await host.waitForUI { has("Inspect a piece") && has("h2, White Pawn") }
            try #require(try await key(window, "\u{f703}", code: 124))
            try await host.waitForUI { has("h3, White Pawn") }
            #expect(has("Show threats") == !overlap)
            #expect(library.lab.current?.id == run.id && !library.showsOpeningNames)
        }
    }

    @Test func puzzleGameOpensBeforeTheRecordedMoveAndReturnsToTheAnswer() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let raw = "[Date \"2026.03.09\"]\n" + pgn
        let game = try #require(PGN.parse(Data(raw.utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        let exercise = Exercise.game(item.id, 1)
        library.confirmImport([item])
        try #require(library.edit { $0.start(items: [exercise], minutes: 0, games: [item]) })
        library.displayExercise(exercise, rate: 0)
        let move = try #require(game.positions[1].parse("d5"))
        try #require(library.edit { $0.submit(move, library: [item]) })
        let id = try #require(library.practice.answer?.id)
        let result = Assessment(best: move.uci, bestLine: [move.uci], playedLine: [move.uci],
                                verdict: "Best", detail: "", stable: true, grade: .sound)
        try #require(library.edit { $0.record(result, for: id, library: [item]) })
        let session = try #require(library.practice.active)
        let workspace = WorkspaceNavigation()
        let view = SessionView(library: library, session: session, close: {}).workspaceHost(workspace)
        try await mounted(view, library: library) { window in
            let host = try #require(window.contentView)
            let link = "Replay game from move 1, black to move"
            try await host.waitForUI { whyNotControl(link, in: host) != nil }
            let source = try #require(whyNotControl(link, in: host))
            let details: String? = source.accessibilityValue?()
            #expect(details == "\(item.title), \(item.date) · PGN · 10+0")
            #expect(whyNotControl("Your line", in: host) == nil)
            try await host.chooseMore("Position details")
            #expect(whyNotControl(link, in: host) != nil)
            try await host.chooseMore("Position details")
            #expect(whyNotControl("d5, Black Pawn", in: host) != nil)
            let text = accessiblePracticeText(host)
            #expect(!text.contains("1786") && !text.contains("1817"))
            try await press(window, link)
            try await host.waitForUI { whyNotControl("Back to practice", in: host) != nil }
            try expectBottom(.black, in: controls(window))
            #expect(whyNotControl("f3, White Pawn", in: host) != nil)
            #expect(whyNotControl("e7, Black Pawn", in: host) != nil)
            #expect(whyNotControl("d7, Black Pawn", in: host) != nil)
            try #require(try pressReplayArrow(NSRightArrowFunctionKey, in: window))
            try await host.waitForUI { whyNotControl("e5, Black Pawn", in: host) != nil }
            try expectBottom(.black, in: controls(window))
            try await press(window, "Puzzle position · Move 1")
            try await host.waitForUI { whyNotControl("e7, Black Pawn", in: host) != nil }
            try #require(try await key(window, "\u{1b}", code: 53))
            try await host.waitForUI { workspace.isEmpty && whyNotControl(link, in: host) != nil }
            #expect(whyNotControl("d5, Black Pawn", in: host) != nil)
            #expect(library.practice.attempts.map(\.id) == [id])
            #expect(library.practice.answer?.score == .sound)
        }
    }

    @Test func savedOpponentPuzzleReplaysAfterTheMistakeWithoutAnalysis() async throws {
        let (library, item, job) = try gameWithScoredReply()
        library.checkpoint([job])
        try #require(library.showsOpeningNames)
        let exercise = Exercise.punish(item.id, 0)
        let decision = try #require(Decision(exercise, library: library.gamesByID))
        let answer = Attempt(id: UUID(), exercise: exercise, submitted: .now, uci: "e7e5", san: "e5")
        let view = DecisionView(library: library, decision: decision, exercise: exercise, answer: answer, history: true)
            .workspaceHost(WorkspaceNavigation())
        try await mounted(view, library: library) { window in
            let host = try #require(window.contentView)
            try await press(window, "Open game at move 1, black to move, \(item.title), Undated · PGN · 10+0")
            try await host.waitForUI { whyNotControl("Back to attempt", in: host) != nil }
            try expectBottom(.white, in: controls(window))
            #expect(whyNotControl("f3, White Pawn", in: host) != nil)
            #expect(whyNotControl("e7, Black Pawn", in: host) != nil)
            try #require(try pressReplayArrow(NSRightArrowFunctionKey, in: window))
            try await host.waitForUI { whyNotControl("e5, Black Pawn", in: host) != nil }
            for name in ["Game report", "Engine", "Show threats", "Analyze from here", "Recheck"] {
                #expect(whyNotControl(name, in: host) == nil)
            }
            let replay = accessiblePracticeText(host)
            #expect(!replay.contains("evaluation") && !replay.contains("Fool's Mate"))
        }
    }

    @Test func hintKeepsTheGameHiddenUntilReveal() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 2)
        library.confirmImport([item])
        var job = GameAnalysis(item)
        let result = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4", "d8h4"],
                                verdict: "Miss", detail: "", stable: true, grade: .miss,
                                witness: .init(discovery: "e2e4", best: ["e2e4"], played: ["g2g4"]))
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 2, in: item)
        library.checkpoint([job])
        try #require(library.edit { $0.start(items: [exercise], minutes: 5, games: [item]) })
        library.displayExercise(exercise, rate: 0)
        try #require(library.edit { $0.requestHint(for: exercise, expectedPly: 0, library: [item], analyses: [item.id: job]) })
        let id = try #require(library.practice.answer?.id)
        let due = try #require(library.practice.dueDate(exercise))
        let session = try #require(library.practice.active)
        let view = SessionView(library: library, session: session, close: {}).workspaceHost(WorkspaceNavigation())
        try await mounted(view, library: library) { window in
            let host = try #require(window.contentView)
            let link = "Replay game from move 2, white to move"
            try await host.waitForUI { accessiblePracticeText(host).contains("Move the highlighted piece") }
            #expect(whyNotControl(link, in: host) == nil)
            #expect(!accessiblePracticeText(host).contains("Alpha"))
            try #require(try await key(window, "v", code: 9))
            try await host.waitForUI { whyNotControl(link, in: host) != nil }
            try await press(window, link)
            try await host.waitForUI { whyNotControl("Back to practice", in: host) != nil }
            try await press(window, "Back to practice")
            try await host.waitForUI { whyNotControl(link, in: host) != nil }
            try #require(try await key(window, "r", code: 15))
            try await host.waitForUI { whyNotControl("Show solution", in: host) != nil }
            #expect(whyNotControl(link, in: host) == nil)
            #expect(library.practice.answer?.id == id)
            #expect(library.practice.answer?.score == .miss)
            #expect(library.practice.dueDate(exercise) == due)
        }
    }

    @Test func practiceThreatsWaitForASolutionOrAnAcceptedMove() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "showThreats")
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let exercise = Exercise.game(item.id, 2)
        let next = Exercise.sample("sample-01")
        library.confirmImport([item])
        try #require(library.edit { $0.start(items: [exercise, next], minutes: 0, games: [item]) })
        library.displayExercise(exercise, rate: 0)

        func checkBoard(settled: Bool, reveal: Bool = false) async throws {
            let session = try #require(library.practice.active)
            let view = SessionView(library: library, session: session, close: {})
            try await mounted(view, library: library, storage: defaults) { window in
                let host = try #require(window.contentView)
                // Exercise both feedback layouts (first miss and retry) at a height
                // where macOS 15 hit-tests the linked inspector over either one.
                window.setContentSize(NSSize(width: 1380, height: 980))
                await refresh(window)
                let piece = session.current == next ? "a4, White Bishop" : "f3, White Pawn"
                try #require(whyNotControl(piece, in: host) != nil)
                @MainActor func checkThreats(_ visible: Bool, inAnalysis: Bool = false) async throws {
                    if visible {
                        try await host.waitForUI { whyNotControl("Inspect a piece", in: host) != nil }
                    }
                    #expect(defaults.bool(forKey: "showThreats"))
                    #expect((whyNotControl("Show threats", in: host) != nil) == inAnalysis)
                    #expect((whyNotControl("Inspect a piece", in: host) != nil) == visible)
                    if visible && !inAnalysis {
                        let titles = try await host.moreMenuTitles()
                        #expect(titles.contains("Show threats"))
                    }
                    if !visible {
                        if host.hasMoreMenu {
                            let titles = try await host.moreMenuTitles()
                            #expect(!titles.contains("Show threats") && !titles.contains("Try another move…"))
                        }
                        #expect(!labels(host).contains {
                            $0 == "No immediate captures win material." || $0.contains("threat from")
                        })
                    }
                }
                try await checkThreats(settled)
                if reveal {
                    try await host.chooseMore("Analyze from here")
                    try await host.waitForUI { whyNotControl("Back to practice", in: host) != nil }
                    try await checkThreats(true, inAnalysis: true)
                    try await press(window, "Back to practice")
                    try await host.waitForUI { host.hasMoreMenu }
                    try await checkThreats(false)
                    try #require(try await key(window, "v", code: 9))
                    try await checkThreats(true)
                    try #require(try await key(window, "r", code: 15))
                } else if settled && session.current == next {
                    let sample = try #require(Decision(next, library: library.gamesByID))
                    try await checkExplanationOrder(sample.note, in: host, above: "Inspect a piece")
                    #expect(whyNotControl("a4, White Bishop, threat from Pawn b5", in: host) != nil)
                }
            }
        }

        try await checkBoard(settled: false)
        try #require(library.edit { $0.submit(game.moves[2], library: [item]) })
        let id = try #require(library.practice.answer?.id)
        let miss = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4", "d8h4"],
                              verdict: "Miss", detail: "", stable: true, grade: .miss)
        try #require(library.edit { $0.record(miss, for: id, library: [item]) })
        let due = try #require(library.practice.dueDate(exercise))
        try await checkBoard(settled: false, reveal: true)
        try await checkBoard(settled: false)
        try #require(library.edit { $0.playRetry(game.moves[2], attempt: id, expectedPly: 0, library: [item]) })
        try #require(library.practice.active?.retry?.outcome == .missed)
        try await checkBoard(settled: false, reveal: true)
        try await checkBoard(settled: false)
        let correction = try #require(game.positions[2].parse("e4"))
        try #require(library.edit { $0.playRetry(correction, attempt: id, expectedPly: 0, library: [item]) })
        try await checkBoard(settled: true)
        #expect(library.practice.attempts.map(\.id) == [id])
        #expect(library.practice.answer?.score == .miss)
        #expect(library.practice.dueDate(exercise) == due)

        // The bishop is already hanging when the next question first appears.
        try #require(library.edit { $0.advance() })
        try #require(library.practice.active?.current == next)
        library.displayExercise(next, rate: 0)
        try await checkBoard(settled: false)
        let decision = try #require(Decision(next, library: library.gamesByID))
        let quiet = try #require(decision.position.parse("h3"))
        try #require(library.edit { $0.submit(quiet, library: [item]) })
        try await checkBoard(settled: true)
    }

    @Test(arguments: [false, true])
    func recapKeepsDoneAndNextDateEvenWithoutARevealedLesson(dark: Bool) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let exercise = Exercise.sample(Sample.all[0].id)
        try #require(library.edit {
            $0.start(items: [exercise], minutes: 0)
            $0.daily = DailySession(minutes: 5, count: 1, samples: true, seed: 1)
            if let set = $0.active?.observationID { $0.daily?.current = .personal(set) }
            $0.daily?.slot = DailySlot(kind: .sample, due: false, reason: "Sample")
            _ = $0.requestHint(for: exercise, expectedPly: 0, library: [], analyses: [:])
        })
        let due = try #require(library.practice.dueDate(exercise))
        let session = try #require(library.practice.daily)
        try #require(library.advanceToday(session, seconds: 15, finish: true))
        let completed = try #require(library.practice.daily)
        var closed = false
        let recap = DailyRecap(library: library, session: completed, close: { closed = true }, shownReferences: [])
        try await mounted(recap, library: library) { window in
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: 860, height: 570))
            let host = try #require(window.contentView)
            try await host.waitForUI { accessiblePracticeText(host).contains(DailyRecap.nextReview(due)) }
            #expect(!accessiblePracticeText(host).contains("For your next game"))
            #expect(whyNotControl("Compare a later game", in: host) == nil)
            let button = try #require(whyNotControl("Done", in: host))
            #expect(window.frame.contains(try #require(button.accessibilityFrame?())))
            try #require(try await key(window, "\r", code: 36))
            #expect(closed && library.practice.daily == nil && library.practice.dueDate(exercise) == due)
        }
    }

    @Test func firstSyncContinuesOnlyAfterConfirmedAccountIsSaved() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = Library()
        await library.open(file: dir.appendingPathComponent("Library.sqlite"))
        // Host the opt-in form without RootView's network refresh tasks.
        for site in SyncProvider.allCases {
            var connected = false
            let form = SyncSetup(library: library, site: site, saved: nil, cancel: {}, onConnect: { connected = true })
            try await mounted(form, library: library) { window in
                try await enter("Example_1", in: window)
                #expect(controls(window)["Save offline"] == nil)
                #expect(controls(window)["Connect and sync"]?.isAccessibilityEnabled?() == false)
                #expect(!connected)
                let label = "This is my \(site.rawValue) account. Sync my public games automatically while Blunderstudy is open."
                try await press(window, label)
                try await enter("Example_2", in: window)
                #expect(controls(window)["Connect and sync"]?.isAccessibilityEnabled?() == false)
                try await press(window, label)
                try await press(window, "Connect and sync")
                #expect(connected)
            }
        }
        #expect(library.chessAccounts.first?.authorized == true)
        #expect(library.lichessAccounts.first?.connected == true)
    }

    @Test func onlyUnambiguousAccountsPrefillAnImport() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = Library()
        await library.open(file: dir.appendingPathComponent("Library.sqlite"))
        try #require(library.addOfflineAccount("Beta", lichess: true))
        try #require(library.addOfflineAccount("Alpha", lichess: false))
        let first = "[Site \"https://lichess.org/abcDE123\"]\n" + pgn
        let second = "[Link \"https://www.chess.com/game/live/123\"]\n" + pgn
        for (raw, expected) in [(first, "Beta"), (second, "Alpha"), (pgn, ""), (first + "\n\n" + second, "")] {
            let batch = ImportBatch(report: PGN.parse(Data(raw.utf8)), existing: [])
            try #require(!batch.games.isEmpty)
            try await mounted(ImportView(batch: batch, library: library), library: library) { window in
                await refresh(window)
                if batch.games.count > 1 {
                    #expect(input(NSTextField.self, in: window.contentView)?.stringValue == expected)
                } else if expected.isEmpty {
                    #expect(controls(window)["Import game"]?.isAccessibilityEnabled?() == false)
                } else {
                    try await press(window, "These are my completed games and the side is correct.")
                    try #require(try await key(window, "\r", code: 36))
                    let item = try #require(library.games.first { $0.id == batch.games[0].id })
                    #expect(item.side == (expected == "Beta" ? .black : .white))
                }
            }
        }
    }

    @Test func singleGameUsesColorsWithoutGuessingByName() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let raw = pgn.replacingOccurrences(of: "Alpha", with: "Zed").replacingOccurrences(of: "Beta", with: "Ada")
        let batch = ImportBatch(report: PGN.parse(Data(raw.utf8)), existing: [])
        library.pending = batch
        var imports = 0
        let form = ImportView(batch: batch, library: library) { imports += 1 }
        try await mounted(form, library: library) { window in
            #expect(controls(window)["Import game"]?.isAccessibilityEnabled?() == false)
            try await press(window, "Zed as White")
            try await press(window, "These are my completed games and the side is correct.")
            try await press(window, "Ada as Black")
            _ = try await key(window, "\r", code: 36)
            #expect(library.games.isEmpty && library.pending != nil && imports == 0)
            try await press(window, "These are my completed games and the side is correct.")
            try #require(try await key(window, "\r", code: 36))
            #expect(library.games.first?.side == .black && imports == 1)
            #expect(library.games.first?.game.raw == batch.games.first?.raw)
        }
    }

    private var twoGames: ImportBatch {
        let raw = pgn + "\n\n[White \"Delta\"]\n[Black \"Eta\"]\n\n1.e4 e5 1-0"
        return ImportBatch(report: PGN.parse(Data(raw.utf8)), existing: [])
    }

    @Test func changingPlayerRequiresFreshConfirmation() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let batch = twoGames
        library.pending = batch
        let form = ImportView(batch: batch, library: library)
        try await mounted(form, library: library) { window in
            #expect(input(NSTextField.self, in: window.contentView)?.stringValue == "")
            try await press(window, "These are my completed games and the side is correct.")
            try await enter(" bETA ", in: window)
            #expect(controls(window)["Import 1"] != nil)
            _ = try await key(window, "\r", code: 36)
            try #require(library.games.isEmpty && library.pending != nil)
            try await press(window, "Analyze imported games")
            try await press(window, "These are my completed games and the side is correct.")
            try #require(try await key(window, "\r", code: 36))
            #expect(library.games.first?.side == .black)
            #expect(library.games.first?.game.raw == batch.games.first?.raw)
            #expect(library.analyses.isEmpty && library.pending == nil)
        }
    }

    @Test func switchingToFixedSideRequiresConfirmationAndQueuesByDefault() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let batch = twoGames
        let form = ImportView(batch: batch, library: library)
        try await mounted(form, library: library) { window in
            try await enter("Beta", in: window)
            try await press(window, "These are my completed games and the side is correct.")
            try await select("Same color in every game", in: window)
            _ = try await key(window, "\r", code: 36)
            try #require(library.games.isEmpty)
            try await press(window, "These are my completed games and the side is correct.")
            try #require(try await key(window, "\r", code: 36))
            let item = try #require(library.games.first)
            #expect(item.side == .white)
            #expect(library.analyses[item.id]?.state == .queued)
        }
    }

    @Test func unfinishedGamesCannotBeConfirmed() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let batch = ImportBatch(report: PGN.parse(Data("1.e4 e5 *".utf8)), existing: [])
        try #require(batch.games.isEmpty && !batch.issues.isEmpty)
        try await mounted(ImportView(batch: batch, library: library), library: library) { window in
            #expect(controls(window)["Import 0"] == nil && controls(window)["Import game"] == nil)
            let handled = try await key(window, "\r", code: 36)
            #expect(!handled)
            #expect(library.games.isEmpty && library.analyses.isEmpty)
        }
    }

    @Test(arguments: [1, 4])
    func uncheckedPeriodOpensStockfishSetup(count: Int) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let now = Date.now
        let raw = (1...count).map { index in
            """
            [Round "\(index)"]
            [EndDate "\(now.formatted(.iso8601.year().month().day()).replacingOccurrences(of: "-", with: "."))"]
            [EndTime "\(now.formatted(.iso8601.time(includingFractionalSeconds: false)))"]
            [Timezone "UTC"]
            \(pgn)
            """
        }.joined(separator: "\n\n")
        let games = PGN.parse(Data(raw.utf8)).games.map { LibraryGame(game: $0, side: .white, imported: now) }
        try #require(games.count == count)
        // Queued imports still need an engine before any checks can run.
        library.confirmImport(games, analyze: true)
        var settings: SettingsPane?
        let report = PeriodReportView(library: library, pool: MaterialPool(games[0]))
            .environment(\.showSettingsPage, { settings = $0 })
        try await mounted(report, library: library) { window in
            let host = try #require(window.contentView)
            for _ in 0..<100 {
                await refresh(window)
                if controls(window)["Connect Stockfish"] != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let text = labels(host)
            let target = count == 1 ? "this game" : "these 4 games"
            #expect(text.contains("Connect Stockfish to find patterns in \(target)."))
            #expect(whyNotControl(count == 1 ? "1 game" : "4 games", in: host) == nil)
            #expect(!text.contains { $0.contains("Recurring themes") || $0.contains("Due reviews passed") ||
                                     $0.contains("Unfamiliar defenses") || $0.contains("Checking moves") })
            try await press(window, "Connect Stockfish")
            #expect(settings == .resources)
        }
    }

    @Test func addGamesActionsRespectConnectedAndPausedAccounts() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = Library()
        await library.open(file: dir.appendingPathComponent("Library.sqlite"))
        try #require(library.addOfflineAccount("student", lichess: false))
        var sync = SyncRequests()
        var settings: SettingsPane?
        // Mount only the menu commands, without the root view's network workers.
        let actions = AddGameActions(library: library, sync: Binding(get: { sync }, set: { sync = $0 }))
            .environment(\.showSettingsPage, { settings = $0 })
        try await mounted(VStack { actions }, library: library) { window in
            #expect(controls(window)["Import a file"] != nil)
            #expect(controls(window)["Sync now"] == nil)
            try await press(window, "Manage accounts")
            #expect(settings == .accounts)

            try #require(library.addChessAccount("student", authorizationConfirmed: true))
            try #require(library.addLichessAccount("practice", confirmed: true))
            await refresh(window)
            try await press(window, "Sync now")
            #expect(sync.chessCom.generation == library.chessAccounts.first?.generation)
            #expect(sync.lichess.generation == library.lichessAccounts.first?.generation)
            #expect(!sync.chessCom.all && !sync.lichess.all)

            try #require(library.setAccountPaused(true, username: "student", lichess: false, disconnect: true))
            try #require(library.setAccountPaused(true, username: "practice", lichess: true))
            await refresh(window)
            #expect(controls(window)["Sync now"]?.isAccessibilityEnabled?() == false)
            try #require(library.setAccountPaused(true, username: "practice", lichess: true, disconnect: true))
            await refresh(window)
            #expect(controls(window)["Sync now"] == nil)
        }
    }

    @Test func bulkControlAndCountsAreIndependentOfSearchAndRespectPlayerOnlyScope() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let first = LibraryGame(game: try #require(PGN.parse(Data(pgn.utf8)).games.first), side: .black, imported: .now)
        let other = LibraryGame(game: try #require(PGN.parse(Data("1.e4 e5 2.Nf3 1-0".utf8)).games.first),
                                side: .white, imported: .now)
        library.confirmImport([first, other])
        library.queuePlayerMoves(for: [first])
        func update(_ prior: QueueSummary) -> QueueSummary {
            prior.refreshed(games: library.games, analyses: library.analyses, revisions: library.analysisRevisions,
                            reporting: library.reportingGames)
        }
        let summary = update(QueueSummary())
        #expect(summary.backfill.count == 2 && summary.backfill.moves.player == 2 && summary.backfill.moves.opponent == 3)
        #expect(summary.remaining.player == 2 && summary.remaining.opponent == 0)
        let page = GamesView(library: library, sync: .constant(SyncRequests())).environment(\.queueSummary, summary)
        try await mounted(page, library: library) { window in
            try await enter("no such game", in: window)
            #expect(controls(window)["Analyze all missing moves"] != nil)
            #expect(controls(window)["Pause all"] != nil)
            try await press(window, "Pause all")
        }
        await library.queueMissingMoves(summary.backfill)
        let updated = update(summary)
        #expect(updated.queued.map(\.id) == [other.id] && updated.paused.map(\.id) == [first.id])
        #expect(updated.remaining.player == 4 && updated.remaining.opponent == 1)
        #expect(updated.backfill.count == 0 && updated.phase == .recent)
        try await mounted(GamesView(library: library, sync: .constant(SyncRequests())).environment(\.queueSummary, updated), library: library) { window in
            #expect(controls(window)["Analyze all missing moves"] == nil)
        }
    }

    @Test func filteredLibraryRestoresTheSearchAndQueuesOnlyTheSelectedGame() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        let other = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 1-0".utf8)).games.first)
        let second = LibraryGame(game: other, side: .white, imported: .distantPast)
        library.confirmImport([item, second])
        try await mounted(GamesView(library: library, sync: .constant(SyncRequests())), library: library) { window in
            @MainActor func row(_ game: LibraryGame) -> String? {
                controls(window).keys.first { $0.hasPrefix(game.title) }
            }
            let host = try #require(window.contentView)
            #expect(labels(host).contains("Add games"))
            try #require(row(second) != nil)
            try await enter("barnes A00", in: window)
            #expect(row(item)?.contains("Barnes Opening: Fool's Mate") == true)
            #expect(row(second) == nil)
            try await enter("beTA 10+0 mate", in: window)
            let match = try #require(row(item))
            #expect(!match.contains("1786") && !match.contains("1817"))
            #expect(row(second) == nil)
            try await press(window, match)
            try await press(window, "Analyze game")
            #expect(library.analyses[item.id]?.state == .queued)
            try await press(window, "Pause analysis")
            #expect(library.analyses[item.id]?.state == .paused)
            try await press(window, "Resume analysis")
            #expect(library.analyses[item.id]?.state == .queued)
            try await press(window, "Remove from queue")
            #expect(library.analyses[item.id]?.state == .idle)
            #expect(library.analyses[second.id] == nil)
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(row(item) != nil && row(second) == nil)
            try await enter("beta gambit", in: window)
            #expect(row(item) == nil && row(second) == nil)
            try await press(window, "Clear filters")
            #expect(row(item) != nil && row(second) != nil)
        }
    }

    @Test func gameSearchDropsCancelledWorkAndSeparatesHiddenOpenings() async throws {
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        func search(showNames: Bool) -> GameListSearch {
            GameListSearch(revision: 1, query: "barnes beta", color: .white, filter: "PGN",
                           showNames: showNames, chessnutEnabled: false)
        }
        let open = search(showNames: true)
        let hidden = search(showNames: false)
        #expect(open != hidden)
        #expect(try await open.matching(in: [item]).map(\.id) == [item.id])
        #expect(try await hidden.matching(in: [item]).isEmpty)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await open.matching(in: [item])
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func searchFindsTheLastGameWithoutScrollingAndTracksLibraryChanges() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let raw = (1...150).map { "[White \"Player\($0)\"]\n\n1.e4 e5 2.Nf3 1-0" }.joined(separator: "\n\n")
        let games = PGN.parse(Data(raw.utf8)).games.map { LibraryGame(game: $0, side: .white, imported: .distantPast) }
        library.confirmImport(games)
        try #require(library.games.count == 150)
        let last = try #require(library.games.last)
        try await mounted(GamesView(library: library, sync: .constant(SyncRequests())), library: library) { window in
            try await enter(last.name(.white), in: window)
            #expect(controls(window).keys.contains { $0.hasPrefix(last.title) })
            library.remove(last)
            try await waitForSearch(window)
            #expect(controls(window)["Clear filters"] != nil)
            library.confirmImport([last])
            try await waitForSearch(window)
            #expect(controls(window).keys.contains { $0.hasPrefix(last.title) })
        }
    }

    @Test func openingsFromMovesAppearInProviderAndMaiaRowsWithoutPGNTags() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let raw = """
        [Site "https://www.chess.com/game/live/123456"]
        [White "Alpha"]
        [Black "Beta"]

        1.d4 d5 2.c4 1-0

        [Site "https://lichess.org/Abcd1234"]
        [White "Delta"]
        [Black "Echo"]

        1.c4 d5 2.d4 0-1
        """
        let games = PGN.parse(Data(raw.utf8)).games.map { LibraryGame(game: $0, side: .white, imported: .now) }
        try #require(games.map(\.source) == ["Chess.com", "Lichess"])
        library.confirmImport(games)
        let line = try LabLine(start: Position(), moves: games[0].game.moves)
        let maia = try LibraryGame.sparring(line: line, plies: line.moves.count, side: .black,
            opponent: "Maia", level: 1200, coached: false, assisted: false, ending: .resigned, id: UUID(),
            started: Date.now.addingTimeInterval(-60), finished: .now)
        try library.saveSparring(maia)
        try await mounted(GamesView(library: library, sync: .constant(SyncRequests())), library: library) { window in
            window.setContentSize(NSSize(width: 780, height: 540))
            try await enter("D06 gambit", in: window)
            let rows = controls(window).keys
            for item in games + [maia] {
                #expect(rows.contains { $0.hasPrefix(item.title) && $0.contains("D06 · Queen's Gambit") })
            }
        }
    }

    @Test func openingSearchRespectsPausedPracticeAndCustomStarts() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let raw = """
        [White "Alpha"]
        [Opening "Source alias"]
        [ECO "E99"]

        1.h4 1-0

        [White "Other"]
        [Opening "Source alias"]
        [ECO "E99"]
        [FEN "7k/8/8/8/8/8/P7/K7 w - - 0 1"]

        1.a3 1-0
        """
        let games = PGN.parse(Data(raw.utf8)).games.map { LibraryGame(game: $0, side: .white, imported: .distantPast) }
        try #require(games.count == 2)
        library.confirmImport(games)
        try await mounted(GamesView(library: library, sync: .constant(SyncRequests())), library: library) { window in
            for term in ["kadas", "alias", "E99"] {
                try await enter(term, in: window)
                #expect(controls(window).keys.contains { $0.hasPrefix("Alpha") && $0.contains("Kádas") })
                #expect(!controls(window).keys.contains { $0.hasPrefix("Other") })
            }
            try #require(library.edit { $0.start(items: [.game(games[0].id, 0)], minutes: 0) })
            try #require(!library.showsOpeningNames)
            let host = try #require(window.contentView)
            for term in ["kadas", "alias", "E99"] {
                try await enter(term, in: window)
                #expect(controls(window)["Clear filters"] != nil)
            }
            #expect(labels(host).contains("Openings hidden during practice"))
            try await press(window, "Clear filters")
            #expect(!controls(window).keys.contains { $0.contains("Kádas") })
            // Both known and unnamed games get the same notice.
            for game in games {
                let row = try #require(controls(window).keys.first { $0.hasPrefix(game.title) })
                for action in [row, "Game report"] {
                    try await press(window, action)
                    let detail = labels(host)
                    #expect(detail.contains("Opening hidden"))
                    #expect(!detail.contains("Show threats"))
                    #expect(!detail.contains { $0.contains("Kádas") || $0.contains("Source alias") || $0.contains("E99") })
                }
                try #require(try await key(window, "\u{1b}", code: 53))
            }
            try #require(library.finishPracticeSet())
            await refresh(window)
            #expect(!labels(host).contains("Openings hidden during practice"))
            #expect(controls(window).keys.contains { $0.contains("Kádas") })
        }
    }

    @Test(arguments: [ReportsView.Section.reports, .openings])
    func oneOpeningNoticePerProgressList(section: ReportsView.Section) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let now = Date.now
        let finish = """
        [EndDate "\(now.formatted(.iso8601.year().month().day()).replacingOccurrences(of: "-", with: "."))"]
        [EndTime "\(now.formatted(.iso8601.time(includingFractionalSeconds: false)))"]
        [Timezone "UTC"]
        """
        let raw = """
        [White "Alpha"]
        [Black "Beta"]
        \(finish)

        1.d4 d5 2.c4 1-0

        [White "Alpha"]
        [Black "Gamma"]
        \(finish)

        1.d4 f5 0-1
        """
        let games = PGN.parse(Data(raw.utf8)).games.map { LibraryGame(game: $0, side: .white, imported: now) }
        try #require(games.count == 2)
        library.confirmImport(games)
        try #require(library.edit { $0.start(items: [.game(games[0].id, 0)], minutes: 0) })
        try await mounted(ReportsView(library: library, section: section), library: library) { window in
            let host = try #require(window.contentView)
            // A scroll area can expose the same button through both its children
            // and hit testing on multiple subviews. Count distinct on-screen frames.
            @MainActor func names(_ view: NSView, seen: inout [String: Set<NSRect>]) -> [String] {
                var elements = view.accessibilityChildren() ?? []
                if view === host { elements += host.visibleControls(named: "Opening hidden") }
                if view.enclosingScrollView != nil {
                    let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
                    let point = window.convertPoint(toScreen: view.convert(center, to: nil))
                    if let hit = host.accessibilityHitTest(point) { elements.append(hit) }
                }
                var result = [String]()
                for child in elements {
                    let element = child as AnyObject
                    if let label = element.accessibilityLabel?() {
                        if let frame = element.accessibilityFrame?() {
                            if seen[label, default: []].insert(frame).inserted { result.append(label) }
                        } else {
                            result.append(label)
                        }
                    }
                    if element.accessibilityRole?() == .staticText, let value: String = element.accessibilityValue?() {
                        result.append(value)
                    }
                }
                for subview in view.subviews { result += names(subview, seen: &seen) }
                return result
            }
            @MainActor func rows(showingNames: Bool) async throws -> [String] {
                let values = try games.map { game in
                    showingNames ? try #require(game.game.openingName) : "vs. \(game.opponent)"
                }
                var labels: [String] = []
                for _ in 0..<100 {
                    await refresh(window)
                    var seen: [String: Set<NSRect>] = [:]
                    labels = names(host, seen: &seen)
                    if values.allSatisfy({ target in labels.contains { $0.contains(target) } }) { return labels }
                    try await Task.sleep(for: .milliseconds(15))
                }
                Issue.record("Missing game rows \(values) in \(labels)")
                return labels
            }
            if section == .openings {
                for _ in 0..<100 {
                    if whyNotControl("Show games (2)", in: host) != nil { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                let button = try #require(whyNotControl("Show games (2)", in: host))
                try #require(button.accessibilityPerformPress?() == true)
            }
            // An unchecked period shows the games immediately, without a count-button press.
            let hidden = try await rows(showingNames: false)
            #expect(hidden.filter { $0 == "Opening hidden" }.count == 1)
            #expect(!hidden.contains { $0.contains("D06") || $0.contains("Queen's Gambit") ||
                                       $0.contains("A80") || $0.contains("Dutch Defense") })
            try #require(library.finishPracticeSet())
            let restored = try await rows(showingNames: true)
            #expect(!restored.contains("Opening hidden"))
        }
    }

    @Test func waitingReviewOpensTheSavedPositionAndBecomesPlayableAfterConfirmation() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let card = Exercise.game(item.id, 2)
        library.confirmImport([item], analyze: false)
        try #require(library.edit { $0.scheduleReview(card, days: 1, now: .distantPast) })
        let due = try #require(library.practice.dueDate(card))
        let saved = StartView(library: library, sync: .constant(SyncRequests()), manual: true, training: .constant(false),
                              page: .constant(.train), focus: .constant(.saved), startCoordinates: { _ in })
            .workspaceHost(WorkspaceNavigation())
        try await mounted(saved, library: library) { window in
            let host = try #require(window.contentView)
            let waiting = "1 waiting for a confirmed answer"
            try await host.waitForUI { whyNotControl(waiting, in: host) != nil }
            try await press(window, waiting)
            try await host.waitForUI { accessiblePracticeText(host).contains("Not analyzed yet") }
            #expect(whyNotControl("Review saved decisions", in: host) == nil)
            try await press(window, "Open in game")
            try await host.waitForUI { whyNotControl("Back to Practice", in: host) != nil }
            #expect(whyNotControl("e5, Black Pawn", in: host) != nil)
            #expect(whyNotControl("g2, White Pawn", in: host) != nil)
            try await press(window, "Back to Practice")
            try await host.waitForUI { whyNotControl(waiting, in: host) != nil }
            if whyNotControl("Open in game", in: host) == nil { try await press(window, waiting) }

            var job = GameAnalysis(item)
            let unclear = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4"],
                                     verdict: "Inconclusive", detail: "", stable: false)
            try job.record(.init(assessment: unclear, engine: "Fixture", checked: .now), at: 2, in: item)
            library.checkpoint([job])
            try await host.waitForUI { accessiblePracticeText(host).contains("Stockfish didn’t settle on one best move") }
            #expect(whyNotControl("Review saved decisions", in: host) == nil)
            let confirmed = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4", "d8h4"],
                                       verdict: "Miss", detail: "", stable: true, grade: .miss,
                                       witness: .init(discovery: "e2e4", best: ["e2e4"], played: ["g2g4"]))
            try job.record(.init(assessment: confirmed, engine: "Fixture", checked: .now), at: 2, in: item)
            library.checkpoint([job])
            try await host.waitForUI { whyNotControl("Review saved decisions", in: host) != nil }
            #expect(whyNotControl(waiting, in: host) == nil)
            #expect(library.practice.dueDate(card) == due && library.practice.attempts.isEmpty)
        }
    }

    @Test func latestGameTriesMovesInReviewAndReturnsToTheFork() async throws {
        let (library, _) = try gameWithSavedMiss()
        let today = StartView(library: library, sync: .constant(SyncRequests()), manual: false, training: .constant(false),
                              page: .constant(.today), focus: .constant(.games), startCoordinates: { _ in })
            .workspaceHost(WorkspaceNavigation())
        try await mounted(today, library: library) { window in
            let host = try #require(window.contentView)
            window.setContentSize(NSSize(width: 780, height: 542))
            window.alphaValue = 0.01
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            try await host.pressSquare("f2", dragTo: "f3")
            try await host.pressSquare("e7", dragTo: "e5")
            #expect(whyNotControl("Review game", in: host) != nil)
            let variation = "Variation, move 2, White, Nc3"
            try await host.pressSquare("b1", dragTo: "c3")
            try await host.waitForUI { whyNotControl(variation, in: host)?.isAccessibilitySelected?() == true }
            #expect(try analysisEnabled(in: host))
            #expect(whyNotControl("c3, White Knight", in: host) != nil)
            try await press(window, "Back to Today")
            try await host.waitForUI { whyNotControl("Review game", in: host) != nil }
            #expect(whyNotControl("b1, White Knight", in: host) != nil)
            #expect(whyNotControl("e5, Black Pawn", in: host) != nil)

            try await press(window, "Review game")
            try await host.waitForUI { whyNotControl("Back to Today", in: host) != nil }
            #expect(whyNotControl(variation, in: host) == nil)
            #expect(try !analysisEnabled(in: host))
            #expect(whyNotControl("e5, Black Pawn", in: host) != nil)
            try #require(try await key(window, "\u{1b}", code: 53))

            let seed = LabExercise(source: .study("Fixture"), line: try LabLine(start:
                Position(fen: "8/k1P5/2K5/8/8/8/8/8 w - - 0 1")), goal: .win, evidence: EndgameTables.catalog)
            try #require(library.startLab(seed))
            await refresh(window)
            try await host.pressSquare("b1", dragTo: "c3")
            #expect(whyNotControl("Review game", in: host) != nil)
            #expect(whyNotControl("b1, White Knight", in: host) != nil)
            try await host.pressSquare("g2", dragTo: "g4")
            #expect(whyNotControl("g4, White Pawn", in: host) != nil)
            #expect(whyNotControl("Engine", in: host) == nil)
        }
    }

    @Test func replayCountsAsExposureOnlyAfterNavigating() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .now)
        library.confirmImport([item])
        try await mounted(RecentBoard(item: item, library: library), library: library) { window in
            #expect(library.practice.mixedViews?.isEmpty != false)
            try #require(try await key(window, "\u{f703}", code: 124))
            try #require(try await key(window, "\u{f703}", code: 124))
            try #require(try await key(window, "\u{f702}", code: 123))
            #expect(library.practice.mixedViews?.map(\.exercise) == [.game(item.id, 0), .game(item.id, 2)])
            #expect(library.practice.attempts.isEmpty)
        }
    }

    @Test func calendarDatesStaySearchableAcrossLocales() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let raw = #"[Date "2026.12.21"]"# + "\n" + pgn
        let game = try #require(PGN.parse(Data(raw.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        let day = Date(timeIntervalSince1970: 1_797_811_200)
        #expect(item.date == day.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)))
        library.confirmImport([item])
        try await mounted(GamesView(library: library, sync: .constant(SyncRequests())), library: library) { window in
            try await enter("2026.12.21", in: window)
            #expect(controls(window).keys.contains { $0.hasPrefix(item.title) && $0.contains(item.date) })
        }
        let partial = raw.replacingOccurrences(of: "2026.12.21", with: "2026.12.??")
        let undated = try #require(PGN.parse(Data(partial.utf8)).games.first)
        #expect(LibraryGame(game: undated, side: .white, imported: .distantPast).date == "2026.12.??")
    }

    @Test func blindRetryRemovesTheReportNameFromAccessibility() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        var job = GameAnalysis(item)
        let assessment = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["f2f3"],
                                    verdict: "Miss", detail: "", stable: true, grade: .miss,
                                    witness: SearchWitness(discovery: "e2e4", best: ["e2e4"], played: ["f2f3"]),
                                    scores: MatchedScores(earlyBest: 1100, earlyPlayed: 800, best: 1100, played: 800, agreed: true))
        try job.record(.init(assessment: assessment, engine: "Fixture", checked: .now), at: 0, in: item)
        library.checkpoint([job])
        try await mounted(GamesView(library: library, sync: .constant(SyncRequests())), library: library) { window in
            let row = try #require(controls(window).keys.first { $0.hasPrefix(item.title) })
            #expect(row.contains("1 key moment") && !row.contains("moves screened"))
        }
        try await mounted(GameReview(item: item, library: library, back: {}), library: library) { window in
            let host = try #require(window.contentView)
            try await press(window, "Game report")
            #expect(labels(host).contains { $0.contains("A00 · Barnes Opening: Fool's Mate") })
            try await press(window, "Learn from mistakes (1)")
            await refresh(window)
            let retry = labels(host)
            #expect(retry.contains("e2, White Pawn"))
            #expect(retry.contains("UNSCORED REVIEW"))
            #expect(!retry.contains { $0.contains("Key moments") || $0.contains("Solution") })
            #expect(!retry.contains { $0.contains("Barnes") || $0.contains("A00") || $0.contains("Alpha") })
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(labels(host).contains { $0.contains("A00 · Barnes Opening: Fool's Mate") })
            #expect(library.practice.attempts.isEmpty)
        }
    }

    private func boardFrame(in host: NSView) throws -> NSRect {
        let h1 = try #require(whyNotControl("h1", in: host)?.accessibilityFrame?())
        let a8 = try #require(whyNotControl("a8", in: host)?.accessibilityFrame?())
        return h1.union(a8)
    }

    private func replayFrames(in host: NSView) throws -> [NSRect] {
        try ["Start", "Back", "Forward", "End"].map { title in
            try #require(whyNotControl(title, in: host)?.accessibilityFrame?(), "Missing \(title)")
        }
    }

    private func analysisEnabled(in host: NSView) throws -> Bool {
        let toggle = try #require(whyNotControl("Engine", in: host))
        let value: String? = toggle.accessibilityValue?()
        try #require(value == "On" || value == "Off")
        return value == "On"
    }

    private func gameWithSavedMiss() throws -> (Library, LibraryGame) {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        let assessment = Assessment(best: "e2e4", bestLine: ["e2e4", "g8f6"], playedLine: ["g2g4", "d8h4"],
                                    verdict: "Miss", detail: "Check the diagonal", stable: true, grade: .miss)
        var job = GameAnalysis(item)
        try job.record(.init(assessment: assessment, engine: "Fixture", checked: .now), at: 2, in: item)
        library.checkpoint([job])
        return (library, item)
    }

    @Test func repertoireSchedulesTheChosenAlternativeWithoutChangingTheGame() async throws {
        let (library, item) = try gameWithSavedMiss()
        let review = GameReview(item: item, library: library, startPly: 3, back: {})
        try await mounted(review.workspaceHost(WorkspaceNavigation()), library: library) { window in
            let host = try #require(window.contentView)
            window.alphaValue = 0.01
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            try await host.waitForUI { whyNotControl("Try another response", in: host) != nil }
            #expect(whyNotControl("Save g4 to repertoire", in: host) == nil)
            try await press(window, "Try another response")
            try await host.pressSquare("e2", dragTo: "e4")
            try await host.waitForUI { whyNotControl("Variation, move 2, White, e4", in: host) != nil }
            try await host.waitForUI { whyNotControl("Save e4 to repertoire", in: host) != nil }
            try await press(window, "Save e4 to repertoire")
            let coverage = OpeningCoverage(games: library.games, analyses: library.analyses, practice: library.practice,
                                           pool: MaterialPool(item), side: .white, days: nil)
            #expect(coverage.due().compactMap { $0.prepared?.uci } == ["e2e4"])
            #expect(library.games.first?.game.moves[2].uci == "g2g4")
            #expect(library.practice.attempts.isEmpty)
        }
    }

    private func mountedWithStockfish(_ view: some View, library: Library, evaluationBar: Bool = false,
                                      run: (NSWindow, LocalEngine) async throws -> Void) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(evaluationBar, forKey: "evaluationBar")
        let engine = LocalEngine(preferences: defaults)
        let path = try #require(ProcessInfo.processInfo.environment["STOCKFISH_PATH"])
        try await engine.connect(URL(fileURLWithPath: path))
        defer { engine.disconnect() }
        let board = view.environment(OnlinePlay(defaults: defaults))
        try await mounted(board, library: library, storage: defaults, engine: engine) { window in
            try await run(window, engine)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func reviewSwitchCancelsStockfishAndRestartsAtTheNewMove() async throws {
        let (library, item) = try gameWithSavedMiss()
        let version = try #require(library.analysisVersion(for: item.id))
        let review = GameReview(item: item, library: library, startPly: 2, back: {})
        try await mountedWithStockfish(review, library: library) { window, engine in
            engine.interactive.preset = .max
            let host = try #require(window.contentView)
            @MainActor func candidates() -> [String] {
                labels(host).filter { $0.hasPrefix("White evaluation ") && $0.contains(", ") }
            }
            try await press(window, "Engine")
            try await host.waitForUI { engine.interactiveAnalysisActive && !candidates().isEmpty }
            try await press(window, "Engine")
            try await host.waitForUI { !engine.interactiveAnalysisActive && candidates().isEmpty }

            try #require(try await key(window, "\u{f703}", code: 124))
            engine.interactive = AnalysisProfile(.quick, interactive: true)
            try await press(window, "Engine")
            try await host.waitForUI {
                !engine.interactiveAnalysisActive && candidates().contains("White evaluation −M1, Qh4#")
            }
            #expect(library.analysisVersion(for: item.id) == version)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil), arguments: [true, false])
    func hidingEngineLinesKeepsEvaluationAndReplayOnTheBoard(review: Bool) async throws {
        let (library, item) = try gameWithSavedMiss()
        let session = try AnalysisSession(AnalysisBoard(reviewing: item.game, ply: 2))
        let view = Group {
            if review { GameReview(item: item, library: library, startPly: 2, back: {}) }
            else { AnalysisBoardView(session: session, library: library) }
        }
        try await mountedWithStockfish(view, library: library, evaluationBar: true) { window, engine in
            engine.interactive = AnalysisProfile(.quick, interactive: true)
            let host = try #require(window.contentView)
            @MainActor func hasLines() -> Bool {
                !host.visibleControls { $0.hasPrefix("White evaluation ") && $0.contains(", ") }.isEmpty
            }
            if review { try await press(window, "Engine") }
            try await host.waitForUI { !engine.interactiveAnalysisActive && hasLines() }
            let board = try boardFrame(in: host)
            let buttons = try replayFrames(in: host)
            #expect(buttons.allSatisfy { $0.maxY <= board.minY })
            try await press(window, "Hide engine lines")
            #expect(!hasLines())
            #expect(labels(host).contains { $0.hasPrefix("White evaluation ") && !$0.contains(", ") })
            #expect(try boardFrame(in: host) == board)
            #expect(try replayFrames(in: host) == buttons)

            // With the lines still hidden, 2.g4 gives Black mate in one.
            try await press(window, "Forward")
            try await host.waitForUI { labels(host).contains("White evaluation −M1") }
            #expect(!hasLines())
            let mate = "White evaluation −M1, Qh4#"
            #expect(!labels(host).contains(mate))
            let afterMove = try replayFrames(in: host)
            try await press(window, "Show engine lines")
            try await host.waitForUI { !host.visibleControls(named: mate).isEmpty }
            #expect(try boardFrame(in: host) == board)
            #expect(try replayFrames(in: host) == afterMove)
        }
    }

    @Test func escapeReturnsFromReportPreviewsBeforeClosingTheGame() async throws {
        let (library, item) = try gameWithSavedMiss()
        var closed = false
        let review = GameReview(item: item, library: library, startPly: 3) { closed = true }
        try await mounted(review, library: library) { window in
            let host = try #require(window.contentView)
            try await press(window, "Game report")
            try await press(window, "Best, e4 Nf6")
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(!closed && whyNotControl("g4, White Pawn", in: host) != nil)
            try await select("Decisions", in: window)
            let second = try #require(host.visibleControls { $0.hasPrefix("2.") && $0.contains("Compare moves") }.first)
            try #require(second.accessibilityPerformPress?() == true)
            try await host.waitForUI { whyNotControl("Back to All decisions", in: host) != nil }
            #expect(whyNotControl("g2, White Pawn", in: host) != nil)
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(!closed && whyNotControl("g4, White Pawn", in: host) != nil)
            #expect(whyNotControl("Back to All decisions", in: host) == nil)
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(closed)
        }
    }

    @Test func reportAndAnalysisPreserveTheSelectedMove() async throws {
        let (library, item) = try gameWithSavedMiss()
        let version = try #require(library.analysisVersion(for: item.id))
        try await mounted(GameReview(item: item, library: library, back: {}), library: library) { window in
            let host = try #require(window.contentView)
            try await press(window, "Next alternative (1)")
            #expect(controls(window).keys.contains { $0.hasPrefix("g4, White Pawn") })
            let disclosure = try #require(library.practice.measurements?.reveals.last)
            #expect(disclosure.exercise == .game(item.id, 2))
            #expect(disclosure.board == item.game.positions[2].practiceKey)

            try await press(window, "Game report")
            #expect(controls(window)["Connect Stockfish to fill gaps"] != nil)
            try await select("Time use", in: window)
            #expect(controls(window)["Your expected score"] == nil)
            try await select("Decisions", in: window)
            #expect(controls(window)["Connect Stockfish to compare moves"] != nil)
            try await press(window, "Move list")
            #expect(whyNotControl("g4, White Pawn", in: host) != nil)
            let frame = try boardFrame(in: host)
            #expect(try !analysisEnabled(in: host))
            try await press(window, "Engine")
            #expect(try analysisEnabled(in: host))
            #expect(try boardFrame(in: host) == frame)
            try #require(try await key(window, "\u{f702}", code: 123))
            #expect(whyNotControl("g2, White Pawn", in: host) != nil)
            try #require(try await key(window, "\u{f703}", code: 124))
            try await press(window, "Engine")
            #expect(try !analysisEnabled(in: host))
            #expect(try boardFrame(in: host) == frame)
            #expect(whyNotControl("g4, White Pawn", in: host) != nil)
            try #require(try await key(window, "\u{f703}", code: 124))
            #expect(controls(window)["e1, White King, checkmate"] != nil)
            #expect(library.analysisVersion(for: item.id) == version)
            #expect(library.practice.attempts.isEmpty)
        }
    }

    @Test func switchingOnFromSavedLineUsesTheVisiblePosition() async throws {
        let (library, item) = try gameWithSavedMiss()
        try await mounted(GameReview(item: item, library: library, startPly: 3, back: {}), library: library) { window in
            let host = try #require(window.contentView)
            let frame = try boardFrame(in: host)
            let best = try #require(whyNotControl("Best, e4 Nf6", in: host))
            try #require(best.accessibilityPerformPress?() == true)
            try await host.waitForUI { whyNotControl("e4, White Pawn", in: host) != nil }
            try #require(try await key(window, "\u{f703}", code: 124))
            try await press(window, "Engine")
            #expect(try boardFrame(in: host) == frame)
            #expect(whyNotControl("f6, Black Knight", in: host) != nil)
            #expect(whyNotControl("Variation, move 2, Black, Nf6", in: host) != nil)
            try #require(try pressReplayArrow(NSLeftArrowFunctionKey, in: window, modifiers: .command))
            await refresh(window)
            try #require(try await key(window, "\u{f703}", code: 124))
            #expect(whyNotControl("g4, White Pawn", in: host) != nil)
            #expect(whyNotControl("e2, White Pawn", in: host) != nil)
        }
    }

    @Test func reviewContinuesAfterResignationAndHidesTemporaryLinesDuringPractice() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.e4 e5 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        try await mounted(GameReview(item: item, library: library, startPly: 2, back: {}), library: library) { window in
            let host = try #require(window.contentView)
            window.setContentSize(NSSize(width: 860, height: 570))
            window.alphaValue = 0.01
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            let frame = try boardFrame(in: host)
            try await host.pressSquare("g1", dragTo: "f3")
            let variation = "Variation, move 2, White, Nf3"
            try await host.waitForUI { whyNotControl(variation, in: host) != nil }
            try #require(try await key(window, "\u{f702}", code: 123))
            #expect(whyNotControl("g1, White Knight", in: host) != nil)
            try #require(try await key(window, "\u{f703}", code: 124))
            #expect(whyNotControl("f3, White Knight", in: host) != nil)
            #expect(try boardFrame(in: host) == frame)

            try #require(library.edit { $0.start(items: [.game(item.id, 0)], minutes: 0) })
            try await host.waitForUI { whyNotControl("g1, White Knight", in: host) != nil }
            #expect(whyNotControl(variation, in: host) == nil)
            #expect(whyNotControl("Engine", in: host) == nil)
            #expect(try await !key(window, "\u{f703}", code: 124))

            try #require(library.edit { $0.finish() })
            try await host.waitForUI { whyNotControl("Engine", in: host) != nil }
            #expect(try !analysisEnabled(in: host))
            try await host.pressSquare("b1", dragTo: "c3")
            #expect(try analysisEnabled(in: host))
        }
    }

    @Test func reviewDragBranchesTemporarilyAndForwardFollowsTheGame() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        library.confirmImport([item])
        try await mounted(GamesView(library: library, sync: .constant(SyncRequests())), library: library) { window in
            let host = try #require(window.contentView)
            window.alphaValue = 0.01
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            let row = try #require(controls(window).keys.first { $0.hasPrefix(item.title) })
            try await press(window, row)
            let frame = try boardFrame(in: host)
            try #require(try await key(window, "\u{f703}", code: 124))
            try await host.pressSquare("e7", dragTo: "e5")
            #expect(controls(window)["e5, Black Pawn"] != nil)
            #expect(try !analysisEnabled(in: host))

            let buttons = try replayFrames(in: host)
            // Trying 2.Nc3 starts analysis. Switching it off keeps the board and line.
            let variation = "Variation, move 2, White, Nc3"
            try await host.pressSquare("b1", dragTo: "c3")
            try await host.waitForUI { whyNotControl(variation, in: host) != nil }
            #expect(try analysisEnabled(in: host))
            #expect(try boardFrame(in: host) == frame)
            #expect(try replayFrames(in: host) == buttons)
            #expect(controls(window)["c3, White Knight"] != nil)
            try expectBottom(.black, in: controls(window))
            try await press(window, "Engine")
            #expect(try !analysisEnabled(in: host))
            #expect(try boardFrame(in: host) == frame)
            #expect(controls(window)["c3, White Knight"] != nil)
            #expect(whyNotControl(variation, in: host)?.isAccessibilitySelected?() == true)

            try #require(try await key(window, "\u{f702}", code: 123))
            #expect(controls(window)["b1, White Knight"] != nil)
            try #require(try await key(window, "\u{f703}", code: 124))
            #expect(controls(window)["g4, White Pawn"] != nil)
            #expect(whyNotControl("Move 2, white, g4, Clock 0:09:47", in: host) != nil)
            let branch = try #require(whyNotControl(variation, in: host))
            try #require(branch.accessibilityPerformPress?() == true)
            try await host.waitForUI { whyNotControl("c3, White Knight", in: host) != nil }
            #expect(try boardFrame(in: host) == frame)
            try await host.pressSquare("b8", dragTo: "c6")
            #expect(controls(window)["c6, Black Knight"] != nil)
            #expect(whyNotControl("Back to fork", in: host) != nil)
            try #require(try pressReplayArrow(NSLeftArrowFunctionKey, in: window, modifiers: .command))
            await refresh(window)
            #expect(controls(window)["b1, White Knight"] != nil)
            #expect(controls(window)["b8, Black Knight"] != nil)
            let reply = try #require(whyNotControl("Variation, move 2, Black, Nc6", in: host))
            try #require(reply.accessibilityPerformPress?() == true)
            try await host.waitForUI { whyNotControl("c6, Black Knight", in: host) != nil }
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(controls(window)["g2, White Pawn"] != nil)
            #expect(controls(window)["e5, Black Pawn"] != nil)
            #expect(controls(window)["b1, White Knight"] != nil)
            #expect(whyNotControl(variation, in: host) != nil)
            #expect(try boardFrame(in: host) == frame)

            // A new deviation from the recorded game respects the switch too.
            try await host.pressSquare("d2", dragTo: "d4")
            #expect(controls(window)["d4, White Pawn"] != nil)
            #expect(try !analysisEnabled(in: host))
            try #require(try await key(window, "\u{1b}", code: 53))

            // Send repeats without a layout pass between events.
            for (arrow, count, target) in [(NSLeftArrowFunctionKey, 2, "f2, White Pawn"),
                                           (NSRightArrowFunctionKey, 4, "e1, White King, checkmate")] {
                for _ in 0..<count { try #require(try pressReplayArrow(arrow, in: window, isRepeat: true)) }
                await refresh(window)
                #expect(controls(window)[target] != nil)
            }
            try expectBottom(.black, in: controls(window))
            try await press(window, "Back to Games")
            try await press(window, row)
            try await host.waitForUI { whyNotControl("Move 2, white, g4, Clock 0:09:47", in: host) != nil }
            #expect(whyNotControl(variation, in: host) == nil)
            #expect(try !analysisEnabled(in: host))
            try await host.pressSquare("d2", dragTo: "d4")
            #expect(try analysisEnabled(in: host))
            #expect(library.games.first?.game.moves == game.moves)
            #expect(library.practice.attempts.isEmpty && library.practice.studies.isEmpty)
        }
    }

    @Test func saveReviewLineKeepsTheContinuationAndMergesAtTheGameFork() async throws {
        let (library, item) = try gameWithSavedMiss()
        let decision = Exercise.game(item.id, 2)
        try #require(library.edit { $0.scheduleReview(decision, days: 7) })
        let due = try #require(library.practice.dueDate(decision))
        let version = try #require(library.analysisVersion(for: item.id))
        let review = GameReview(item: item, library: library, startPly: 2, backTitle: "Today", back: {})
            .workspaceHost(WorkspaceNavigation())
        try await mounted(review, library: library) { window in
            let host = try #require(window.contentView)
            window.setContentSize(NSSize(width: 780, height: 542))
            window.alphaValue = 0.01
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            let save = "Save line to Studies"
            let first = "Variation, move 2, White, Nc3"
            let reply = "Variation, move 2, Black, Nc6"
            let second = "Variation, move 2, White, d4"
            #expect(whyNotControl(save, in: host) == nil)
            let board = try boardFrame(in: host)
            try await host.pressSquare("b1", dragTo: "c3")
            try await host.pressSquare("b8", dragTo: "c6")
            try #require(try await key(window, "\u{f702}", code: 123))
            #expect(try boardFrame(in: host) == board)
            #expect(!host.visibleControls(named: save).isEmpty)
            // Click the rendered button. On macOS 15 an accessibility press right
            // after a drag can start a save that SwiftUI then cancels.
            try await host.clickControl(save)
            try await host.waitForUI { whyNotControl("Back to game", in: host) != nil }
            var saved = try #require(library.practice.studies.first)
            #expect(saved.source == decision)
            #expect(saved.path == ["b1c3"])
            #expect(saved.mainLine == ["b1c3", "b8c6"])
            #expect(whyNotControl("c3, White Knight", in: host) != nil)
            #expect(whyNotControl("b8, Black Knight", in: host) != nil)
            saved.note = "Keep this knight here."
            try #require(library.saveStudy(saved))
            // Flush the study update before dispatching Escape to the new workspace.
            await refresh(window)
            try #require(try await key(window, "\u{1b}", code: 53))
            try await host.waitForUI { whyNotControl(first, in: host)?.isAccessibilitySelected?() == true }
            #expect(whyNotControl(reply, in: host) != nil)
            try await press(window, "Back to fork")
            // Wait for the old study link to leave the hierarchy before creating the next one.
            try await host.waitForUI { whyNotControl(save, in: host) == nil }
            try await host.pressSquare("d2", dragTo: "d4")
            try await host.waitForUI {
                whyNotControl(second, in: host)?.isAccessibilitySelected?() == true &&
                    whyNotControl(save, in: host)?.isAccessibilityEnabled?() == true
            }
            try await host.clickControl(save)
            try await host.waitForUI {
                library.practice.studies.first?.path == ["d2d4"] && whyNotControl("Back to game", in: host) != nil
            }
            #expect(library.practice.studies.count == 1)
            var merged = try #require(library.practice.studies.first)
            #expect(merged.id == saved.id)
            #expect(merged.path == ["d2d4"])
            #expect(merged.mainLine == saved.mainLine)
            merged.go(["b1c3"])
            #expect(merged.note == saved.note)
            try await press(window, "Back to game")
            try await host.waitForUI { whyNotControl(second, in: host)?.isAccessibilitySelected?() == true }
            #expect(whyNotControl(reply, in: host) != nil)
            #expect(library.games.first?.game.raw == item.game.raw)
            #expect(library.analysisVersion(for: item.id) == version)
            #expect(library.practice.attempts.isEmpty)
            #expect(library.practice.dueDate(decision) == due)
        }
    }

    @Test func scheduleReviewLineKeepsTheWholeSelectedVariationAndItsDates() async throws {
        let (library, item) = try gameWithSavedMiss()
        let review = GameReview(item: item, library: library, startPly: 2, back: {})
        try await mounted(review, library: library) { window in
            let host = try #require(window.contentView)
            let action = "Schedule this line"
            #expect(whyNotControl(action, in: host) == nil)
            try await play("b1", to: "c3", in: window)
            try await play("b8", to: "c6", in: window)
            try await play("d2", to: "d4", in: window)
            try #require(try await key(window, "\u{f702}", code: 123))
            try #require(try await key(window, "\u{f702}", code: 123))
            try await press(window, action)
            let saved = try #require(library.practice.studies.first)
            #expect(saved.path == ["b1c3"])
            #expect(saved.mainLine == ["b1c3", "b8c6", "d2d4"])
            let cards = try #require(library.practice.studyCards)
            #expect(cards.map(\.decision.answers) == [["b1c3"], ["d2d4"]])
            try await press(window, action)
            #expect(library.practice.studyCards == cards)
            #expect(library.games.first?.game.raw == item.game.raw)
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(whyNotControl(action, in: host) == nil)
        }
    }

    enum PracticeAction: CaseIterable { case practice, punish, dispute, removeGame }

    @Test(arguments: PracticeAction.allCases)
    func gamePracticeControlsSurviveUnrelatedAnalysisSaves(_ action: PracticeAction) async throws {
        let (library, item) = try gameWithSavedMiss()
        var job = try #require(library.analyses[item.id])
        let source = try #require(job.results[2])
        func line(_ move: String, runner: String) -> EpisodeLine {
            EpisodeLine(moves: [move], earlier: [move], proof: .unique([.engine(gap: 400, runner: [runner])]))
        }
        let pair = MistakeEpisode(id: UUID(), gameID: item.id, ply: 2, prevention: line("e2e4", runner: "g2g4"),
                                  punishment: line("d8h4", runner: "b8c6"), effect: .full, consequence: "Checkmate",
                                  exact: false, checked: .now, engine: "Fixture", sourceDate: source.checked)
        try job.recordEpisode(EpisodeCheck(episode: pair), at: 2, in: item)
        library.checkpoint([job])
        let game = try #require(PGN.parse(Data("1.d4 d5 2.c4 e6 3.Nc3 Nf6 4.Bg5 Be7 1-0".utf8)).games.first)
        let other = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([other])
        let review = GameReview(item: item, library: library, startPly: 3, back: {})
            .workspaceHost(WorkspaceNavigation())
        try await mounted(review, library: library) { window in
            let host = try #require(window.contentView)
            window.setContentSize(NSSize(width: 1210, height: 1080))
            let practice = "Practice this game (1)"
            let punish = "Punish my mistakes"
            try await host.waitForUI { whyNotControl(practice, in: host) != nil && whyNotControl(punish, in: host) != nil }
            var background = GameAnalysis(other)
            for ply in other.playerPlies {
                let move = game.moves[ply].uci
                let result = Assessment(best: move, bestLine: [move], playedLine: [move],
                                        verdict: "Sound", detail: "", stable: true, grade: .sound)
                try background.record(.init(assessment: result, engine: "Fixture", checked: .now), at: ply, in: other)
                library.checkpoint([background])
                // Check the first layout after each save, before a replacement plan can arrive.
                host.refreshHost()
                try #require(whyNotControl(practice, in: host) != nil)
                try #require(whyNotControl(punish, in: host) != nil)
            }
            switch action {
            case .practice, .punish:
                try await press(window, action == .practice ? practice : punish)
                #expect(library.practice.active?.current == (action == .practice ? pair.prevent : pair.punish))
            case .dispute:
                // The same game's plan stays visible until its replacement arrives.
                library.edit { $0.toggleFinding(.material, at: pair.prevent) }
                host.refreshHost()
                try #require(whyNotControl(punish, in: host) != nil)
                try await press(window, practice)
                #expect(library.practice.active == nil)
                try await host.waitForUI { whyNotControl(practice, in: host) == nil && whyNotControl(punish, in: host) == nil }
            case .removeGame:
                library.remove(item)
            }
            host.refreshHost()
            #expect(whyNotControl(practice, in: host) == nil)
            #expect(whyNotControl(punish, in: host) == nil)
        }
    }

    @Test func gamePracticeReturnsToTheDecisionAndKeepsFeedbackSeparateFromSparring() async throws {
        let (library, item) = try gameWithSavedMiss()
        let assessment = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4", "d8h4"],
                                    verdict: "Miss", detail: "", stable: true, grade: .miss,
                                    witness: SearchWitness(discovery: "e2e4", best: ["e2e4"], played: ["g2g4", "d8h4"]),
                                    scores: MatchedScores(earlyBest: 1100, earlyPlayed: 800, best: 1100, played: 800, agreed: true))
        var job = GameAnalysis(item)
        try job.record(.init(assessment: assessment, engine: "Fixture", checked: .now), at: 2, in: item)
        library.checkpoint([job])
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "sparring.maia")
        defaults.set(ReplaySpeed.off.rawValue, forKey: "replaySpeed")
        let review = GameReview(item: item, library: library, startPly: 3, backTitle: "Games", back: {})
            .workspaceHost(WorkspaceNavigation())
        try await mounted(review, library: library, storage: defaults) { window in
            let host = try #require(window.contentView)
            window.setContentSize(NSSize(width: 1210, height: 1080))
            let start = "Practice this game (1)"
            let spar = "Play this out against Maia"
            try await host.waitForUI { whyNotControl(start, in: host) != nil }
            try await press(window, "Best, e4")
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(whyNotControl("g4, White Pawn", in: host) != nil)
            try await press(window, start)
            try await host.waitForUI { whyNotControl("e2, White Pawn", in: host) != nil && !library.showsOpeningNames }
            #expect(!accessiblePracticeText(host).contains("Alpha"))
            #expect(!host.hasMoreMenu && whyNotControl(spar, in: host) == nil)
            try await play("e2", to: "e4", in: window)
            try await host.waitForUI { host.hasMoreMenu }
            #expect(whyNotControl(spar, in: host) == nil)
            let attempts = library.practice.attempts
            #expect(attempts.map(\.score) == [.sound])
            try await host.chooseMore(spar)
            try await host.waitForUI { whyNotControl("Back to feedback", in: host) != nil }
            #expect(whyNotControl("e2, White Pawn", in: host) != nil)
            #expect(whyNotControl("g2, White Pawn", in: host) != nil)
            #expect(!defaults.bool(forKey: "sparring.maia"))
            try #require(try await key(window, "\u{1b}", code: 53))
            try await host.waitForUI { host.hasMoreMenu && whyNotControl("e4, White Pawn", in: host) != nil }
            #expect(library.practice.attempts == attempts)
            try #require(library.finishPracticeSet())
            try await host.waitForUI { whyNotControl("g4, White Pawn", in: host) != nil }
            #expect(library.practice.attempts == attempts)
        }
    }

    @Test func oversizedReviewLineLeavesTheStudyUntouched() throws {
        let (library, item) = try gameWithSavedMiss()
        var tree = try AnalysisBoard(reviewing: item.game, ply: 0)
        // Separate short knight cycles with pawn moves to avoid an automatic draw.
        let cycle = ["g1f3", "g8f6", "f3g1", "f6g8"]
        var moves = [String]()
        for (index, file) in "abcdehabc".enumerated() {
            for _ in 0..<3 { moves += cycle }
            moves += index < 6 ? ["\(file)2\(file)3", "\(file)7\(file)6"] : ["\(file)3\(file)4", "\(file)6\(file)5"]
        }
        try tree.openVariation(moves + cycle.prefix(2))
        try #require(library.saveStudy(try library.reviewStudy(item, variation: tree)))
        let saved = library.practice.studies
        tree.goBack(to: 0)
        try tree.openVariation(moves + cycle.prefix(3))
        #expect(throws: StorageError.self) { try library.reviewStudy(item, variation: tree) }
        #expect(library.practice.studies == saved)
    }

    @Test func forwardKeepsTheRecordedMoveVisibleAboveATallFork() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let pgn = "1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 4.Ba4 Nf6 5.O-O Be7 6.Re1 b5 7.Bb3 d6 8.c3 O-O 1-0"
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        library.confirmImport([item])
        let review = GameReview(item: item, library: library, startPly: 6, back: {})
        try await mounted(review, library: library) { window in
            let host = try #require(window.contentView)
            window.setContentSize(NSSize(width: 780, height: 542))
            window.alphaValue = 0.01
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            // Make the turn taller than the list without relying on engine line lengths.
            for file in "abcdgh" {
                for rank in [3, 4] {
                    try await host.pressSquare("\(file)2", dragTo: "\(file)\(rank)")
                    try #require(whyNotControl("Back to fork", in: host) != nil)
                    try #require(try pressReplayArrow(NSLeftArrowFunctionKey, in: window, modifiers: .command))
                    await refresh(window)
                }
            }
            try #require(try await key(window, "\u{f703}", code: 124))
            try await host.waitForUI {
                host.visibleControls(named: "Move 4, white, Ba4").first?.isAccessibilitySelected?() == true
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOCKFISH_PATH"] != nil))
    func analyzeFitsFiveLinesAndFourBranchesAtMinimumSize() async throws {
        let library = Library()
        library.useTemporaryLibrary()

        var tree = try AnalysisBoard()
        try tree.openVariation(["e2e4"])
        for reply in ["e7e5", "c7c5", "e7e6", "d7d5", "c7c6"] {
            tree.goBack(to: 1)
            try tree.openVariation([reply])
        }
        try tree.openVariation(["g1f3", "d7d5", "e4d5"])
        tree.select(tree.mainLine)
        let analyze = AnalysisBoardView(session: AnalysisSession(tree), library: library)
        try await mountedWithStockfish(analyze, library: library) { window, engine in
            engine.interactive.lines = 5
            let host = try #require(window.contentView)
            // The 860 × 570 window also holds the navigation rail and status bar.
            window.setContentSize(NSSize(width: 780, height: 542))
            try await host.waitForUI {
                host.visibleControls { $0.hasPrefix("White evaluation ") }.count == 5
            }
            #expect(!host.visibleControls(named: "Move 1, White, e4").isEmpty)
            #expect(!host.visibleControls(named: "Move 3, White, exd5").isEmpty)
            #expect(!host.visibleControls(named: "Show threats").isEmpty)
        }
    }

    @Test(arguments: [true, false])
    func analysisEndFollowsTheRecordedGameOrPreferredLine(linked: Bool) async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        var tree = try linked ? AnalysisBoard(reviewing: game, ply: 2)
                              : AnalysisBoard(game: game, ply: 0, continuation: game.moves.map(\.uci))
        tree.goBack(to: 2)
        try tree.openVariation(["b1c3", "b8c6"])
        let session = AnalysisSession(tree)
        let view = AnalysisBoardView(session: session, library: library)
        try await mounted(view, library: library) { window in
            let host = try #require(window.contentView)
            let board = try boardFrame(in: host)
            if linked {
                let buttons = try replayFrames(in: host)
                try await press(window, "Back to fork")
                #expect(try replayFrames(in: host) == buttons)
                #expect(session.tree.position == game.positions[2])
                try await press(window, "Variation, move 2, White, Nc3")
            }
            try await press(window, "End")
            let expected = linked ? ["1.f3", "e5", "2.g4", "Qh4#"] : ["1.f3", "e5", "2.Nc3", "Nc6"]
            #expect(session.tree.notation == expected)
            try await press(window, "Start")
            #expect(session.tree.ply == 0)
            try await press(window, "End")
            #expect(session.tree.notation == expected)
            #expect(try boardFrame(in: host) == board)
        }
    }

    @Test(arguments: [ReplaySpeed.slow, .off])
    func analyzeSteppingFromTheSidebarAndPuzzleFeedback(speed: ReplaySpeed) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(speed.rawValue, forKey: "replaySpeed")
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        func step(_ window: NSWindow, side: BoardPerspective) async throws {
            let host = try #require(window.contentView)
            for (back, square) in [(true, "e7, Black Pawn"), (false, "e5, Black Pawn")] {
                let old = host.replaySurface
                try #require(try await key(window, back ? "\u{f702}" : "\u{f703}", code: back ? 123 : 124))
                try host.expectSlide(replacing: old, speed: speed)
                #expect(whyNotControl(square, in: host) != nil)
                try expectBottom(side, in: controls(window))
            }
        }

        let analysis = try AnalysisSession(AnalysisBoard(game: game, ply: 0, continuation: ["f2f3", "e7e5"]))
        try await mounted(AnalysisBoardView(session: analysis, library: library), library: library, storage: defaults) { window in
            try await step(window, side: .white)
            #expect(analysis.tree.notation == ["1.f3", "e5"])
        }

        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        let exercise = Exercise.game(item.id, 1)
        library.confirmImport([item])
        try #require(library.edit { $0.start(items: [exercise], minutes: 0, games: [item]) })
        library.displayExercise(exercise, rate: 0)
        try #require(library.edit { $0.submit(game.moves[1], library: [item]) })
        let id = try #require(library.practice.answer?.id)
        let result = Assessment(best: "e7e5", bestLine: ["e7e5"], playedLine: ["e7e5"],
                                verdict: "Best", detail: "", stable: true, grade: .sound)
        try #require(library.edit { $0.record(result, for: id, library: [item]) })
        let session = try #require(library.practice.active)
        defaults.set(true, forKey: "evaluationBar")
        let practice = SessionView(library: library, session: session, close: {})
            .environment(OnlinePlay(defaults: defaults))
        try await mounted(practice, library: library, storage: defaults) { window in
            let host = try #require(window.contentView)
            // Keep the linked inspector accessible on macOS 15 and vary only
            // width so the board changes from height-limited to width-limited.
            window.setContentSize(NSSize(width: 1200, height: 820))
            try await host.waitForUI { host.hasMoreMenu }
            let frame = try boardFrame(in: host)
            try await host.chooseMore("Analyze from here")
            try await host.waitForUI { whyNotControl("Back to practice", in: host) != nil }
            #expect(try boardFrame(in: host) == frame)
            try await step(window, side: .black)
            try #require(try await key(window, "\u{1b}", code: 53))
            try await host.waitForUI { host.hasMoreMenu }
            #expect(try boardFrame(in: host) == frame)

            // Enter by playing a reply on a width-limited board as well.
            window.setContentSize(NSSize(width: 860, height: 820))
            await refresh(window)
            let narrow = try boardFrame(in: host)
            try await play("b1", to: "c3", in: window)
            try await host.waitForUI { whyNotControl("Back to practice", in: host) != nil }
            #expect(whyNotControl("c3, White Knight", in: host) != nil)
            #expect(try boardFrame(in: host) == narrow)
            #expect(try replayFrames(in: host).allSatisfy { $0.minX > narrow.maxX })
            try expectBottom(.black, in: controls(window))
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(whyNotControl("b1, White Knight", in: host) != nil)
            #expect(try boardFrame(in: host) == narrow)
            #expect(library.practice.attempts.map(\.id) == [id])
        }
    }

    @Test func emptyLibraryCanExploreWithoutCreatingAGame() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        try await mounted(GamesView(library: library, sync: .constant(SyncRequests())), library: library) { window in
            let host = try #require(window.contentView)
            #expect(labels(host).contains("Add games"))
            try await press(window, "Analysis board")
            try expectBottom(.white, in: controls(window))
            try await press(window, "Flip")
            try expectBottom(.black, in: controls(window))
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(controls(window)["Analysis board"] != nil)
            #expect(library.games.isEmpty && library.practice.attempts.isEmpty)
        }
    }
}
