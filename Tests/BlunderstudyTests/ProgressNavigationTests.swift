import AppKit
import SwiftUI
import Testing
@testable import TrainerCore
@testable import Blunderstudy

@Suite(.serialized) @MainActor
struct ProgressNavigationTests {
    @Test func recapComparisonRefreshesAfterReviewingTheLaterGame() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let feedback = Date.now.addingTimeInterval(-86_400)
        let profile = AnalysisProfile(.quick)
        let budgets = [40_000, 120_000]

        func synced(_ moves: String, id: Int, end: Date) throws -> LibraryGame {
            let link = "https://www.chess.com/game/live/\(id)"
            let text = """
            [Link "\(link)"]
            [White "Student"]
            [Black "Opponent"]
            [TimeControl "600+5"]

            \(moves) 1-0
            """
            var game = try #require(PGN.parse(Data(text.utf8)).games.first)
            let epoch = Int(end.timeIntervalSince1970)
            let archive = ChessArchiveRecord(url: link, uuid: nil, white: .init(username: "Student", result: "win"),
                black: .init(username: "Opponent", result: "resigned"), rules: "chess", time_control: "600+5",
                rated: true, time_class: "rapid", end_time: epoch, start_time: epoch - 600, fen: nil,
                status: nil, game_status: nil)
            game.archive = archive
            game.sync = SyncLink(archive: archive, raw: game.raw, received: end, hasFile: false)
            return LibraryGame(game: game, side: .white, imported: end)
        }
        func analysis(_ game: LibraryGame, ply: Int, sound: Bool) throws -> GameAnalysis {
            var job = GameAnalysis(game)
            let played = game.game.moves[ply].uci
            let best = sound ? played : "c1d2"
            let result = Assessment(best: best, bestLine: [best], playedLine: [played], verdict: "", detail: "",
                stable: true, grade: sound ? .sound : .miss, material: MaterialReview([], .clear, ""),
                witness: SearchWitness(discovery: best, best: [best], played: [played]),
                searchProfile: profile, comparisonBudgets: budgets)
            try job.record(.init(assessment: result, engine: "Fixture", checked: game.imported), at: ply, in: game)
            return job
        }

        let first = try synced("1.d4 e6 2.c4 Bb4+ 3.Qd2", id: 1, end: feedback.addingTimeInterval(-3600))
        let later = try synced("1.d4 e6 2.c4 d5 3.e3 Bb4+ 4.Qd2", id: 2, end: feedback.addingTimeInterval(3600))
        library.confirmImport([first, later])
        let original = try analysis(first, ply: 4, sound: false)
        library.checkpoint([original, try analysis(later, ply: 6, sound: false)])
        let attempt = Attempt(id: UUID(), exercise: .game(first.id, 4), submitted: feedback, uci: "d1d2",
                              san: "Qd2", assessment: original.results[4]?.assessment)
        var session = DailySession(minutes: 5, count: 1, samples: false, seed: 1)
        session.finished = true
        session.results = [DailyResult(kind: .decision, due: false, reason: "", seconds: 9, completed: true,
                                       review: .attempt(attempt.id, nil))]
        try #require(library.edit {
            $0.daily = session
            $0.attempts = [attempt]
            $0.skillBaselines = [SkillBaseline(pool: MaterialPool(first), skills: [.skill(.check)],
                source: .personal(attempt.exercise, attempt.id), feedback: feedback, policy: SkillBaseline.method,
                detector: MaterialReview.version, rules: ReviewedMove.rulesVersion, engine: "Fixture",
                profile: profile, budgets: budgets, games: [first.id])]
        })
        let workspace = WorkspaceNavigation()
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1040, height: 700),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: LaterDecisionLink(library: library, session: session)
            .frame(maxWidth: .infinity, maxHeight: .infinity).workspaceHost(workspace)
            .environment(LocalEngine()).environment(library).environment(\.accessibilityEnabled, true))
        window.contentView = host
        defer { window.contentView = nil }
        func press(_ label: String) async throws {
            try await host.waitForUI { whyNotControl(label, in: host) != nil }
            try #require(whyNotControl(label, in: host)?.accessibilityPerformPress?() == true)
        }
        try await press("Compare a later game")
        try await host.waitForUI { accessiblePracticeText(host).contains("Sound replies in 0 of 1") }
        try await press("Later game")
        try await host.waitForUI { whyNotControl("Back to Comparison", in: host) != nil }
        library.checkpoint([try analysis(later, ply: 6, sound: true)])
        try await press("Back to Comparison")
        try await host.waitForUI { accessiblePracticeText(host).contains("Sound replies in 1 of 1") }
        try await press("Later game")
        try await host.waitForUI { whyNotControl("Back to Comparison", in: host) != nil }
        try #require(library.edit { $0.toggleFinding(.skill(.check), at: .game(later.id, 6)) })
        try await press("Back to Comparison")
        try await host.waitForUI { accessiblePracticeText(host).contains("This comparison is no longer available.") }
        #expect(whyNotControl("Later game", in: host) == nil)
        try await press("Back to Session summary")
        try await host.waitForUI { workspace.isEmpty }
        #expect(whyNotControl("Compare a later game", in: host) == nil)
    }

    @Test(arguments: [false, true])
    func delayedPuzzleResultsKeepDashboardSelection(openReport: Bool) async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library()
        await library.open(file: folder.appendingPathComponent("library.sqlite"))
        _ = try importTimedGame(into: library)
        let workspace = WorkspaceNavigation()
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"))
        var page = ProgressPage(library: library, store: store)
        var gate: CheckedContinuation<Void, Never>?
        var returned = false
        page.hasExampleResults = { _ in
            await withCheckedContinuation { gate = $0 }
            returned = true
            return true
        }
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: page.workspaceHost(workspace)
            .environment(LocalEngine()).environment(library).environment(\.accessibilityEnabled, true))
        window.contentView = host
        defer { gate?.resume(); window.contentView = nil }
        let report = "Full report for attacked pieces"
        try await host.waitForUI { gate != nil && whyNotControl(report, in: host) != nil }
        if openReport {
            try #require(whyNotControl(report, in: host)?.accessibilityPerformPress?() == true)
            try await host.waitForUI { whyNotControl("Back to Dashboard", in: host) != nil }
        } else {
            let option = try #require(host.visibleControls { $0.hasPrefix("Uncertain ·") }.first)
            try #require(option.accessibilityPerformPress?() == true)
            host.refreshHost()
            await Task.yield()
        }
        gate?.resume()
        gate = nil
        try await host.waitForUI { returned }
        await Task.yield()
        host.refreshHost()
        if openReport {
            #expect(!workspace.isEmpty)
            try #require(whyNotControl("Back to Dashboard", in: host)?.accessibilityPerformPress?() == true)
        }
        try await host.waitForUI { workspace.isEmpty && whyNotControl(report, in: host) != nil }
        #expect(whyNotControl("Dashboard", in: host)?.isAccessibilitySelected?() == true)
    }

    @Test func opponentRepliesOpenHistoryInsteadOfPersonalReports() async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let game = try importTimedGame(into: library)
        let result = Assessment(best: "d8h4", bestLine: ["d8h4"], playedLine: ["d8h4"],
                                verdict: "Best", detail: "", stable: true, grade: .sound)
        let answer = Attempt(id: UUID(), exercise: .punish(game.id, 2), submitted: .now,
                             uci: "d8h4", san: "Qh4#", assessment: result)
        try #require(library.edit { $0.attempts = [answer] })
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 960, height: 660),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ProgressPage(library: library)
            .environment(LocalEngine()).environment(library).environment(\.accessibilityEnabled, true))
        window.contentView = host
        defer { window.contentView = nil }
        try await host.waitForUI { whyNotControl("Practice history", in: host)?.isAccessibilitySelected?() == true }
    }

    @Test func oneUnfamiliarAttemptOpensTrainingReviewWithoutGames() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library()
        await library.open(file: folder.appendingPathComponent("library.sqlite"))
        let store = ReferencePuzzleStore(file: folder.appendingPathComponent("puzzles"), includeStarters: true)
        let history = try ReferenceExposure(games: [], practice: Practice())
        let visit = try #require(try await store.invite(nil, focus: nil, excluding: history,
            source: .lichess, range: 1000...1600))
        try #require(try await store.playExample(visit, at: 0, move: nil) == .missed)
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ProgressPage(library: library, store: store)
            .environment(LocalEngine()).environment(library).environment(\.accessibilityEnabled, true))
        host.sizingOptions = []
        window.contentView = host
        // The scores live in a lazy grid inside the report's scroll area.
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        let tally = "\(visit.skill.rawValue), 0 of 1 solved"
        // Short labels such as Pin fit between the standard hit-test columns.
        func showsTally() -> Bool {
            for y in stride(from: CGFloat(4), to: host.bounds.height, by: 8) {
                let point = window.convertPoint(toScreen: host.convert(CGPoint(x: 44, y: y), to: nil))
                if let hit = host.accessibilityHitTest(point) as AnyObject?, hit.accessibilityLabel?() == tally { return true }
            }
            return whyNotControl(tally, in: host) != nil
        }
        try await host.waitForUI { whyNotControl("Reports", in: host)?.isAccessibilitySelected?() == true }
        try await host.waitForUI { showsTally() }
        try #require(whyNotControl("Practice history", in: host)?.accessibilityPerformPress?() == true)
        try await host.waitForUI { whyNotControl("Training review", in: host) != nil }
        try #require(whyNotControl("Training review", in: host)?.accessibilityPerformPress?() == true)
        try await host.waitForUI { showsTally() }
        try #require(whyNotControl("Open Dashboard", in: host)?.accessibilityPerformPress?() == true)
        try await host.waitForUI { whyNotControl("Import games…", in: host) != nil }
        #expect(library.games.isEmpty && library.practice.attempts.isEmpty)
    }

    @Test(arguments: [BoardPerspective.white, .black])
    func openingGamesShowGradesOnlyForOurMoves(side: BoardPerspective) throws {
        let game = try #require(PGN.parse(Data("[Result \"0-1\"]\n\n1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        let item = LibraryGame(game: game, side: side, imported: .distantPast)
        let moment = GameMoment(item: item, ply: 0)
        let result = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["f2f3"],
                                verdict: "", detail: "", stable: true, grade: .miss,
                                scores: MatchedScores(earlyBest: 1100, earlyPlayed: 800, best: 1100, played: 800, agreed: true))
        let review = ReviewedMove(assessment: result, engine: "Fixture", checked: .now)
        var job = GameAnalysis(item)
        if side == .white { try job.record(review, at: 0, in: item) }
        else { try job.recordReply(review, at: 0, in: item) }
        let analyses = [item.id: job]
        try #require(moment.grade(in: analyses) == .miss)
        #expect(moment.openingResult(in: analyses) == (side == .white ? "miss" : "0-1"))
        #expect(moment.openingResult(in: [:]) == "0-1")
    }

    @Test(arguments: [false, true])
    func progressLinks(withGames: Bool) async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        if withGames {
            let pgn = """
            [White "Alpha"]
            [Black "Beta"]
            [Result "0-1"]

            1.f3 e5 2.g4 Qh4# 0-1
            """
            let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
            library.confirmImport([LibraryGame(game: game, side: .white, imported: .distantPast)])
        }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspace = WorkspaceNavigation()
        var openedLab = false
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 760, height: 510),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: withGames ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: ProgressPage(library: library).workspaceHost(workspace)
            .environment(\.openLab, { openedLab = true })
            .defaultAppStorage(defaults).environment(LocalEngine(preferences: defaults)).environment(library).environment(\.accessibilityEnabled, true))
        window.contentView = host
        defer { window.contentView = nil }

        func find(_ label: String, in elements: [Any]) -> AnyObject? {
            for child in elements {
                let element = child as AnyObject
                if element.accessibilityLabel?() == label { return element }
                if element.accessibilityRole?() == .staticText {
                    let value: String? = element.accessibilityValue?()
                    if value == label { return element }
                }
                if let children = element.accessibilityChildren?(), let match = find(label, in: children) {
                    return match
                }
            }
            return nil
        }

        func require(_ label: String) async throws -> AnyObject {
            // Summaries load asynchronously from snapshots.
            for _ in 0..<100 {
                host.layoutSubtreeIfNeeded()
                if let element = find(label, in: host.accessibilityChildren() ?? []) { return element }
                // SwiftUI can expose buttons inside a scroll view only through hit testing.
                if let element = whyNotControl(label, in: host) { return element }
                // Scroll content exposes static text as a value, without a button label.
                for y in stride(from: CGFloat(4), to: host.bounds.height, by: 9) {
                    let point = window.convertPoint(toScreen: host.convert(CGPoint(x: 40, y: y), to: nil))
                    if let hit = host.accessibilityHitTest(point) as AnyObject?,
                       hit.accessibilityRole?() == .staticText,
                       let value: String = hit.accessibilityValue?(), value == label { return hit }
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw MissingElement(label: label)
        }

        func press(_ label: String) async throws {
            let element = try await require(label)
            try #require(element.accessibilityPerformPress?() == true, "Could not press \(label)")
            await Task.yield()
            host.layoutSubtreeIfNeeded()
        }

        func chooseReport(_ title: String) async throws {
            func reportsMenu(_ view: NSView) -> NSPopUpButton? {
                if let button = view as? NSPopUpButton, button.accessibilityTitle() == "More reports" {
                    return button
                }
                for child in view.subviews {
                    if let match = reportsMenu(child) { return match }
                }
                return nil
            }
            host.layoutSubtreeIfNeeded()
            let button = try #require(reportsMenu(host))
            let menu = try #require(button.menu)
            // SwiftUI builds this menu lazily. On macOS 15 it needs the native
            // tracking loop, so dismiss it as soon as AppKit has built the items.
            if #available(macOS 26, *) {
                menu.delegate?.menuWillOpen?(menu)
            } else {
                menu.perform(#selector(NSMenu.cancelTrackingWithoutAnimation), with: nil,
                             afterDelay: 0, inModes: [.eventTracking])
                button.performClick(nil)
            }
            defer {
                if #available(macOS 26, *) { menu.delegate?.menuDidClose?(menu) }
            }
            host.refreshHost()
            for _ in 0..<100 {
                host.layoutSubtreeIfNeeded()
                if let item = menu.item(withTitle: title) {
                    try #require(item.isEnabled)
                    menu.performActionForItem(at: menu.index(of: item))
                    await Task.yield()
                    host.layoutSubtreeIfNeeded()
                    return
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw MissingElement(label: title)
        }

        func select(_ label: String) async throws {
            try await host.waitForUI { host.segments(containing: label) != nil }
            try host.pressSegment(label)
            await Task.yield()
            host.layoutSubtreeIfNeeded()
        }

        #expect(ProgressTab.allCases.map(\.rawValue) == ["Dashboard", "Openings", "Skills", "Insights", "Practice history", "Reports"])
        if withGames {
            let item = try #require(library.games.first)
            try await press("Queue analysis for 1 game")
            #expect(library.analyses[item.id]?.pendingAnalysis(in: item) == item.playerPlies)
            library.setAnalysis(.idle, for: [item])
            try await press("Full report for attacked pieces")
            try await press("Queue 1 game")
            #expect(library.analyses[item.id]?.pendingAnalysis(in: item) == item.playerPlies)
            library.setAnalysis(.idle, for: [item])
            try await press("Coverage")
            try await press("Findings")
            try await press("Back to Dashboard")
        } else {
            // A new library starts with coverage and a route to import.
            _ = try await require("No completed games")
            _ = try await require("Import games…")
            try await press("Openings")
            _ = try await require("No completed games")
        }
        try await press("Insights")
        _ = try await require(withGames ? "No clock readings" : "No completed games")
        if withGames {
            try await select("Conversion")
            _ = try await require("No confirmed positions")
        }
        try await press("Practice history")
        try await select("Endgames")
        try await select("Includes estimates")
        try await select("Decisions")
        try await press("Reports")
        if withGames {
            _ = try await require("No games with a confirmed finish time in this period. Use All time to include games with a date only.")
            _ = try await require("Dashboard · All time")
            _ = try await require("Weekly training review")
            try await select("In later games")
            _ = try await require("In later games · Experimental")
            try await select("Practice")
            _ = try await require("No graded first tries in this period.")
            try await select("Training review")
            try await chooseReport("Transfer · Experimental")
            _ = try await require("Defense in later games")
            // The empty state should track the whole pane below the header,
            // even when the window is much wider than the message.
            for size in [window.frame.size, NSSize(width: 1423, height: 742)] {
                window.setContentSize(size)
                await Task.yield()
                let header = try await require("Only moves analyzed with the current attack detector count.")
                let message = try await require("Start with one defense")
                let top = try #require(header.accessibilityFrame?()).minY
                let title = try #require(message.accessibilityFrame?())
                // AppKit accessibility frames are in screen coordinates, with y increasing up.
                #expect(abs(title.midX - window.frame.midX) < 3)
                #expect(abs(title.midY - (top + window.frame.minY) / 2) < 30)
            }
            try await press("Back to Reports")
            _ = try await require("Previous period")
            #expect(find("Today", in: host.accessibilityChildren() ?? []) == nil)
            try await press("Previous period")
            try await press("Today")
            #expect(find("Today", in: host.accessibilityChildren() ?? []) == nil)
            try await select("Monthly")
            _ = try await require("Monthly training review")
            try await press("Previous period")
            try await press("Next period")
            #expect(find("Today", in: host.accessibilityChildren() ?? []) == nil)
            try await chooseReport("Confidence")
            try await select("All history")
        } else {
            try await press("Confidence")
        }
        try await select("Due returns")
        _ = try await require("Back to Reports")
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(window.performKeyEquivalent(with: escape))
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        #expect(workspace.isEmpty)

        if let game = library.games.first {
            try #require(library.edit { $0.start(items: [.game(game.id, 0)], minutes: 0) })
            try await press("Reports")
            _ = try await require("Reports hidden")
            #expect(find("Weekly training review", in: host.accessibilityChildren() ?? []) == nil)
            try await press("Openings")
            // Even a path with no opening name gets the same practice notice.
            _ = try await require("Starting position")
            _ = try await require("Opening hidden")
            _ = try await require("Resume practice")
            #expect(find("Repertoire", in: host.accessibilityChildren() ?? []) == nil)
            try #require(library.finishPracticeSet())
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            #expect(find("Opening hidden", in: host.accessibilityChildren() ?? []) == nil)

            var job = GameAnalysis(game)
            let result = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["f2f3"],
                                    verdict: "", detail: "", stable: true, grade: .miss)
            try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 0, in: game)

            // Synthetic scores give White a chance after 1…e5 and a missed reply on 2.g4.
            func miss(_ played: String, best: String, from: Int, to: Int) -> ReviewedMove {
                let scores = MatchedScores(earlyBest: from, earlyPlayed: to, best: from, played: to, agreed: true)
                let result = Assessment(best: best, bestLine: [best], playedLine: [played],
                                        verdict: "", detail: "", stable: true, grade: .miss,
                                        witness: SearchWitness(discovery: best, best: [best], played: [played]),
                                        scores: scores)
                return ReviewedMove(assessment: result, engine: "Fixture", checked: .now)
            }
            try job.recordReply(miss("e7e5", best: "d7d5", from: 1000, to: 300), at: 1, in: game)
            try job.record(miss("g2g4", best: "e2e4", from: 1700, to: 0), at: 2, in: game)
            library.checkpoint([job])
            try await press("Insights")
            try await select("Tactics")
            _ = try await require("Tactical awareness")
            func chance() -> AnyObject? {
                host.visibleControls { $0.contains("Review") && $0.contains("g4") }.first
            }
            try await host.waitForUI { chance() != nil }
            try #require(chance()?.accessibilityPerformPress?() == true)
            _ = try await require("e5, Black Pawn")
            _ = try await require("g2, White Pawn")
            try #require(window.performKeyEquivalent(with: escape))
            try await host.waitForUI { chance() != nil }
            #expect(workspace.isEmpty)

            window.setContentSize(NSSize(width: 760, height: 840))
            try await select("Opening stats")
            _ = try await require("Opening performance")
            _ = try await require("Review Beta, Undated, After 2… Qh4#, Ended in opening, Loss")
            func explore() -> AnyObject? {
                host.visibleControls { $0.hasPrefix("Explore ") && $0.contains("as White") }.first
            }
            #expect(explore() == nil)
            #expect(!host.visibleControls { $0.hasPrefix("White total across openings, 1 game, score") }.isEmpty)
            let family = try #require(host.visibleControls {
                $0.contains("as White, 1 game, score")
            }.first)
            try #require(family.accessibilityPerformPress?() == true)
            try await host.waitForUI { explore() != nil }
            try #require(explore()?.accessibilityPerformPress?() == true)
            _ = try await require("Your openings")
            // The last known position in this short game is Fool's Mate itself.
            _ = try await require("h4, Black Queen")
            _ = try await require("1 game here")
            try #require(window.performKeyEquivalent(with: escape))
            try await host.waitForUI { explore() != nil }
            #expect(workspace.isEmpty)

            // The same miss can leave White better, equal or worse in these synthetic reviews.
            var games = [LibraryGame](), reviews = [GameAnalysis]()
            for (opponent, reply, score) in [("Gamma", "g5", 1200), ("Delta", "Nf3", 1000), ("Epsilon", "gxf5", 800)] {
                let opening = """
                [White "Alpha"]
                [Black "\(opponent)"]
                \(insightFinish(daysAgo: 5))
                [Result "1-0"]

                1.e4 b5 2.d3 h5 3.g4 f5 4.e5 Nc6 5.\(reply) 1-0
                """
                let replay = try #require(PGN.parse(Data(opening.utf8)).games.first)
                let item = LibraryGame(game: replay, side: .white, imported: .distantPast)
                var openingJob = GameAnalysis(item)
                try openingJob.record(miss("e4e5", best: "g4f5", from: 1900, to: score), at: 6, in: item)
                games.append(item)
                reviews.append(openingJob)
            }
            library.confirmImport(games)
            library.checkpoint(reviews)
            window.setContentSize(NSSize(width: 760, height: 1000))
            func summary() -> AnyObject? {
                host.visibleControls {
                    $0.contains("as White,") && $0.contains("3 evaluated after the opening, 1 better, 1 equal, 1 worse") &&
                        $0.contains("missed 3 of 3 graded opening choices")
                }.first
            }
            try await host.waitForUI { summary() != nil }
            try #require(summary()?.accessibilityPerformPress?() == true)
            _ = try await require("Review Delta, \(games[1].date), After 4. e5, Equal, Win")
            _ = try await require("Review Epsilon, \(games[2].date), After 4. e5, Worse, Win")

            // Once the details are below the fold, pressing the same row must reveal them again.
            window.setContentSize(NSSize(width: 760, height: 510))
            let recurring = "Review before 4. e5 · missed in 3 games"
            try await host.waitForUI { summary() != nil && host.visibleControls(named: recurring).isEmpty }
            try #require(summary()?.accessibilityPerformPress?() == true)
            try await host.waitForUI { !host.visibleControls(named: recurring).isEmpty }
            window.setContentSize(NSSize(width: 760, height: 1000))
            try await press("Review Gamma, \(games[0].date), After 4. e5, Better, Win")
            _ = try await require("e5, White Pawn")
            _ = try await require("b8, Black Knight")
            try await press("Back to Insights")
            try await host.waitForUI { explore() != nil }
            try await select("Compare")
            _ = try await require("Miss rate")
            func sampled() -> AnyObject? {
                host.visibleControls { $0.hasPrefix("Review 4. e5 against Gamma") }.first
            }
            try await host.waitForUI { sampled() != nil }
            try #require(sampled()?.accessibilityPerformPress?() == true)
            _ = try await require("e5, White Pawn")
            try #require(window.performKeyEquivalent(with: escape))
            try await host.waitForUI { workspace.isEmpty && host.segments(containing: "Game flow") != nil }
            try await select("Game flow")
            let transition = "Review Opening after 4. e5 against Gamma, Better"
            _ = try await require(transition)
            #expect(!host.visibleControls { $0.hasPrefix("White total across openings,") }.isEmpty)
            try await select("Lost edges")
            try await host.waitForUI { host.visibleControls(named: transition).isEmpty }
            try await select("Games")
            try await press(transition)
            _ = try await require("b8, Black Knight")
            _ = try await require("e5, White Pawn")
            try await press("Back to Insights")
            try await host.waitForUI { workspace.isEmpty && host.segments(containing: "Lost edges") != nil }
            try await press("Skills")
            try await press("Explore decisions")
            _ = try await require("Decision patterns")
            _ = try await require("Not enough analyzed games yet.")
        } else {
            // Import into the previously empty library and follow the only graded choice.
            let item = try importTimedGame(into: library)
            window.setContentSize(NSSize(width: 1140, height: 760))
            try await press("Insights")
            _ = try await require("Time management")
            func example(_ time: String = "4:55 left") -> AnyObject? {
                host.visibleControls { $0.contains("Review") && $0.contains("g4") && $0.contains(time) }.first
            }
            try await select("Time spent")
            try await host.waitForUI { example("8 s spent") != nil }
            try await select("Time left")
            try await host.waitForUI { example() != nil }
            try #require(example()?.accessibilityPerformPress?() == true)
            _ = try await require("g4, White Pawn")
            try await press("Back to Insights")
            try await host.waitForUI { example() != nil }
            try await select("Conversion")
            _ = try await require("First losing positions")
            func position() -> AnyObject? {
                host.visibleControls { $0.contains("Review before 2. g4") && $0.contains("4:55 left") }.first
            }
            try await host.waitForUI { position() != nil }
            try #require(position()?.accessibilityPerformPress?() == true)
            _ = try await require("g2, White Pawn")
            try await press("Back to Insights")
            try await host.waitForUI { position() != nil }
            try #require(library.edit { $0.start(items: [.game(item.id, 2)], minutes: 0) })
            _ = try await require("Insights hidden")
            #expect(position() == nil && example() == nil)
            #expect(host.segments(containing: "Opening stats") == nil)
            #expect(host.segments(containing: "Compare") == nil)
            try await press("Skills")
            _ = try await require("Skills hidden")
            #expect(find("Explore decisions", in: host.accessibilityChildren() ?? []) == nil)
            #expect(host.visibleControls { $0.contains("g4") }.isEmpty)
            try await press("Dashboard")
            _ = try await require("Move details hidden")
            #expect(whyNotControl("Both sides", in: host) == nil)
            #expect(whyNotControl("Full report for attacked pieces", in: host) == nil)
            try await press("Practice history")
            _ = try await require("Practice history hidden")
            #expect(host.segments(containing: "Endgames") == nil)
            let endgame = try Position(fen: "k7/8/PK6/8/8/8/8/8 b - - 0 1")
            let seed = LabExercise(source: .study("Hidden source"), line: try LabLine(start: endgame),
                                   goal: .draw, evidence: EndgameTables.catalog)
            try #require(library.startLab(seed))
            let paused = library.practice
            _ = try await require("Resume practice")
            try await press("Resume endgame")
            #expect(openedLab && library.practice == paused)
            try #require(library.finishPracticeSet())
            try await host.waitForUI { whyNotControl("Resume practice", in: host) == nil }
            _ = try await require("Practice history hidden")
            _ = try await require("Resume endgame")
            #expect(whyNotControl("Resume practice", in: host) == nil)
        }
    }

    private func importTimedGame(into library: Library) throws -> LibraryGame {
        let pgn = """
        [White "Alpha"]
        [Black "Beta"]
        [TimeControl "300+0"]
        [Result "0-1"]

        1.f3 {[%clk 0:04:55]} e5 {[%clk 0:04:51]} 2.g4 {[%clk 0:04:47]} Qh4# {[%clk 0:04:45]} 0-1
        """
        let game = try #require(PGN.parse(Data(pgn.utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        var job = GameAnalysis(item)
        let result = Assessment(best: "e2e4", bestLine: ["e2e4"], playedLine: ["g2g4"],
                                verdict: "", detail: "", stable: true, grade: .miss,
                                scores: MatchedScores(earlyBest: 80, earlyPlayed: 0, best: 80, played: 0, agreed: true))
        try job.record(.init(assessment: result, engine: "Fixture", checked: .now), at: 2, in: item)
        library.checkpoint([job])
        return item
    }

    private struct MissingElement: Error { let label: String }
}
