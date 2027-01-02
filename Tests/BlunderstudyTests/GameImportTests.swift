import AppKit
import SwiftUI
import Testing
@testable import Blunderstudy
import TrainerCore

@Suite(.serialized) @MainActor
struct GameImportTests {
    private let pgn = "  [White \"Alpha\"]\r\n[Black \"Beta\"]\r\n\r\n1.e4 {note} e5 1-0\r\n"
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test func pastePreservesBytesAndWaitsForConfirmation() async throws {
        let imports = GameImports()
        let library = Library()
        library.useTemporaryLibrary()
        imports.paste(pgn, in: library)
        await imports.task?.value
        let batch = try #require(library.pending)
        #expect(batch.games.map(\.raw) == [Data(pgn.utf8)])
        #expect(library.games.isEmpty && library.analyses.isEmpty)
        await library.reviewImport(Data("1.d4 d5 0-1".utf8))
        #expect(library.pending?.id == batch.id)
        library.confirmImport(batch.matching("beta", fallback: .white))
        #expect(library.games.first?.side == .black)
        #expect(library.games.first?.game.raw == Data(pgn.utf8))
        imports.paste(pgn, in: library)
        await imports.task?.value
        #expect(library.pending?.duplicates == 1 && library.pending?.games.isEmpty == true)
        library.pending = nil
        imports.paste("1.e4 e5 *", in: library)
        await imports.task?.value
        #expect(library.pending?.games.isEmpty == true && library.pending?.issues.count == 1)
        #expect(library.games.count == 1)
    }

    @Test func pasteRoutesOnlyPublicGameIDsAndPositions() throws {
        let library = Library()
        library.useTemporaryLibrary()
        let imports = GameImports()
        let fen = "8/k1P5/2K5/8/8/8/8/8 w - - 0 1"
        imports.paste("\n" + fen + "  ", in: library)
        #expect(imports.position?.fen == fen)
        imports.position = nil
        for link in ["https://lichess.org/Ab12Cd34", "https://LICHESS.org/game/Ab12Cd34/black#17",
                     "https://lichess.org/Ab12Cd34aB23/white?ignore=suffix#3", "http://lichess.org/game/Ab12Cd34xyz9"] {
            imports.paste(link, in: library)
            #expect(imports.offer == "Ab12Cd34")
            #expect(imports.task == nil && library.lichessProgress == nil)
            imports.offer = nil
        }
        for path in ["lichess.org/analysis", "lichess.org/training", "lichess.org/Ab12Cd34extra",
                     "lichess.org/Ab12Cd34/other", "lichess.org/study/Ab12Cd34", "lichess.org/Ab12%2FCd34",
                     "lichess.org:9000/Ab12Cd34", "lichess.org.example.com/Ab12Cd34", "user@lichess.org/Ab12Cd34"] {
            imports.paste("https://" + path, in: library)
            #expect(imports.offer == nil && imports.task == nil && library.problem != nil)
            library.problem = nil
        }
        imports.paste("https://www.chess.com/game/live/1234567", in: library)
        #expect(library.problem?.contains("Sync") == true && library.problem?.contains("PGN") == true)
        #expect(library.problem?.contains("Games → Add games") == true)
        #expect(imports.task == nil && imports.offer == nil && library.pending == nil)
    }

    @Test func oversizedPasteAndCanceledFileDoNotPublish() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let imports = GameImports()
        imports.paste(String(repeating: "a", count: PGN.maximumBytes + 1), in: library)
        #expect(imports.task == nil && library.problem?.contains("16 MiB") == true)
        library.problem = nil
        let file = folder.appendingPathComponent("game.PGN")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(pgn.utf8).write(to: file)
        #expect(!imports.enqueue([URL(string: "https://example.org/game.pgn")!]))
        #expect(!imports.enqueue([URL(string: "file://remote.invalid/game.pgn")!]))
        #expect(!imports.enqueue([file, folder.appendingPathComponent("archive.json")]))
        #expect(imports.enqueue([file]))
        imports.reviewNext(in: library)
        imports.task?.cancel()
        await imports.task?.value
        #expect(library.problem == nil && library.pending == nil && imports.files == [file])
        imports.reviewNext(in: library)
        await imports.task?.value
        #expect(library.pending?.games.first?.raw == Data(pgn.utf8) && imports.files.isEmpty)
    }

    @Test func explicitCancellationSkipsOneFileAndNeverPublishesThePaste() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let imports = GameImports()
        let first = folder.appendingPathComponent("one.pgn")
        let second = folder.appendingPathComponent("two.pgn")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(pgn.utf8).write(to: second)
        try #require(imports.enqueue([first], from: .welcome))
        try #require(imports.enqueue([second]))
        imports.reviewNext(in: library)
        imports.cancelCurrent()
        await imports.task?.value
        #expect(imports.files == [second] && library.pending == nil && library.problem == nil)
        imports.paste(pgn, in: library, fromWelcome: true)
        imports.cancelCurrent()
        await imports.task?.value
        #expect(library.pending == nil && library.busy == nil && imports.files == [second])
        imports.reviewNext(in: library)
        await imports.task?.value
        let batch = try #require(library.pending)
        #expect(!imports.isWelcomeImport(batch))
        #expect(batch.games.first?.raw == Data(pgn.utf8) && imports.files.isEmpty)
        #expect(library.games.isEmpty && library.analyses.isEmpty)
    }

    @Test func onlyTheWelcomeSelectionCarriesTheUpdateChoice() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let imports = GameImports()
        let file = folder.appendingPathComponent("game.pgn")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(pgn.utf8).write(to: file)
        // Even the same PGN can be queued independently from different places.
        try #require(imports.enqueue([file]))
        try #require(imports.enqueue([file], from: .welcome))
        try #require(imports.enqueue([file], from: .panel))
        for expected in [false, true, false] {
            imports.reviewNext(in: library)
            await imports.task?.value
            let batch = try #require(library.pending)
            #expect(imports.isWelcomeImport(batch) == expected)
            library.pending = nil
        }
        for fromWelcome in [true, false] {
            imports.paste(pgn, in: library, fromWelcome: fromWelcome)
            await imports.task?.value
            let batch = try #require(library.pending)
            #expect(imports.isWelcomeImport(batch) == fromWelcome)
            library.pending = nil
        }
    }

    @Test func welcomePasteDoesNotOpenLinksOrPositions() async throws {
        let library = Library()
        library.useTemporaryLibrary()
        let imports = GameImports()
        for text in ["https://lichess.org/Ab12Cd34", "8/k1P5/2K5/8/8/8/8/8 w - - 0 1"] {
            imports.paste(text, in: library, fromWelcome: true)
            await imports.task?.value
            #expect(imports.offer == nil && imports.position == nil && library.lichessProgress == nil)
            #expect(library.pending?.games.isEmpty == true)
            library.pending = nil
        }
    }

    @Test func queuedFilesWaitForLibraryAndBoardThenReviewOneAtATime() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: "play.browserHandoff")
        defer { defaults.removePersistentDomain(forName: suite) }
        let play = OnlinePlay(defaults: defaults)
        let library = Library()
        let imports = GameImports()
        let first = folder.appendingPathComponent("one.pgn")
        let second = folder.appendingPathComponent("two.pgn")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        imports.application(NSApplication.shared, open: [first, second])
        #expect(imports.files == [first, second])
        func view(training: Bool, covered: Bool) -> some View {
            Text("Board")
                .modifier(GameImportHost(imports: imports, library: library, analysis: nil,
                                         page: .constant(.today), training: .constant(training)))
                .workspaceCovered(covered)
                .environment(play)
        }
        let host = NSHostingView(rootView: view(training: false, covered: false))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 860, height: 570),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func refresh() async {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            await imports.task?.value
        }
        await refresh()
        library.useTemporaryLibrary()
        await refresh()
        #expect(play.locked && library.problem == nil && imports.files == [first, second])
        host.rootView = view(training: true, covered: false)
        play.confirmPreviousGameEnded()
        await refresh()
        host.rootView = view(training: false, covered: true)
        await refresh()
        #expect(library.problem == nil && library.pending == nil && imports.files.count == 2)
        // The files did not even exist until the last board was closed.
        try Data(pgn.utf8).write(to: first)
        try Data(pgn.utf8).write(to: second)
        host.rootView = view(training: false, covered: false)
        await refresh()
        let batch = try #require(library.pending)
        #expect(imports.files == [second] && library.games.isEmpty)
        library.confirmImport(batch.matching("", fallback: .black))
        await refresh()
        #expect(library.pending?.duplicates == 1 && imports.files.isEmpty)
        #expect(library.games.count == 1 && library.games.first?.side == .black)
    }

    @Test func selectedPGNWaitsForReviewAndNeverFollowsLinks() async throws {
        _ = NSApplication.shared
        let library = Library()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let imports = GameImports()
        #expect(imports.responds(to: NSSelectorFromString("reviewPGN:userData:error:")))
        func share(_ value: String) -> NSString? {
            board.clearContents()
            #expect(board.setString(value, forType: .string))
            var error: NSString?
            imports.reviewPGN(board, userData: nil, error: &error)
            return error
        }

        #expect(share(pgn) == nil)
        #expect(share("1.e4 e5 0-1") != nil)
        imports.reviewNext(in: library)
        #expect(imports.task == nil && imports.sharedPGN == Data(pgn.utf8))
        library.useTemporaryLibrary()
        imports.reviewNext(in: library)
        await imports.task?.value
        let batch = try #require(library.pending)
        #expect(!imports.isWelcomeImport(batch))
        #expect(batch.games.map(\.raw) == [Data(pgn.utf8)])
        #expect(!imports.hasIncomingGame && library.games.isEmpty)
        library.pending = nil
        for value in ["1.e4 e5 *", "https://lichess.org/Ab12Cd34"] {
            #expect(share(value) == nil)
            imports.reviewNext(in: library)
            await imports.task?.value
            #expect(library.pending?.games.isEmpty != false)
            #expect(imports.offer == nil && imports.position == nil && library.games.isEmpty)
            library.pending = nil
            library.problem = nil
        }
    }
}
