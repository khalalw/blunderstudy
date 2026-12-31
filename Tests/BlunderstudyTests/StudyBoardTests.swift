import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

/// Exercise the SwiftUI turn mounts with synthetic sensor readings. The
/// connection callback is deliberately empty, so discovery never starts.
@Suite(.serialized) @MainActor
struct StudyBoardTests {
    private struct Today: View {
        let library: Library

        var body: some View {
            if let session = library.practice.daily {
                TodayPractice(library: library, session: session, close: {})
            }
        }
    }

    private func mounted(_ view: some View, run: (TrainingBoard, NSWindow) async throws -> Void) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let board = TrainingBoard(defaults: defaults, delay: .zero, connect: { _ in }, now: { 0 })
        board.select(true)
        let host = BoardEventHost(rootView: view.environment(\.trainingBoard, board)
            .environment(\.scenePhase, .active).environment(\.accessibilityEnabled, true).defaultAppStorage(defaults))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 900, height: 600),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            defaults.removePersistentDomain(forName: suite)
        }
        host.layoutSubtreeIfNeeded()
        try #require(board.owner != nil)
        try await run(board, window)
    }

    private func reading(_ position: Position, _ orientation: BoardPerspective = .white) throws -> ChessnutPlacement {
        try #require(ChessnutPlacement(pieces: Array(position.pieces))).oriented(orientation)
    }

    private func blackReview(reply: String) throws -> Library {
        let library = Library()
        library.useTemporaryLibrary()
        var study = try Study.importing("1.e4 \(reply) *", metadata: LabMetadata(title: "Study \(reply)"))
        study.go(["e2e4"])
        study.note = "Reply with \(reply)"
        let drill = try StudyDrill(study: study, item: nil, side: .black, start: study.path, lines: [study.mainLine])
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill))
        try #require(library.beginStudyReviews(minutes: 5))
        return library
    }

    private func midLineReview() throws -> Library {
        let library = Library()
        library.useTemporaryLibrary()
        var study = try Study.importing("1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 {Question the bishop.} (3...Nf6) (3...Bc5) *",
                                        metadata: .init(title: "Ruy Lopez"))
        study.repertoireSide = .black
        let start = Array(study.mainLine.dropLast())
        let drill = try StudyDrill(study: study, item: nil, side: .black, start: start,
                                   lines: study.children(of: start).map(\.id))
        let past = Date.now.addingTimeInterval(-90000)
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill, now: past))
        try #require(library.beginStudyReviews(minutes: 5, now: past))
        let initial = try #require(library.practice.daily)
        try #require(library.answerStudy(try #require(library.studyPrompt), move: nil, session: initial, now: past))
        try #require(library.advanceToday(initial, seconds: 1, finish: true, now: past))
        try #require(library.endToday(try #require(library.practice.daily)))
        try #require(library.beginStudyReviews(minutes: 5, group: .due))
        return library
    }

    @Test func standaloneReviewUsesTheChapterPathAndOffersEverySavedReply() async throws {
        let library = try midLineReview()
        let session = try #require(library.practice.daily)
        let prompt = try #require(library.studyPrompt)
        #expect(prompt.history.isEmpty && session.isScheduledReview)
        let miss = try #require(prompt.position.parse("d6"))
        try #require(library.answerStudy(prompt, move: miss, session: session))
        try await mounted(Today(library: library)) { _, window in
            let host = try #require(window.contentView)
            try await host.waitForUI { accessiblePracticeText(host).contains("Retry") }
            let feedback = accessiblePracticeText(host)
            #expect(feedback.contains("Off the saved line at move 3") && feedback.contains("Ruy Lopez"))
            #expect(feedback.contains("1.e4 e5 2.Nf3 Nc6 3.Bb5") && feedback.contains("3…d6"))
            #expect(feedback.contains("3…a6 or 3…Nf6") && feedback.contains("Due "))
            #expect(feedback.contains("A different move can still be good chess.") && !feedback.contains("Recall only"))
            #expect(!feedback.contains("Earlier moves") && !feedback.contains("3…Bc5"))
            let more = try #require(whyNotControl("1 more reply", in: host))
            try #require(more.accessibilityPerformPress?() == true)
            try await host.waitForUI { accessiblePracticeText(host).contains("3…Bc5") }
        }
    }

    enum Assistance { case reveal, showAfterHint, moveAfterHint }

    @Test(arguments: [Assistance.reveal, .showAfterHint, .moveAfterHint])
    func midLineReviewKeepsTheChapterHiddenUntilTheAnswer(_ action: Assistance) async throws {
        let library = try midLineReview()
        let hinted = action != .reveal
        if hinted { try #require(library.edit { $0.daily?.studiesOnly = false }) }
        let prompt = try #require(library.studyPrompt)
        try #require(prompt.history.isEmpty && library.practice.daily?.isScheduledReview == true)
        try await mounted(Today(library: library)) { board, window in
            board.select(false)
            let host = try #require(window.contentView)
            @MainActor func checkHidden() {
                let text = accessiblePracticeText(host)
                for spoiler in ["Ruy Lopez", "1.e4", "3.Bb5", "Saved", "3…", "more reply",
                                "Question the bishop", "Open study", "Earlier moves"] {
                    #expect(!text.contains(spoiler))
                }
            }
            let label = hinted ? "Hint · counts as a miss" : "Reveal · counts as a miss"
            try await host.waitForUI { whyNotControl(label, in: host) != nil }
            checkHidden()
            let button = try #require(whyNotControl(label, in: host))
            try #require(button.accessibilityPerformPress?() == true)
            try await host.waitForUI { library.practice.daily?.studyAnswered == true }
            let graded = try #require(library.practice.studyCards)
            #expect(graded.first?.lastMiss == true && graded.first?.card?.reps == 2)
            if hinted {
                try await host.waitForUI { whyNotControl("Show answer", in: host) != nil }
                checkHidden()
                if action == .moveAfterHint {
                    try await drag(try #require(prompt.position.parse("d6")), side: .black, in: window)
                } else {
                    let show = try #require(whyNotControl("Show answer", in: host))
                    try #require(show.accessibilityPerformPress?() == true)
                }
            }
            try await host.waitForUI { accessiblePracticeText(host).contains("3…a6") }
            let text = accessiblePracticeText(host)
            #expect(text.contains(hinted ? "Hint used" : "Line revealed"))
            #expect(text.contains("Ruy Lopez") && text.contains("1.e4 e5 2.Nf3 Nc6 3.Bb5"))
            #expect(text.contains("3…a6 or 3…Nf6") && text.contains("1 more reply"))
            #expect(!text.contains("You played") && !text.contains("Off the saved line"))
            #expect(!text.contains("A different move") && !text.contains("Earlier moves"))
            #expect(text.contains("Due ") && text.contains("Question the bishop"))
            if action == .moveAfterHint {
                #expect(text.contains("Retry missed") && text.contains("3…d6") && text.contains("First result kept"))
            } else {
                #expect(!text.contains("Retry missed") && !text.contains("Retry matched"))
            }
            #expect(library.practice.daily?.studyAnswer == nil)
            #expect(library.practice.studyCards == graded)
        }
    }

    @Test func whiteMissFromDiagramUsesItsMoveCounterWithoutInventingEarlierMoves() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let position = try Position(fen: "2q2rk1/pp3ppp/2p5/3N4/8/2P5/PP3PPP/3R2K1 w - - 0 26")
        var study = try Study(position: position, metadata: .init(title: "Knight study"))
        try study.add(try #require(position.parse("Ne7+")), in: nil)
        let drill = try StudyDrill(study: study, item: nil, side: .white, start: [], lines: [study.path])
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill))
        try #require(library.beginStudyReviews(minutes: 5))
        let prompt = try #require(library.studyPrompt)
        let session = try #require(library.practice.daily)
        let move = try #require(position.parse("Nb4"))
        try #require(library.answerStudy(prompt, move: move, session: session))
        try await mounted(Today(library: library)) { _, window in
            let host = try #require(window.contentView)
            try await host.waitForUI { accessiblePracticeText(host).contains("Retry") }
            let text = accessiblePracticeText(host)
            #expect(text.contains("Off the saved line at move 26") && text.contains("26.Nb4"))
            #expect(text.contains("26.Ne7+") && !text.contains("Earlier moves"))
        }
    }

    @Test func mixedHintOffersAnUngradedMoveWithoutRevealingTheLine() async throws {
        let library = try blackReview(reply: "e5")
        try #require(library.edit { $0.daily?.studiesOnly = false })
        let prompt = try #require(library.studyPrompt)
        let session = try #require(library.practice.daily)
        let move = try #require(prompt.position.parse("e5"))
        try #require(library.answerStudy(prompt, move: nil, session: session))
        let due = try #require(library.practice.studyCards?.first?.due)
        try await mounted(Today(library: library)) { board, window in
            board.focus(true)
            board.receive(try reading(prompt.position))
            #expect(board.status == .ready && !board.focused)
            board.receive(try reading(prompt.position.playing(move)))
            await board.waitForSettlement()
            let host = try #require(window.contentView)
            try await host.waitForUI { accessiblePracticeText(host).contains("Retry matched") }
            let feedback = accessiblePracticeText(host)
            #expect(feedback.contains("Hint used") && feedback.contains("1…e5") && !feedback.contains("You played"))
            #expect(library.practice.daily?.studyAnswer == nil)
            #expect(library.practice.studyCards?.first?.card?.reps == 1)
            #expect(library.practice.studyCards?.first?.due == due)
        }
    }

    @Test func changingTheStudyAndAnswerOnlyChangesFeedback() async throws {
        func render(_ host: NSView) throws -> Data {
            host.refreshHost()
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            return try #require(image.representation(using: .png, properties: [:]))
        }
        var prompts = [Data]()
        var feedback = [Data]()
        for reply in ["e5", "c5"] {
            let library = try blackReview(reply: reply)
            try await mounted(Today(library: library)) { board, window in
                let host = try #require(window.contentView)
                let prompt = try #require(library.studyPrompt)
                let session = try #require(library.practice.daily)
                board.receive(try reading(prompt.position))
                prompts.append(try render(host))
                // Reveal without moving so only the saved text should differ.
                try #require(library.answerStudy(prompt, move: nil, session: session))
                feedback.append(try render(host))
            }
        }
        #expect(prompts[0] == prompts[1])
        #expect(feedback[0] != feedback[1])
    }

    @Test(arguments: [false, true])
    func blackRecallGradesOnceAfterSetup(switchToScreen: Bool) async throws {
        let library = try blackReview(reply: "e5")
        let study = try #require(library.practice.studies.first)
        let prompt = try #require(library.studyPrompt)
        let move = try #require(prompt.position.parse("e5"))
        let root = try reading(prompt.position, .black)
        let result = try reading(prompt.position.playing(move), .black)
        var pieces = Array(prompt.position.pieces)
        pieces[move.from] = " "
        let lifted = try #require(ChessnutPlacement(pieces: pieces)).oriented(.black)

        try await mounted(Today(library: library)) { board, window in
            board.focus(true)
            board.receive(result)
            await board.waitForSettlement()
            #expect(board.awaitingSync && !board.focused)
            board.receive(root)
            #expect(board.orientation == .black && board.focused)
            board.receive(lifted)
            await board.waitForSettlement()
            board.receive(root)
            #expect(board.status == .ready)
            #expect(!library.canBrowse(study))
            #expect(library.practice.daily?.studyAnswered == false)
            #expect(library.practice.studyCards?.first?.card == nil)

            board.receive(result)
            if switchToScreen {
                // Change input before the pending reading settles.
                board.select(false)
                await board.waitForSettlement()
                #expect(!board.focused && library.practice.daily?.studyAnswered == false)
                try await drag(move, side: .black, in: window)
            } else {
                board.receive(result)
                await board.waitForSettlement()
            }
            window.contentView?.layoutSubtreeIfNeeded()
            let first = try #require(library.practice.studyCards?.first)
            #expect(library.practice.daily?.studyAnswer == "e7e5")
            #expect(first.card?.reps == 1)
            #expect(first.lastContext?.input == (switchToScreen ? .screen : .chessnut))
            #expect(first.lastContext?.presentation == (switchToScreen ? .mixed : .physical))
            #expect(first.lastContext?.checkAlerts == false)
            #expect(library.canBrowse(study))
            board.receive(root)
            board.receive(result)
            await board.waitForSettlement()
            #expect(board.status == .idle)
            #expect(library.practice.studyCards?.first?.card?.reps == 1)
            #expect(library.practice.studyCards?.first?.due == first.due)
            #expect(library.practice.attempts.isEmpty && library.practice.schedule.isEmpty)
        }
    }

    private func drag(_ move: Move, side: BoardPerspective, in window: NSWindow) async throws {
        func surface(_ view: NSView) -> BoardAnnotationLayer.Surface? {
            if let layer = view as? BoardAnnotationLayer.Surface { return layer }
            for child in view.subviews {
                if let found = surface(child) { return found }
            }
            return nil
        }
        let host = try #require(window.contentView)
        try await host.waitForUI { surface(host)?.acceptsEvents == true }
        let layer = try #require(surface(host))
        let unit = layer.bounds.width / 8
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            let cell = side.cell(for: type == .leftMouseDown ? move.from : move.to)
            let center = CGPoint(x: (CGFloat(cell % 8) + 0.5) * unit, y: (CGFloat(cell / 8) + 0.5) * unit)
            let event = try #require(NSEvent.mouseEvent(with: type, location: layer.convert(center, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            NSApp.sendEvent(event)
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
        }
    }

    @Test func rehearsalRequiresCopyingTheOpponentReplyAndNeverGrades() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        var study = try Study.importing("1.e4 d5 2.exd5 *", metadata: LabMetadata(title: "Capture"))
        study.go([])
        let drill = try StudyDrill(study: study, item: nil, side: .white, start: [], lines: [study.mainLine])
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill))
        let due = library.practice.studyCards?.map(\.due)
        let line = try study.legalLine(in: nil, at: study.mainLine)
        let placements = try line.boards.map { try reading($0) }
        let view = RehearsalBoard(library: library, study: study, item: nil, drill: drill)
        try await mounted(view) { board, window in
            board.receive(placements[0])
            #expect(board.status == .ready)
            board.receive(placements[1])
            await board.waitForSettlement()
            // Wait for the app's reply task and the new turn mount.
            let deadline = ContinuousClock.now + .seconds(3)
            while board.status != .copying("d5"), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
                window.contentView?.layoutSubtreeIfNeeded()
                board.receive(placements[1])
            }
            try #require(board.status == .copying("d5"))
            board.receive(placements[3])
            await board.waitForSettlement()
            #expect(board.awaitingSync)
            board.receive(placements[2])
            #expect(board.status == .ready)
            board.receive(placements[3])
            await board.waitForSettlement()
            window.contentView?.layoutSubtreeIfNeeded()
            board.receive(placements[3])
            #expect(board.status == .idle)
            #expect(library.practice.measurements?.studyViews?.map(\.board) == line.boards.map(\.practiceKey))
            #expect(library.practice.studyCards?.map(\.due) == due)
            #expect(library.practice.studyCards?.allSatisfy { $0.card == nil } == true)
            #expect(library.practice.studies.first?.nodes == study.nodes)
            #expect(library.practice.attempts.isEmpty && library.practice.daily == nil)
        }
    }
}
