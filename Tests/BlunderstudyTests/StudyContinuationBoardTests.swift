import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@MainActor @Suite(.serialized)
struct StudyContinuationBoardTests {
    private struct Today: View {
        let library: Library

        var body: some View {
            if let session = library.practice.daily {
                TodayPractice(library: library, session: session, close: {})
            }
        }
    }

    private func mount(physical: Bool, scheme: ColorScheme = .light,
                       run: (Library, TrainingBoard, NSView, NSWindow) async throws -> Void) async throws {
        _ = NSApplication.shared
        let library = Library()
        library.useTemporaryLibrary()
        let pgn = "1.e4 e5 {Claim the center.} 2.Nf3 (2.Bc4 Nf6) Nc6 3.Bb5 a6 {Question the bishop.} *"
        var study = try Study.importing(pgn, metadata: LabMetadata(title: "King pawn replies"))
        study.repertoireSide = .black
        try #require(library.saveStudy(study))
        var lines = [study.mainLine]
        if physical { lines.append(["e2e4", "e7e5", "f1c4", "g8f6"]) }
        let drill = try StudyDrill(study: study, item: nil, side: .black, start: ["e2e4"], lines: lines)
        try #require(library.enrollStudy(drill))
        try #require(library.beginStudyReviews(minutes: 10))
        if !physical { try #require(library.edit { $0.daily?.studiesOnly = false }) }

        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set((physical ? ReplaySpeed.normal : .off).rawValue, forKey: "replaySpeed")
        let board = TrainingBoard(defaults: defaults, delay: .zero, connect: { _ in })
        board.select(physical)
        let host = BoardEventHost(rootView: Today(library: library).defaultAppStorage(defaults)
            .environment(\.trainingBoard, board).environment(\.scenePhase, .active)
            .environment(\.accessibilityEnabled, true).environment(\.colorScheme, scheme))
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1140, height: 760),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        defer {
            window.orderOut(nil)
            window.contentView = nil
            defaults.removePersistentDomain(forName: suite)
        }
        try await host.waitForUI { board.owner != nil }
        try await run(library, board, host, window)
    }

    @Test func copyTheChosenReplyBeforeSubmittingAnotherPhysicalMove() async throws {
        try await mount(physical: true) { library, board, host, _ in
            func reading(_ position: Position) throws -> ChessnutPlacement {
                try #require(ChessnutPlacement(pieces: Array(position.pieces))).oriented(.black)
            }
            let first = try #require(library.studyPrompt)
            let root = try reading(first.position)
            let e5 = try #require(first.position.parse("e5"))
            let after = try reading(first.position.playing(e5))
            try await host.waitForUI {
                board.receive(root)
                return board.status == .ready
            }
            board.receive(after)
            await board.waitForSettlement()
            let next = try #require(library.studyPrompt)
            let reply = try #require(next.lastMove)
            let previous = try #require(next.previous)
            let san = previous.san(reply)
            try #require(["Nf3", "Bc4"].contains(san))
            try await host.waitForUI {
                board.receive(after)
                return board.status == .copying(san)
            }
            let move = try #require(next.position.parse(san == "Nf3" ? "Nc6" : "Nf6"))
            let result = try reading(next.position.playing(move))
            // A successor received before the exact placement is only setup.
            board.receive(result)
            await board.waitForSettlement()
            #expect(board.awaitingSync)
            #expect(library.practice.studyCards?.compactMap { $0.card?.reps } == [1])
            board.receive(try reading(next.position))
            #expect(board.status == .ready && board.orientation == .black)
            board.receive(result)
            await board.waitForSettlement()
            host.refreshHost()
            board.receive(result)
            await board.waitForSettlement()
            let cards = try #require(library.practice.studyCards)
            let graded = cards.filter { $0.card != nil }
            #expect(Set(graded.map(\.id)) == Set([first.id, next.id]))
            #expect(graded.allSatisfy { $0.card?.reps == 1 && $0.lastContext?.input == .chessnut })
        }
    }

    @Test(arguments: [false, true])
    func assistedFeedbackCollapsesEarlierNotes(hinted: Bool) async throws {
        try await mount(physical: false) { library, _, host, _ in
            if !hinted { try #require(library.edit { $0.daily?.studiesOnly = true }) }
            try await host.pressSquare("e7", dragTo: "e5")
            try await host.waitForUI { whyNotControl("f3, White Knight", in: host) != nil }
            let label = hinted ? "Hint · counts as a miss" : "Reveal · counts as a miss"
            let button = try #require(whyNotControl(label, in: host))
            try #require(button.accessibilityPerformPress?() == true)
            if hinted {
                try await host.waitForUI { whyNotControl("Show answer", in: host) != nil }
                let show = try #require(whyNotControl("Show answer", in: host))
                try #require(show.accessibilityPerformPress?() == true)
            }
            try await host.waitForUI { whyNotControl("Earlier moves", in: host) != nil }
            let text = accessiblePracticeText(host)
            #expect(text.contains("1 of 2 moves recalled") && text.contains("2…Nc6"))
            #expect(!text.contains("Claim the center") && !text.contains("You played"))
            let earlier = try #require(whyNotControl("Earlier moves", in: host))
            try #require(earlier.accessibilityPerformPress?() == true)
            try await host.waitForUI { accessiblePracticeText(host).contains("Claim the center") }
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func mixedReviewHidesTheLineUntilFeedbackAndRetryKeepsTheMiss(_ scheme: ColorScheme) async throws {
        try await mount(physical: false, scheme: scheme) { library, _, host, window in
            @MainActor func press(_ key: String, code: UInt16) throws -> Bool {
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
                return window.performKeyEquivalent(with: event)
            }
            try await host.waitForUI { accessiblePracticeText(host).contains("Hint") }
            try await host.pressSquare("e7", dragTo: "e5")
            try await host.waitForUI { whyNotControl("f3, White Knight", in: host) != nil }
            try await host.pressSquare("b8", dragTo: "c6")
            try await host.waitForUI { whyNotControl("b5, White Bishop", in: host) != nil }
            let black = try #require(whyNotControl("e8", in: host)?.accessibilityFrame?())
            let white = try #require(whyNotControl("e1", in: host)?.accessibilityFrame?())
            #expect(black.midY < white.midY)
            let blind = accessiblePracticeText(host)
            #expect(blind.contains("Opponent played Bb5"))
            #expect(blind.contains("Hint") && !blind.contains("King pawn replies"))
            #expect(!blind.contains("Claim the center") && !blind.contains("Question the bishop"))
            #expect(!blind.contains("Saved") && !blind.contains("Open study"))
            #expect(!blind.contains("1.e4 e5") && !blind.contains("3…a6"))
            #expect(try !press("n", code: 45))
            try await host.pressSquare("d7", dragTo: "d6")
            try await host.waitForUI { accessiblePracticeText(host).contains("Retry") }
            let feedback = accessiblePracticeText(host)
            #expect(feedback.contains("Off the saved line at move 3") && feedback.contains("King pawn replies"))
            #expect(feedback.contains("1.e4 e5 2.Nf3 Nc6 3.Bb5"))
            #expect(feedback.contains("You played") && feedback.contains("3…d6"))
            #expect(feedback.contains("Saved") && feedback.contains("3…a6"))
            #expect(feedback.contains("2 of 3 moves recalled"))
            #expect(!feedback.contains("Claim the center") && feedback.contains("Question the bishop"))
            let earlier = try #require(whyNotControl("Earlier moves", in: host))
            try #require(earlier.accessibilityPerformPress?() == true)
            try await host.waitForUI { accessiblePracticeText(host).contains("Claim the center") }
            let saved = try #require(library.practice.studyCards)
            #expect(saved.map(\.lastMiss) == [false, false, true])
            try #require(try press("r", code: 15))
            try await host.waitForUI { whyNotControl("d7, Black Pawn", in: host) != nil }
            let retry = accessiblePracticeText(host)
            #expect(!retry.contains("Question the bishop") && !retry.contains("King pawn replies"))
            #expect(!retry.contains("1.e4 e5") && !retry.contains("3…a6"))
            try await host.pressSquare("a7", dragTo: "a6")
            try await host.waitForUI { whyNotControl("a6, Black Pawn", in: host) != nil }
            let retried = accessiblePracticeText(host)
            #expect(retried.contains("3…d6") && retried.contains("Retry matched") && retried.contains("3…a6"))
            #expect(library.practice.daily?.studyAnswer == "d7d6")
            try #require(try press("n", code: 45))
            #expect(library.practice.daily?.completed == 3)
            #expect(library.practice.studyCards == saved)
        }
    }
}
