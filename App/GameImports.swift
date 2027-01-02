import AppKit
import SwiftUI
import TrainerCore
import UniformTypeIdentifiers

/// File URLs can arrive before the library opens or while the online room
/// owns the window. Keep them in memory, unread, until review is available.
@MainActor @Observable
final class GameImports: NSObject, NSApplicationDelegate {
    @ObservationIgnored weak var library: Library?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
    }

    func applicationWillTerminate(_ notification: Notification) {
        library?.finishPendingWrite()
    }

    enum FileSource { case finder, panel, welcome }
    private var queuedFiles = [(url: URL, source: FileSource)]()
    var files: [URL] { queuedFiles.map(\.url) }
    private(set) var sharedPGN: Data?
    var hasIncomingGame: Bool { sharedPGN != nil || !queuedFiles.isEmpty }

    // A Finder drop or Services selection can arrive while Welcome is open.
    // Only the batch started by its own buttons can save the update choice.
    @ObservationIgnored private var welcomeBatchID: UUID?
    func isWelcomeImport(_ batch: ImportBatch) -> Bool { batch.id == welcomeBatchID }

    // The service receives just the selected text. Keep at most one pending
    // selection and never route it through FEN or network link handling.
    @objc func reviewPGN(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard sharedPGN == nil else {
            error.pointee = "Finish reviewing the previous selection first."
            return
        }
        guard let text = board.string(forType: .string), !text.isEmpty, text.utf8.count <= PGN.maximumBytes else {
            error.pointee = "Select up to 16 MiB of PGN text."
            return
        }
        sharedPGN = Data(text.utf8)
        if NSApp.servicesProvider as? GameImports === self { NSApp.activate() }
    }

    var position: Position?
    var offer: String?
    private(set) var task: Task<Void, Never>?
    @ObservationIgnored private var discardCurrent = false

    // Covering the window or starting online play suspends queued imports.
    // An explicit Cancel skips just this selection or file instead.
    func cancelCurrent() {
        guard let task else { return }
        discardCurrent = true
        task.cancel()
    }

    func chooseFile(in library: Library, fromWelcome: Bool = false) {
        guard task == nil, library.ready, library.busy == nil, library.pending == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Import completed games"
        panel.message = "Choose a PGN or a Chess.com monthly archive (.json)."
        panel.prompt = "Review"
        panel.allowedContentTypes = [UTType(filenameExtension: "pgn") ?? .data, .plainText, .json]
        if panel.runModal() == .OK, let file = panel.url {
            // The panel can also authorize a local archive. Use the same
            // availability and cancellation checks as Finder and drops.
            enqueue([file], from: fromWelcome ? .welcome : .panel)
        }
    }

    // A single Finder event can carry several files. SwiftUI’s onOpenURL
    // delivered only the first one to our single Window at launch.
    func application(_ application: NSApplication, open urls: [URL]) {
        enqueue(urls)
    }

    @discardableResult
    func enqueue(_ urls: [URL], from source: FileSource = .finder) -> Bool {
        guard !urls.isEmpty, urls.allSatisfy({ url in
            url.isFileURL && ["", "localhost"].contains(url.host?.lowercased() ?? "") &&
                (source != .finder || url.pathExtension.lowercased() == "pgn")
        }) else { return false }
        queuedFiles.append(contentsOf: urls.map { (url: $0, source: source) })
        return true
    }

    func reviewNext(in library: Library) {
        guard hasIncomingGame, task == nil, library.ready, library.busy == nil,
              library.pending == nil, library.problem == nil else { return }
        discardCurrent = false
        task = Task { [sharedPGN] in
            defer { task = nil }
            if let sharedPGN {
                await library.reviewImport(sharedPGN)
            } else if let file = queuedFiles.first {
                await library.reviewImport(file.url)
                if file.source == .welcome, !Task.isCancelled { welcomeBatchID = library.pending?.id }
            }
            guard discardCurrent || (!Task.isCancelled && (library.pending != nil || library.problem != nil)) else { return }
            if sharedPGN != nil { self.sharedPGN = nil }
            else { queuedFiles.removeFirst() }
        }
    }

    func paste(_ text: String, in library: Library, fromWelcome: Bool = false) {
        guard task == nil, library.pending == nil else { return }
        guard text.utf8.count <= PGN.maximumBytes else {
            library.problem = "Paste up to 16 MiB of PGN at a time."
            return
        }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = value.prefix(6).lowercased()
        if !fromWelcome, let board = try? Position(fen: value) {
            position = board
        } else if !fromWelcome && (prefix == "https:" || prefix.hasPrefix("http:")) {
            guard !value.contains(where: \.isWhitespace), let url = URLComponents(string: value),
                  let host = url.host?.lowercased() else {
                library.problem = Self.pasteHelp
                return
            }
            if host == "chess.com" || host.hasSuffix(".chess.com") {
                library.problem = "Sync completed Chess.com games under Games → Add games or import a PGN with ⌘O."
            } else if let id = Self.gameID(url) {
                offer = id
            } else {
                library.problem = Self.pasteHelp
            }
        } else if !value.isEmpty {
            // Never trim, normalize line endings or follow a URL inside a PGN.
            task = Task {
                defer { task = nil }
                await library.reviewImport(Data(text.utf8))
                if fromWelcome, !Task.isCancelled { welcomeBatchID = library.pending?.id }
            }
        } else {
            library.problem = fromWelcome ? "Copy a completed game in PGN format, then paste again." : Self.pasteHelp
        }
    }

    private static let pasteHelp = "Copy a completed PGN, a six-field FEN or a Lichess game link, then paste again."

    private static func gameID(_ url: URLComponents) -> String? {
        guard url.host?.lowercased() == "lichess.org", url.user == nil, url.password == nil, url.port == nil
        else { return nil }
        let parts = url.percentEncodedPath.split(separator: "/")
        let route = parts.first == "game" ? parts.dropFirst() : parts[...]
        guard let code = route.first, [8, 12].contains(code.utf8.count),
              code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              !["analysis", "training", "practice", "features"].contains(code),
              route.count == 1 || (route.count == 2 && ["white", "black"].contains(route.last ?? ""))
        else { return nil }
        // A player link appends a private four-character suffix.
        return String(code.prefix(8))
    }

    func fetch(_ id: String, in library: Library) {
        guard task == nil else { return }
        task = Task {
            defer { task = nil }
            do {
                let game = try await library.fetchLichessGame(id: id)
                try Task.checkCancellation()
                library.pending = ImportBatch(game: game, existing: library.games)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                switch error as? SyncFailure {
                case .invalid: library.problem = "Couldn’t verify a completed standard game. Check the link and wait until the game ends."
                case .limited: library.problem = "Lichess requested a pause. Wait at least a minute before trying again."
                case .missing: library.problem = "Game not found. Check the Lichess link."
                case .denied: library.problem = "Lichess denied access to this game."
                case .storage: library.problem = "Wait for sync to finish and try again in your saved library."
                case .server: library.problem = "Lichess is unavailable. Try again later."
                default: library.problem = "Couldn’t reach Lichess. Check your connection or import a PGN file."
                }
            }
        }
    }
}

struct GameImportHost: ViewModifier {
    let imports: GameImports
    let library: Library
    let analysis: AnalysisSession?
    @Binding var page: Page?
    @Binding var training: Bool
    @Environment(OnlinePlay.self) private var online
    @Environment(\.isEnabled) private var enabled

    private var available: Bool {
        enabled && !training && !online.locked && !online.importingResult && library.ready
    }

    private var idle: Bool {
        available && imports.position == nil && imports.offer == nil && imports.task == nil &&
            library.busy == nil && library.pending == nil && library.problem == nil
    }

    private func openNext() {
        guard idle, NSApp.modalWindow == nil, NSApp.mainWindow?.attachedSheet == nil else { return }
        imports.reviewNext(in: library)
    }

    func body(content: Content) -> some View {
        content
            .disabled(imports.task != nil)
            .overlay {
                if imports.task != nil, let progress = library.busy ?? library.lichessProgress {
                    VStack(spacing: 12) {
                        ProgressView(progress)
                        Button("Cancel") { imports.cancelCurrent() }.keyboardShortcut(.cancelAction)
                    }.padding(24).background(Desk.surface, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .background {
                PasteShortcut {
                    guard idle else { return false }
                    let board = NSPasteboard.general
                    imports.paste(board.string(forType: .string) ?? board.string(forType: .URL) ?? "", in: library)
                    return true
                }
            }
            .onChange(of: idle && imports.hasIncomingGame, initial: true) { openNext() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { _ in openNext() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in openNext() }
            .onChange(of: available) { if !available { imports.task?.cancel() } }
            .onDisappear { imports.task?.cancel() }
            .alert("Fetch this game from Lichess?", isPresented: Binding(
                get: { imports.offer != nil }, set: { if !$0 { imports.offer = nil } }
            ), presenting: imports.offer) { id in
                Button("Cancel", role: .cancel) {}
                Button("Fetch game") {
                    guard available else { return }
                    imports.fetch(id, in: library)
                }
            } message: { id in
                Text("Send the public game ID \(id) to Lichess without signing in. Only completed games can be reviewed. You’ll choose whether to import it.")
            }
            .workspaceDestination(isPresented: Binding(
                get: { imports.position != nil }, set: { if !$0 { imports.position = nil } }
            )) {
                if let initial = imports.position {
                    PositionEditor(initial: initial, flipped: analysis?.flipped ?? false) { board, side in
                        do {
                            guard let analysis else { throw LabError.invalid }
                            try analysis.reset(to: board, side: side)
                            page = .analyze
                        } catch { library.problem = error.localizedDescription }
                        imports.position = nil
                    }
                }
            }
    }
}

/// Leave native text editing, sheets and the position editor’s own shortcut alone.
private struct PasteShortcut: NSViewRepresentable {
    let paste: () -> Bool

    func makeNSView(context: Context) -> Listener { Listener() }
    func updateNSView(_ view: Listener, context: Context) { view.paste = paste }

    static func dismantleNSView(_ view: Listener, coordinator: ()) { view.stopListening() }

    final class Listener: NSView {
        var paste: (() -> Bool)?
        private var monitor: Any?

        func stopListening() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopListening()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated { self?.handle(event) ?? false }
                return handled ? nil : event
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard event.charactersIgnoringModifiers?.lowercased() == "v",
                  event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
                  let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil,
                  NSApp.modalWindow == nil, !(window.firstResponder is NSText),
                  !(window.firstResponder is NSTextField) else { return false }
            return paste?() ?? false
        }
    }
}
