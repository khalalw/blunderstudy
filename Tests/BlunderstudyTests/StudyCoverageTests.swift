import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
@testable import TrainerCore

@Suite(.serialized) @MainActor
struct StudyCoverageTests {
    // Bind Return to a specific entry point in the harness. Once it opens,
    // navigation and dismissal use the actual workspace shortcuts.
    private func mounted(_ view: some View, run: (NSWindow) async throws -> Void) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = NSWindow(contentRect: CGRect(x: -3900, y: -3900, width: 1140, height: 760),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view.defaultAppStorage(defaults)
            .environment(LocalEngine(preferences: defaults)))
        defer { window.contentView = nil }
        window.contentView?.layoutSubtreeIfNeeded()
        try await run(window)
    }

    private func key(_ window: NSWindow, _ text: String = "\r", code: UInt16 = 36,
                     modifiers: NSEvent.ModifierFlags = []) async throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        let handled = window.performKeyEquivalent(with: event)
        window.contentView?.layoutSubtreeIfNeeded()
        await Task.yield()
        window.contentView?.layoutSubtreeIfNeeded()
        return handled
    }

    @Test(arguments: [true, false])
    func diagramRequiresTitleAndPreservesItsOrigin(captured: Bool) async throws {
        let position = try Position(fen: "4k2r/8/8/8/8/8/8/R3K3 b Qk - 17 31")
        let diagram = StudyForm.Diagram(position: position, side: .black, captured: captured)
        var saved: Study?
        for title in ["  ", "Rook endings"] {
            let form = StudyForm(diagram: diagram, details: .constant(LabMetadata(title: title))) { saved = $0 }
            try await mounted(form) { window in
                _ = try await key(window)
                #expect((saved != nil) == (title == "Rook endings"))
            }
        }
        let result = try #require(saved)
        #expect(result.document?.captured == captured)
        #expect(result.title == "Rook endings")
        #expect(result.position(in: nil) == position)
        #expect(result.document?.original == nil)
    }

    @Test func repertoireTrashAsksAboutTheNamedChapterWithoutOpeningIt() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        for title in ["King pawn", "Queen pawn"] {
            var study = try Study(position: Position(), metadata: LabMetadata(title: title))
            study.repertoireSide = .white
            try #require(library.saveStudy(study))
        }
        let target = try #require(library.practice.studies.first { $0.title == "Queen pawn" })
        var requested: UUID?
        let chapters = RepertoireChapters(library: library, collection: "", side: .constant(.white),
            open: { _ in Issue.record("The trash button opened the chapter") },
            remove: { requested = $0.id }, add: {})
            .environment(\.accessibilityEnabled, true)
        try await mounted(chapters) { window in
            let host = try #require(window.contentView)
            let button = try #require(whyNotControl("Remove chapter Queen pawn", in: host))
            try #require(button.accessibilityPerformPress?() == true)
            #expect(requested == target.id)
            #expect(library.practice.studies.count == 2)
        }
    }

    @Test func removingFromRepertoireKeepsTheStudyAndScheduledReviews() throws {
        let library = Library()
        library.useTemporaryLibrary()
        var chapter = try Study.importing("1.e4 e6 *", metadata: LabMetadata(title: "French Defense"))
        chapter.repertoireSide = .black
        try #require(library.saveStudy(chapter))
        let original = try #require(library.practice.studies.first)
        let drill = try StudyDrill(study: original, item: nil, side: .black, start: [], lines: [original.mainLine])
        try #require(library.enrollStudy(drill))
        let cards = try #require(library.practice.studyCards)
        #expect(cards.count == 1)

        chapter.note = "Watch the center."
        try #require(library.saveStudy(chapter, now: original.updated.addingTimeInterval(1)))
        #expect(!library.removeFromRepertoire(original))
        let current = try #require(library.practice.studies.first)
        #expect(current.note == chapter.note)
        #expect(current.repertoireSide == .black)

        try #require(library.removeFromRepertoire(current))
        var expected = current
        expected.repertoireSide = nil
        expected.updated = try #require(library.practice.studies.first?.updated)
        #expect(library.practice.studies == [expected])
        #expect(library.practice.studyCards == cards)
    }

    @Test func studySearchStaysVisibleAcrossGameCheckpoints() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.e4 e5 2.Nf3 1-0".utf8)).games.first)
        let item = LibraryGame(game: game, side: .white, imported: .distantPast)
        library.confirmImport([item])
        let study = try #require(Study(item: item, ply: 0, title: "Opening"))
        try #require(library.saveStudy(study))
        var query = LabSearch()
        query.text = "Opening"
        let visible = StudySearchRequest(query, in: library)
        let revision = library.changeNumber
        var job = GameAnalysis(item)
        for ply in item.playerPlies {
            let move = game.moves[ply].uci
            let assessment = Assessment(best: move, bestLine: [move], playedLine: [move], verdict: "Fixture",
                                        detail: "", stable: true, material: .init([], .clear, "Fixture"))
            try job.record(.init(assessment: assessment, engine: "Fixture", checked: .now), at: ply, in: item)
            library.checkpoint([job])
            #expect(StudySearchRequest(query, in: library) == visible)
        }
        #expect(library.changeNumber > revision)
        #expect(StudySearchRequest(LabSearch(), in: library) != visible)
        var edited = study
        edited.note = "Check the center."
        try #require(library.saveStudy(edited))
        let updated = StudySearchRequest(query, in: library)
        #expect(updated != visible)
        library.remove(item)
        #expect(StudySearchRequest(query, in: library) != updated)
    }

    @Test func wholeGameActionReopensAnnotationsWithoutDuplicatingTheGame() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        library.confirmImport([item])
        var opened: [Study] = []
        let button = StudyWholeGameButton(library: library, item: item, collection: "Mates") {
            opened.append($0)
        }.keyboardShortcut(.defaultAction)
        try await mounted(button) { window in
            try #require(try await key(window))
            var study = try #require(opened.first)
            #expect(study.mainLine == game.moves.map(\.uci))
            #expect(study.collection == "Mates")
            study.go(["f2f3"])
            study.note = "Check the diagonal."
            try #require(library.saveStudy(study))
            try #require(try await key(window))
            #expect(opened.map(\.id) == [study.id, study.id])
            #expect(opened.last?.note == study.note)
            #expect(library.practice.studies.count == 1)
            #expect(library.games.first?.game.raw == game.raw)
        }
    }

    @Test func annotatedImportCanBeCorrectedAfterAnIllegalMove() async throws {
        func editor(in view: NSView) -> NSTextView? {
            if let editor = view as? NSTextView { return editor }
            for child in view.subviews {
                if let match = editor(in: child) { return match }
            }
            return nil
        }
        var saved: [Study] = []
        let form = StudyForm(diagram: nil, details: .constant(LabMetadata(title: "Variations"))) {
            saved.append($0)
        }
        try await mounted(form) { window in
            let host = try #require(window.contentView)
            let input = try #require(editor(in: host))
            let original = "1.e4 {Control the center} (1.d4) e5 *"
            for text in ["1.e5 *", original] {
                input.string = text
                input.didChangeText()
                host.refreshHost()
                try #require(try await key(window))
                if text != original { #expect(saved.isEmpty) }
            }
            try #require(saved.count == 1)
            #expect(saved[0].document?.original == original)
            #expect(saved[0].children(of: []).map(\.id) == [["e2e4"], ["d2d4"]])
            #expect(saved[0].nodes.first { $0.id == ["e2e4"] }?.note == "Control the center")
        }
    }

    @Test func resumeAndNavigateAStudyWithoutLosingSavedNotes() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let seed = try Study.importing("1.e4 e5 2.Nf3 *", metadata: LabMetadata(title: "King pawn"))
        var edited = seed
        edited.go(["e2e4"])
        edited.note = "Saved after the link was created."
        try #require(library.saveStudy(edited))
        let navigation = WorkspaceNavigation()
        let link = StudyLink(library: library, seed: seed, side: .black, resumePath: ["e2e4"])
            .keyboardShortcut(.defaultAction).frame(maxWidth: .infinity, maxHeight: .infinity)
            .workspaceHost(navigation).environment(library)
        try await mounted(link) { window in
            try #require(try await key(window))
            try #require(!navigation.isEmpty)
            #expect(library.practice.studies.first?.returns == 1)
            try #require(try await key(window, "\u{f703}", code: 124, modifiers: .command))
            #expect(library.practice.studies.first?.path == ["e2e4", "e7e5"])
            try #require(try await key(window, "\u{f702}", code: 123, modifiers: .command))
            #expect(library.practice.studies.first?.note == edited.note)
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(navigation.isEmpty)
            #expect(library.practice.studies.count == 1)
            #expect(library.practice.studies.first?.document == seed.document)
            #expect(library.practice.studyCards?.isEmpty != false)
        }
    }

    @Test func newBranchFromTheBoardPreservesTheScheduledMainLine() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let study = try Study.importing("1.e4 e5 *", metadata: LabMetadata(title: "Black replies"))
        let drill = try StudyDrill(study: study, item: nil, side: .black, start: [], lines: [study.mainLine])
        try #require(library.saveStudy(study))
        try #require(library.enrollStudy(drill))
        let due = try #require(library.practice.studyCards?.first?.due)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = TrainingBoard(defaults: defaults, delay: .zero, connect: { _ in })
        board.select(true)
        let navigation = WorkspaceNavigation()
        let link = StudyLink(library: library, seed: study, side: .black, resumePath: ["e2e4"])
            .keyboardShortcut(.defaultAction).frame(maxWidth: .infinity, maxHeight: .infinity)
            .workspaceHost(navigation).environment(library)
            .environment(\.trainingBoard, board).environment(\.scenePhase, .active)

        func reading(_ position: Position) throws -> ChessnutPlacement {
            try #require(ChessnutPlacement(pieces: Array(position.pieces))).oriented(.black)
        }
        try await mounted(link) { window in
            try #require(try await key(window))
            let root = try #require(study.position(in: nil, at: ["e2e4"]))
            board.receive(try reading(root))
            try #require(board.status == .ready)
            let reply = try #require(root.parse("c5"))
            board.receive(try reading(root.playing(reply)))
            await board.waitForSettlement()
            window.contentView?.layoutSubtreeIfNeeded()
            let saved = try #require(library.practice.studies.first)
            #expect(saved.path == ["e2e4", "c7c5"])
            #expect(saved.mainLine == study.mainLine)
            #expect(saved.children(of: ["e2e4"]).count == 2)
            #expect(saved.document == study.document)
            #expect(library.practice.studyCards?.first?.due == due)
            #expect(library.practice.studyCards?.first?.decision.answers == ["e7e5"])
            #expect(library.practice.studyCards?.first?.card == nil)
        }
    }

    @Test func gameLinkOpensTheRequestedPositionAndReusesItsStudy() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let game = try #require(PGN.parse(Data("1.f3 e5 2.g4 Qh4# 0-1".utf8)).games.first)
        let item = LibraryGame(game: game, side: .black, imported: .distantPast)
        library.confirmImport([item])
        let navigation = WorkspaceNavigation()
        let link = StudyLink(library: library, item: item, ply: 3)
            .keyboardShortcut(.defaultAction).frame(maxWidth: .infinity, maxHeight: .infinity)
            .workspaceHost(navigation).environment(library)
        try await mounted(link) { window in
            for visit in 0...1 {
                try #require(try await key(window))
                let study = try #require(library.practice.studies.first)
                #expect(study.source == .game(item.id, 3))
                #expect(study.position(in: item) == game.positions[3])
                #expect(study.returns == visit)
                try #require(try await key(window, "\u{1b}", code: 53))
                #expect(navigation.isEmpty)
            }
            #expect(library.practice.studies.count == 1)
        }
    }

    @Test func checkingAStudyWithoutAnEngineCanBeDismissedWithoutAGrade() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        var study = try Study.importing("1.e4 e5 *", metadata: LabMetadata(title: "Opening"))
        study.go(["e2e4"])
        try #require(library.saveStudy(study))
        let navigation = WorkspaceNavigation()
        let tools = StudyVerificationTools(library: library, study: study, item: nil)
            .keyboardShortcut(.defaultAction).workspaceHost(navigation).environment(library)
            .environment(\.accessibilityEnabled, true)
        try await mounted(tools) { window in
            try #require(try await key(window))
            try #require(!navigation.isEmpty)
            let host = try #require(window.contentView)
            let black = try #require(whyNotControl("h8, Black Rook", in: host)?.accessibilityFrame?())
            let white = try #require(whyNotControl("h1, White Rook", in: host)?.accessibilityFrame?())
            #expect(black.midY < white.midY)
            try #require(try await key(window, "\u{1b}", code: 53))
            #expect(navigation.isEmpty)
            #expect(library.practice.attempts.isEmpty)
            #expect(library.practice.studyCards?.isEmpty != false)
            #expect(library.practice.studies.first?.nodes == study.nodes)
        }
    }
}
