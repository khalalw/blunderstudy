import SwiftUI
import TrainerCore
import UniformTypeIdentifiers

/// Present from the library, an opening, or the exact ply under review.
/// Going back leaves the personal view and its filters in place.
struct ReferenceLink: View {
    var side: BoardPerspective = .white
    var personal: OpeningExplorer?
    var gameID: String?
    var localOnly = false
    var begin: (() throws -> AnalysisBoard)?
    @State private var board: AnalysisBoard?
    @State private var failed = false

    var body: some View {
        Button(begin == nil ? "Reference games" : "Find position", systemImage: "books.vertical") {
            do { board = try begin?() ?? AnalysisBoard() }
            catch { failed = true }
        }
        .buttonStyle(DeskButton())
        .alert("Couldn’t replay this position", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
        .workspaceDestination(item: $board) { root in
            ReferenceBrowser(side: side, personal: personal, gameID: gameID, tree: root,
                             mode: begin == nil ? 0 : 1, localOnly: localOnly)
        }
    }
}

@MainActor @Observable
final class ReferenceShelf {
    private(set) var sources = [ReferenceSource]()
    var selected = ""
    var notice: String?
    private(set) var activity: String?
    var busy: Bool { activity != nil }
    var progress: ReferenceProgress?
    var running = false
    private(set) var catalogUnavailable = false
    private(set) var work: Task<Void, Never>?
    private var activeImport: UUID?
    private var snapshot: Data?
    private let folder: URL
    private nonisolated static let catalog = "collections-v2.json"

    init(folder: URL = AppPaths.references) { self.folder = folder }

    // Review links still resolve against all sources. New searches and
    // position indexes can use only complete, active collections.
    var collections: [ReferenceSource] { sources.filter { !$0.isArchive } }
    var source: ReferenceSource? { collections.first { $0.id == selected } }
    var index: ReferenceIndex? { source.map { ReferenceIndex(source: $0, directory: folder) } }

    private nonisolated static func readCatalog(in folder: URL) throws -> Data? {
        do { return try Data(contentsOf: folder.appendingPathComponent(catalog)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private nonisolated static func decode(_ data: Data?) throws -> [ReferenceSource] {
        guard let data else { return [] }
        let decoded = try JSONDecoder().decode([ReferenceSource].self, from: data)
        guard Set(decoded.map(\.id)).count == decoded.count, decoded.allSatisfy({ source in
            source.file.isFileURL && source.file.pathExtension == "stgames" &&
            (1...Int(Int32.max) + 1).contains(source.count) &&
            source.id.utf8.count == 64 && source.id.allSatisfy { $0.isASCII && $0.isHexDigit }
        }) else { throw CocoaError(.fileReadCorruptFile) }
        return decoded
    }

    nonisolated static func linkedCollections(in folder: URL = AppPaths.references) async -> Set<String> {
        guard let sources = try? decode(readCatalog(in: folder)) else { return [] }
        return Set(sources.filter { !Task.isCancelled && (try? $0.checkFile()) != nil }.map(\.id))
    }

    nonisolated static func availablePacks(in folder: URL = AppPaths.references) async throws -> Int {
        let sources = try decode(readCatalog(in: folder))
        return Set(sources.compactMap { source -> String? in
            guard !source.isArchive, let pack = source.pack, (try? source.checkFile()) != nil else { return nil }
            return pack.id
        }).count
    }

    func load() {
        do {
            snapshot = try Self.readCatalog(in: folder)
            sources = try Self.decode(snapshot)
            selected = collections.first?.id ?? ""
            catalogUnavailable = false
            notice = nil
        } catch {
            sources = []
            selected = ""
            catalogUnavailable = true
            notice = "Can’t read the collection list. Restore a backup before adding games."
        }
    }

    private func save(_ updated: [ReferenceSource]) throws {
        guard !catalogUnavailable, try Self.readCatalog(in: folder) == snapshot else {
            catalogUnavailable = true
            throw CocoaError(.fileWriteFileExists, userInfo: [
                NSLocalizedDescriptionKey: "The collection list changed. Reopen Reference games."
            ])
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoded = try JSONEncoder().encode(updated)
        try snapshot?.write(to: folder.appendingPathComponent("collections-v2.previous.json"), options: .atomic)
        try encoded.write(to: folder.appendingPathComponent(Self.catalog), options: .atomic)
        snapshot = encoded
        sources = updated
        NotificationCenter.default.post(name: .referenceReviewsChanged, object: nil)
    }

    func choose() {
        guard !busy, !running, !catalogUnavailable else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "pgn") ?? .data]
        panel.allowsMultipleSelection = true
        panel.message = "Add completed games to Reference games. Your original PGNs stay in place."
        panel.prompt = "Import PGN"
        guard panel.runModal() == .OK else { return }
        add(panel.urls.map(Addition.file))
    }

    enum Addition {
        case file(URL), lichess(ReferencePack)

        var name: String {
            switch self {
            case .file(let url): url.lastPathComponent
            case .lichess(let pack): pack.name
            }
        }
    }

    func add(_ additions: [Addition]) {
        guard !busy, !running, !catalogUnavailable, let first = additions.first else { return }
        activity = first.name
        notice = nil
        let directory = folder.appendingPathComponent("Collections")
        work = Task(priority: .utility) {
            defer { activity = nil; activeImport = nil; work = nil }
            var messages = [String]()
            for item in additions {
                guard !Task.isCancelled, !catalogUnavailable else { break }
                let token = UUID()
                activeImport = token
                let name = item.name
                activity = "Adding \(name)…"
                let report: @Sendable (Int, Int) -> Void = { [weak self] accepted, skipped in
                    Task { @MainActor in
                        guard let self, self.activeImport == token else { return }
                        self.activity = "\(name) · \(accepted.formatted()) games · \(skipped.formatted()) skipped"
                    }
                }
                do {
                    let candidate: ReferenceSource
                    switch item {
                    case .file(let file):
                        candidate = try await ReferenceSource.importPGN(file, directory: directory, progress: report)
                    case .lichess(let pack):
                        candidate = try await ReferenceSource.download(pack, directory: directory, progress: report)
                    }
                    try Task.checkCancellation()
                    if let existing = collections.first(where: { $0.id == candidate.id }),
                       (try? existing.checkFile()) != nil {
                        selected = existing.id
                        messages.append("Already added · \(existing.name)")
                        continue
                    }
                    guard !sources.contains(where: { $0.isArchive && $0.id == candidate.id }) else {
                        throw CocoaError(.fileWriteFileExists)
                    }
                    try save(sources.filter { $0.id != candidate.id } + [candidate])
                    selected = candidate.id
                    messages.append("\(name) · \(candidate.count.formatted()) games added · \(candidate.skipped.formatted()) skipped")
                } catch {
                    if Task.isCancelled { break }
                    messages.append("\(name) · \(error.localizedDescription)")
                }
            }
            if Task.isCancelled { messages.append("Cancelled. Previously added collections are available.") }
            notice = messages.isEmpty ? nil : messages.joined(separator: "\n")
        }
    }

    func unlink() {
        guard !running, !busy, !catalogUnavailable, let index else { return }
        do {
            try save(sources.filter { $0.id != selected })
            selected = collections.first?.id ?? ""
            try index.remove()
            notice = nil
        } catch { notice = error.localizedDescription }
    }

    func start() {
        guard !running, !busy, !catalogUnavailable, let index else { return }
        let countsOnly = progress?.rebuilding == true
        running = true
        notice = nil
        work = Task(priority: .utility) {
            defer { running = false; work = nil }
            do {
                while !Task.isCancelled {
                    let batch = try await index.advance()
                    progress = batch
                    if batch.complete || (countsOnly && !batch.rebuilding) { return }
                }
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
    }

    func stop() { work?.cancel() }
}

struct ReferenceBrowser: View {
    let side: BoardPerspective
    let personal: OpeningExplorer?
    let gameID: String?
    @State var tree: AnalysisBoard
    @State var mode: Int
    var localOnly = false
    @Environment(OnlinePlay.self) private var play
    @Environment(ExplorerSession.self) private var explorer
    @State private var database: ExplorerSource?
    @Environment(Library.self) private var library
    @State private var shelf = ReferenceShelf()
    @State private var filter = ReferenceFilter()
    @State private var pattern = ReferencePattern()
    @State private var patternSearch: UUID?
    @State private var checked = 0
    @State private var pages = [-1]
    @State private var matches: ReferenceMatches?
    @State private var rows = [ReferenceSummary]()
    @State private var loading = false
    @State private var message: String?
    @State private var selection: ReferenceSummary?
    @State private var playback: ReferenceGame?
    @State private var ply = 0
    @State private var puzzles = false
    @State private var adding = false
    @State private var confirmIndex = false
    @State private var confirmRemoval = false
    @Environment(\.closeWorkspace) private var dismiss

    private var supportsExplorer: Bool {
        guard !play.locked, !localOnly, personal?.includesLocalOnly != true else { return false }
        if let gameID { return library.gamesByID[gameID]?.requiresLocalAnalysis == false }
        return true
    }

    private var allowsExplorer: Bool { library.showsOpeningNames && supportsExplorer }
    private var usingExplorer: Bool { mode == 1 && database != nil && allowsExplorer }
    private var position: Position { tree.position }
    private var path: ArraySlice<Move> { tree.history.moves.suffix(tree.ply) }

    private struct Search: Equatable {
        let source: ReferenceSource?
        let filter: ReferenceFilter
        let mode: Int
        let path: ArraySlice<Move>
        let pattern: ReferencePattern?
    }

    private struct Request: Equatable {
        let search: Search
        let after: Int
        let refresh: Int
        let patternSearch: UUID?
    }

    var body: some View {
        browser.workspaceDestination(isPresented: $puzzles) {
            let selected = playback == nil ? nil : selection
            ReferencePuzzles(sources: shelf.sources, source: shelf.source,
                             rows: selected.map { [$0] } ?? Array(rows.prefix(50)),
                             fromGame: selected != nil) { puzzles = false }
        }
    }

    @ViewBuilder private var browser: some View {
        let search = Search(source: usingExplorer ? nil : shelf.source, filter: filter, mode: mode, path: path,
                            pattern: mode == 2 ? pattern : nil)
        let request = Request(search: search, after: pages.last ?? -1,
                              refresh: mode != 1 ? 0 : (shelf.running ? (shelf.progress?.indexed ?? 0) / 20_000 : shelf.progress?.cursor ?? -1),
                              patternSearch: patternSearch)
        VStack(alignment: .leading, spacing: 12) {
            header
            if let activity = shelf.activity {
                HStack {
                    ProgressView().controlSize(.small).accessibilityLabel("Adding a reference collection")
                    Text(activity).monospacedDigit().lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Cancel") { shelf.stop() }.buttonStyle(DeskButton()).keyboardShortcut(.cancelAction)
                }.deskPanel(10)
            } else if let notice = shelf.notice {
                ScrollView {
                    Text(notice).foregroundStyle(Desk.accent).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 58).fixedSize(horizontal: false, vertical: true)
            }
            if let game = playback, let selection {
                replay(game, summary: selection)
            } else {
                if !shelf.collections.isEmpty && !usingExplorer { sourceControls }
                filters
                if let message { Text(message).foregroundStyle(Desk.accent) }
                if mode == 2, !shelf.collections.isEmpty {
                    ReferencePatternEditor(position: position, side: side, pattern: $pattern,
                        searching: loading && patternSearch != nil, submitted: patternSearch != nil,
                        checked: checked, search: {
                            pages = [-1]
                            patternSearch = UUID()
                        }, stop: { patternSearch = nil }) {
                            results
                        }
                } else if mode != 1 {
                    if shelf.collections.isEmpty { noCollection } else { results }
                } else {
                    positionSearch
                }
            }
        }
        .padding(20).background(Desk.base)
        .analysisHost(playback == nil ? "Back to position" : "Back to game")
        .onAppear { if shelf.sources.isEmpty { shelf.load() } }
        .onDisappear { shelf.stop() }
        .onChange(of: mode) { database = nil }
        .onChange(of: allowsExplorer) { if !allowsExplorer { database = nil } }
        .onChange(of: search) { pages = [-1]; selection = nil; patternSearch = nil }
        .task(id: shelf.source) {
            shelf.progress = nil
            do {
                let status = try await shelf.index?.status()
                if !Task.isCancelled { shelf.progress = status }
            } catch {
                if !Task.isCancelled { shelf.notice = error.localizedDescription }
            }
        }
        .task(id: request) { await run(request) }
        .task(id: selection?.id) {
            guard playback == nil, let selection, let source = shelf.source else { return }
            do {
                let game: ReferenceGame
                if mode == 2 { game = try await source.replay(selection, matching: pattern) }
                else { game = try await source.replay(selection, matching: mode == 1 ? position : nil) }
                try Task.checkCancellation()
                ply = selection.ply
                playback = game
            } catch {
                if !Task.isCancelled { message = error.localizedDescription; self.selection = nil }
            }
        }
        .alert(shelf.progress?.rebuilding == true ? "Rebuild move counts?" : "Build a position index?", isPresented: $confirmIndex) {
            Button("Continue") { shelf.start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            let bytes = Int64(shelf.source?.count ?? 0) * 5_000
            let estimate = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            if shelf.progress?.rebuilding == true {
                Text("Rebuild counts for existing positions only. Freed space can be reused inside the index. The file may stay the same size. Pause or close to keep completed batches. Search stays available.")
            } else {
                Text("Allow roughly \(estimate) in total. Large collections can take hours. Go back or press Pause to stop after the last saved batch. Browse works without an index.")
            }
        }
        .alert("Remove this collection?", isPresented: $confirmRemoval) {
            Button("Remove", role: .destructive) { shelf.unlink() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes the link and search index. Local files and practice history stay on this Mac. Linked reviews may pause until you add the collection again.") }
    }

    private var header: some View {
        HStack(spacing: 8) {
            WorkspaceBackButton(playback == nil ? "Back" : "Results",
                                escape: !shelf.busy && !adding && !(mode == 2 && loading)) {
                if playback == nil { dismiss() }
                else { playback = nil; selection = nil }
            }
            Text("Reference games").font(.displayTitle)
            Spacer()
            if let game = playback, selection != nil {
                AnalysisLink(title: "Analyze from here", side: side, reference: true) {
                    try AnalysisBoard(line: LabLine.reference(game, at: ply))
                }
            } else if mode == 1 {
                let fromReference = gameID == nil && personal == nil
                AnalysisLink(title: "Analyze from here", side: side, library: fromReference ? nil : library,
                             gameID: gameID, reference: fromReference) {
                    try AnalysisBoard(line: tree.history)
                }
            }
            Button("Puzzles", systemImage: "puzzlepiece") { puzzles = true }
                .disabled(loading || shelf.busy || shelf.running)
            if playback == nil && (mode == 1 || !shelf.collections.isEmpty) {
                Button("Add collection", systemImage: "plus") { adding = true }
                    .disabled(selection != nil || shelf.running || shelf.busy || shelf.catalogUnavailable)
                    .popover(isPresented: $adding, arrowEdge: .bottom) {
                        collectionChoices.padding(18).frame(width: 500).background(Desk.base)
                    }
            }
        }
        .buttonStyle(DeskButton())
    }

    private var positionSearch: some View {
        HStack(spacing: 18) {
            VStack {
                ChessBoard(position: position, side: side, highlight: tree.lastMove,
                           play: tree.canPlay ? { follow($0) } : nil)
                    .onChange(of: position, initial: true) { _, board in
                        Task { _ = try? await ReferencePuzzleStore.shared.expose(board) }
                    }
                HStack {
                    Button("Reset") { tree.goBack(to: 0) }.disabled(path.isEmpty)
                    Button("Back", systemImage: "chevron.left") { tree.goBack(to: tree.ply - 1) }
                        .disabled(path.isEmpty).keyboardShortcut(.leftArrow, modifiers: [])
                    Button("Forward", systemImage: "chevron.right") {
                        if let move = tree.continuations.first { follow(move) }
                    }.disabled(tree.continuations.isEmpty).keyboardShortcut(.rightArrow, modifiers: [])
                    Spacer()
                    Text(tree.canPlay ? "\(position.turn.rawValue.capitalized) to move" : "End of line").font(.headline)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                if allowsExplorer {
                    Picker("Opening database", selection: $database) {
                        Text("Local").tag(nil as ExplorerSource?)
                        ForEach(ExplorerSource.allCases, id: \.self) { source in
                            Text(source.rawValue.capitalized).tag(Optional(source))
                        }
                    }.deskSegments().labelsHidden().disabled(shelf.busy || shelf.running)
                } else if supportsExplorer {
                    HiddenOpening(library: library)
                }
                if let personal, path.isEmpty, tree.canPlay, !personal.branches.isEmpty {
                    Text("Your \(personal.reached) games · Wins / Draws / Losses")
                        .font(.caption).foregroundStyle(Desk.muted)
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(personal.branches) { choice in
                                Button("\(choice.san)   \(choice.wins) / \(choice.draws) / \(choice.losses)") {
                                    follow(choice.move)
                                }.buttonStyle(DeskButton())
                            }
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                }
                if usingExplorer, let database {
                    ExplorerPanel(source: database, board: position, session: explorer, canPlay: tree.canPlay, follow: follow)
                } else if shelf.collections.isEmpty {
                    noCollection
                } else {
                    branches
                    results
                }
            }.frame(width: 360)
        }
    }

    @ViewBuilder private var noCollection: some View {
        if shelf.catalogUnavailable {
            EmptyPane("Collection list unavailable", systemImage: "externaldrive.badge.exclamationmark")
        } else if mode == 1 {
            EmptyPane("Find matching games", systemImage: "books.vertical",
                description: Text("Use Add collection, then build a position index. You can keep exploring this board offline."))
        } else {
            ScrollView {
                collectionChoices.frame(maxWidth: 540).padding(.vertical, 24)
                    .frame(maxWidth: .infinity).disabled(shelf.busy)
            }
        }
    }

    private var collectionChoices: some View {
        ReferenceCollections(sources: shelf.sources, download: { pack in
            adding = false
            shelf.add([.lichess(pack)])
        }, choose: {
            adding = false
            shelf.choose()
        })
    }

    private var sourceControls: some View {
        HStack(spacing: 12) {
            Picker("Collection", selection: Binding(get: { shelf.selected }, set: {
                shelf.notice = nil; shelf.selected = $0
            })) {
                ForEach(shelf.collections) { Text($0.name).tag($0.id) }
            }.labelsHidden().frame(maxWidth: 240).disabled(shelf.running || shelf.busy)
            VStack(alignment: .leading, spacing: 3) {
                if let source = shelf.source, mode == 2 {
                    Text("\(source.count.formatted()) games · \(source.skipped.formatted()) skipped on import")
                    Text("Pattern search includes all imported games").font(.caption).foregroundStyle(Desk.muted)
                } else if let source = shelf.source, let progress = shelf.progress {
                    Text("\(progress.indexed.formatted()) of \(source.count.formatted()) games indexed · \(source.skipped.formatted()) skipped on import")
                        .monospacedDigit()
                    let size = ByteCountFormatter.string(fromByteCount: Int64(progress.bytes), countStyle: .file)
                    Text(progress.rebuilding
                         ? "Move counts · \(progress.summarized.formatted()) of \(progress.batches.formatted()) batches · \(size)"
                         : progress.complete ? "Complete · \(size) · \(progress.skipped.formatted()) excluded" : "Partial · \(size) · Position search covers indexed games only")
                        .font(.caption).foregroundStyle(Desk.muted)
                } else { Text("Checking collection…").foregroundStyle(Desk.muted) }
            }
            Spacer()
            if shelf.running {
                ProgressView().controlSize(.small)
                Button("Pause") { shelf.stop() }.buttonStyle(DeskButton())
            } else if mode != 2, let progress = shelf.progress, !progress.complete {
                Button(progress.rebuilding ? "Rebuild counts" : progress.indexed == 0 ? "Build index" : "Resume index") { confirmIndex = true }
                    .buttonStyle(DeskButton()).disabled(shelf.busy || shelf.catalogUnavailable)
                    .help("Build while the browser is open. Large collections can take hours and several GB. Close to pause.")
            }
            Button("Remove collection", systemImage: "trash") { confirmRemoval = true }
                .labelStyle(.iconOnly).disabled(shelf.busy || shelf.running || shelf.catalogUnavailable)
        }
    }

    private var filters: some View {
        HStack {
            DeskTabs(title: "Search mode", options: shelf.collections.isEmpty ? ["Browse", "Position"] : ["Browse", "Position", "Pattern"],
                     selection: $mode)
            if !shelf.collections.isEmpty && !usingExplorer {
                Divider().frame(height: 22)
                TextField("Player", text: $filter.player)
                TextField("Event", text: $filter.event)
                TextField("Year", text: $filter.year).frame(width: 68)
                Picker("Result", selection: $filter.result) {
                    Text("Any result").tag("")
                    Text("White wins").tag("1-0")
                    Text("Draw").tag("1/2-1/2")
                    Text("Black wins").tag("0-1")
                }.labelsHidden().fixedSize()
                Button("Clear") { filter = .init() }.disabled(filter == ReferenceFilter())
            } else {
                Spacer()
            }
        }
        .padding(.horizontal, 10).background(Desk.surface)
    }

    private func run(_ request: Request) async {
        loading = true
        rows = []
        matches = nil
        message = nil
        checked = 0
        defer { if !Task.isCancelled { loading = false } }
        guard let source = request.search.source else { return }
        do {
            if let pattern = request.search.pattern {
                guard let token = request.patternSearch else { return }
                let games = try await source.search(pattern, filter: request.search.filter, after: request.after) { count in
                    Task { @MainActor in
                        if token == patternSearch && pages.last == request.after { checked = count }
                    }
                }
                try Task.checkCancellation()
                rows = games
                return
            }
            try await Task.sleep(for: .milliseconds(220))
            if request.search.mode == 0 {
                let games = try await source.browse(request.search.filter, after: request.after)
                try Task.checkCancellation()
                rows = games
            } else if let index = shelf.index, try await index.status().indexed > 0 {
                let result = try await index.lookup(position, filter: request.search.filter, after: request.after)
                try Task.checkCancellation()
                matches = result
                rows = result.games
            }
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    private func follow(_ move: Move) {
        tree.play(move)
    }

    @ViewBuilder private var branches: some View {
        if let matches, matches.position == position {
            HStack {
                Text("\(matches.total.formatted()) reference games").font(.headline)
                Spacer()
                Text("White wins / Draws / Black wins").font(.caption).foregroundStyle(Desk.muted)
            }
            if !matches.branches.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(matches.branches) { branch in
                            ReferenceMoveRow(board: position, branch: branch, total: matches.total - matches.ended, follow: follow)
                        }
                    }
                }.frame(maxHeight: 142).disabled(!tree.canPlay)
            }
            if matches.ended > 0 { Text("\(matches.ended) ended here").font(.caption) }
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 6) {
            if loading {
                ProgressView("Searching…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                let needsIndex = mode == 1 && shelf.progress?.indexed ?? 0 == 0
                EmptyPane(needsIndex ? "Index games to search positions" : message == nil ? "No matching games" : "Search unavailable",
                    systemImage: needsIndex ? "externaldrive" : "magnifyingglass",
                    description: Text(needsIndex ? "Browse remains available while indexing." :
                        mode == 2 ? "Try changing the pattern or filters." : "Try another move, filter or collection."))
            } else {
                List(rows.prefix(50)) { row in
                    Button { selection = row } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(row.white)  –  \(row.black)").font(.headline).lineLimit(1)
                                Text("\(row.event) · \(row.year.map(String.init) ?? "Undated")")
                                    .foregroundStyle(Desk.muted).lineLimit(1)
                            }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text(row.result)
                                if mode == 2 {
                                    Text(row.ply == 0 ? "Start" : "Ply \(row.ply)").font(.caption).foregroundStyle(Desk.muted)
                                }
                            }.monospacedDigit()
                        }.padding(.vertical, 6).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.listStyle(.plain).scrollContentBackground(.hidden).background(Desk.surface).disabled(shelf.busy)
            }
            HStack {
                Text("Page \(pages.count)").font(.callout).foregroundStyle(Desk.muted)
                Spacer()
                Button("Previous") { pages.removeLast() }.disabled(pages.count <= 1 || loading)
                Button("Next") { if rows.count > 50 { pages.append(rows[49].id) } }.disabled(rows.count <= 50 || loading)
            }
        }
    }

    private func replay(_ game: ReferenceGame, summary: ReferenceSummary) -> some View {
        HStack(spacing: 18) {
            VStack {
                ChessBoard(position: game.positions[ply], side: side, highlight: ply > 0 ? game.moves[ply - 1] : nil,
                           replayPly: ply, sound: .replay, inspectPieces: true)
                    .onChange(of: ply, initial: true) { _, index in
                        if let source = shelf.source {
                            Task {
                                try? await ReferencePuzzleStore.shared.expose(game.positions[index],
                                    digest: source.id, row: summary.id, lichessID: game.lichessID)
                            }
                            library.sawLabBoard(game.positions[index], source: .reference(source.id, summary.id, index),
                                                screen: .reference, ply: index)
                        }
                    }
                HStack(spacing: 16) {
                    Button("Previous", systemImage: "chevron.left") { ply -= 1 }.disabled(ply == 0)
                        .keyboardShortcut(.leftArrow, modifiers: [])
                    Text("\(ply) / \(game.moves.count)").monospacedDigit()
                    Button("Next", systemImage: "chevron.right") { ply += 1 }.disabled(ply == game.moves.count)
                        .keyboardShortcut(.rightArrow, modifiers: [])
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                if let source = shelf.source {
                    ReferenceStudyLink(library: library, source: source, summary: summary, ply: ply, side: side)
                        .id(ply)
                    LabReferenceStart(game: game, source: source, row: summary.id, ply: ply)
                        .id(ply)
                }
                Text(shelf.source?.name ?? "").font(Desk.caption).foregroundStyle(Desk.accent)
                Text("\(summary.white)  –  \(summary.black)").font(.title3.bold())
                Text("\(summary.event) · \(summary.year.map(String.init) ?? "Undated") · \(summary.result)")
                    .foregroundStyle(Desk.muted)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(game.moves.indices, id: \.self) { index in
                                Button { ply = index + 1 } label: {
                                    let p = game.positions[index]
                                    let number = p.fen.split(separator: " ").last ?? "1"
                                    HStack {
                                        Text(String(number) + (p.turn == .white ? "." : "…")).foregroundStyle(.secondary)
                                        Text(game.san[index])
                                        Spacer()
                                        if index + 1 == summary.ply { Image(systemName: "scope").accessibilityLabel("Matched position") }
                                    }.padding(6).background(ply == index + 1 ? Desk.accent.opacity(0.15) : .clear)
                                }.buttonStyle(.plain).id(index)
                            }
                        }
                    }.onChange(of: ply, initial: true) { _, next in proxy.scrollTo(max(0, next - 1), anchor: .center) }
                }
            }.deskPanel().frame(width: 310)
        }
    }
}

private struct ReferenceStudyLink: View {
    let library: Library
    let source: ReferenceSource
    let summary: ReferenceSummary
    let ply: Int
    let side: BoardPerspective
    @State private var diagram = false

    var body: some View {
        if ply > 128 {
            Toggle("Save only the diagram", isOn: $diagram).toggleStyle(.checkbox)
            Text("Studies support up to 128 plies. A diagram keeps the source but omits earlier moves.")
                .font(.caption).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
        }
        StudyLink(library: library, side: side, prepare: {
            try await source.study(summary, at: ply, diagram: ply > 128)
        })
        .disabled(ply > 128 && !diagram)
    }
}
