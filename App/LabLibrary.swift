import SwiftUI
import UniformTypeIdentifiers
import TrainerCore

struct LabSaveButton: View {
    let library: Library
    let item: LibraryGame
    let ply: Int
    @Environment(LocalEngine.self) private var engine
    @State private var loading = false
    @State private var notice: String?

    var body: some View {
        if library.lab.hasSaved(game: item.id, ply: ply) {
            Text("Saved in Endgame Lab")
                .font(.callout).foregroundStyle(Desk.muted)
        } else {
            Button(loading ? "Cancel check" : "Save to Endgame Lab") { loading.toggle() }
                .task(id: loading) {
                    guard loading else { return }
                    defer { loading = false }
                    do { try await library.saveLabPosition(item, ply: ply, using: engine) }
                    catch { if !Task.isCancelled { notice = error.localizedDescription } }
                }
            if let notice { Text(notice).font(.caption) }
        }
    }
}

struct LabLibrary: View {
    let library: Library
    let sources: [ReferenceSource]
    let settings: LabSettings
    @Binding var scanning: Bool
    @Binding var paused: Bool
    @Binding var notice: String?
    @Environment(LocalEngine.self) private var engine
    @Environment(\.openLab) private var open
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var query = LabSearch()
    @State private var selected: LabMatch?
    @State private var launching: LabMatch?
    @State private var results = [LabMatches]()
    @State private var linked = [String:String]()
    @State private var published: Request?

    private struct Request: Equatable {
        let query: LabSearch
        let hidden: Set<String>
        let count: Int
        let scanning: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let selected, library.lab.contains(selected), library.canPreviewLab(selected.seed.line.board) {
                LabDetails(match: selected, details: selected.metadata, available: available(selected.seed),
                           close: { self.selected = nil }, save: { details in
                    try checkLabSource(selected.seed)
                    try library.updateLabMetadata(details, for: selected)
                    published = nil
                    self.selected = nil
                }, related: { filter in
                    query = filter
                    self.selected = nil
                }, practice: { launching = selected })
            } else {
                HStack {
                    Text("Endgame positions").font(.displayTitle)
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                SegmentedChoice(title: "Positions", selection: $importing,
                                options: [("Library", false), ("Add study", true)])
                if importing {
                    LabImporter(library: library) {
                        query = LabSearch()
                        importing = false
                        notice = nil
                    }
                } else {
                    browser
                }
            }
            if let notice { Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }.padding(22).frame(width: 740, height: 540).background(Desk.base)
        .disabled(launching != nil)
        .overlay {
            if launching != nil {
                Button("Cancel check") { launching = nil }.keyboardShortcut(.cancelAction).deskPanel()
            }
        }
        .task(id: launching?.id) {
            guard let launching else { return }
            defer { if !Task.isCancelled { self.launching = nil } }
            await start(launching)
        }
    }

    private var browser: some View {
        // Scan batches append entries. Editing and importing reopen this view.
        // Unrelated analysis saves should never keep restarting a search.
        let request = Request(query: query, hidden: library.hiddenLabBoards, count: library.lab.catalogCount,
                              scanning: scanning)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Search titles, sources, concepts, notes or FEN", text: $query.text)
                    .textFieldStyle(.roundedBorder)
                LabFilters(query: $query)
                if query != LabSearch() { Button("Clear") { query = LabSearch() } }
            }
            if !filters.isEmpty {
                Text(filters).foregroundStyle(Desk.muted).font(.callout).lineLimit(2)
            }
            if library.lab.current != nil || library.practice.daily != nil {
                Text("Finish or end your saved attempt before starting another position.").foregroundStyle(Desk.muted)
            }
            if published == request {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(results) { group in
                            if let first = group.choices.first {
                                row(first)
                                if group.choices.count > 1 {
                                    DisclosureGroup("Other matching sources (\(group.choices.count - 1))") {
                                        ForEach(group.choices.dropFirst()) { choice in row(choice) }
                                    }
                                }
                                Divider()
                            }
                        }
                    }
                }
                .overlay {
                    if results.isEmpty {
                        EmptyPane("No matching positions", systemImage: "book.closed",
                            description: Text("Try another search, add a study or save a position from Games."))
                    }
                }
            } else {
                ProgressView("Searching positions…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if sources.contains(where: { !$0.isArchive }) { collections }
        }
        .task(id: request) {
            do {
                if !request.query.text.isEmpty && published?.query.text != request.query.text {
                    try await Task.sleep(for: .milliseconds(120))
                }
                let names = await Self.availableSources(sources)
                let matches = try await library.lab.search(request.query, linked: names, hidden: request.hidden)
                try Task.checkCancellation()
                guard query == request.query, request.count == library.lab.catalogCount,
                      request.hidden == library.hiddenLabBoards, request.scanning == scanning else { return }
                linked = names
                results = matches
                published = request
            } catch is CancellationError { }
            catch { notice = error.localizedDescription }
        }
    }

    private var filters: String {
        var labels = [String]()
        if query.origin != .any { labels.append(query.origin.rawValue) }
        if query.material != .any { labels.append(query.material.rawValue) }
        if query.activity != .any { labels.append(query.activity.rawValue) }
        if let goal = query.goal { labels.append(goal == .win ? "Convert a win" : "Defend a draw") }
        if let exact = query.exact { labels.append(exact ? "Exact tablebase" : "Engine estimate") }
        if !query.concept.isEmpty { labels.append("Concept · " + query.concept) }
        if !query.collection.isEmpty { labels.append("Collection · " + query.collection) }
        if query.order != .added { labels.append(query.order.rawValue) }
        return labels.joined(separator: " · ")
    }

    nonisolated static func availableSources(_ sources: [ReferenceSource]) async -> [String:String] {
        var names = [String:String]()
        for source in sources where !Task.isCancelled {
            if (try? source.checkFile()) != nil { names[source.id] = source.name }
        }
        return names
    }

    private func row(_ match: LabMatch) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(match.metadata.title).font(.headline).lineLimit(1)
                let side = match.seed.side == .white ? "White" : "Black"
                Text("\(side) to move · \(match.material)\(match.due ? " · Due" : "")")
                    .foregroundStyle(Desk.muted).font(.callout)
                let source = match.metadata.source.isEmpty ? match.provenance : match.metadata.source
                if source != match.metadata.title { Text(source).font(.callout).lineLimit(1) }
            }
            Spacer()
            Button("Details") { preview(match) }.accessibilityHint("View the board and edit study details")
            Button("Practice") { launching = match }.disabled(!available(match.seed))
                .help(match.practiceHelp)
        }
        .accessibilityElement(children: .contain)
    }

    private var collections: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Linked collections").font(.headline)
                Spacer()
                Button(scanning ? "Pause scan" : paused ? "Resume scan" : "Scan next batch") {
                    paused = scanning
                    scanning.toggle()
                }
            }
            ScrollView {
                ForEach(sources.filter { !$0.isArchive }) { source in
                    let state = library.lab.scan(source.id)
                    HStack {
                        Text(source.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(linked[source.id] == nil ? "Reconnect in Games" :
                                state.complete ? "Complete · \(state.checked) checked" : "Partial · \(state.checked) checked of \(source.count)")
                            .monospacedDigit().foregroundStyle(Desk.muted)
                    }.font(.callout)
                }
            }.frame(height: min(60, CGFloat(sources.count) * 22))
            Text("Only completed games are checked. Each collection pauses at 16 queued endings. Some are held for later practice.")
                .font(.caption).foregroundStyle(Desk.muted)
        }
    }

    private func available(_ seed: LabExercise) -> Bool {
        library.practice.daily == nil && library.lab.current == nil &&
            library.validForLab(seed) && (seed.line.board.smallEnding || engine.url != nil)
    }

    private func preview(_ match: LabMatch) {
        do {
            let seed = match.seed
            try checkLabSource(seed)
            guard library.lab.contains(match),
                  library.sawLabBoard(seed.line.board, source: seed.source, screen: .study, ply: seed.line.moves.count)
            else { throw LabError.changed }
            notice = nil
            selected = match
        } catch { notice = error.localizedDescription }
    }

    private func start(_ match: LabMatch) async {
        do {
            let seed = match.seed
            try await seed.checkTables()
            try Task.checkCancellation()
            try checkLabSource(seed)
            guard library.lab.contains(match), library.canPreviewLab(seed.line.board), available(seed),
                  library.startLab(seed, selection: .chosen, settings: settings) else { throw LabError.changed }
            dismiss()
            open()
        } catch {
            if !Task.isCancelled { notice = error.localizedDescription }
        }
    }
}

struct LabFilters: View {
    @Binding var query: LabSearch
    var studies = false

    var body: some View {
        Menu {
            options("Source", $query.origin)
            options("Material", $query.material)
            options("Practice", $query.activity)
            if studies {
                StudyChoices(details: $query.phase, objective: $query.objective, filtering: true)
                Toggle("Match exact FEN including counters", isOn: $query.exactFEN)
            } else {
                Picker("Objective", selection: $query.goal) {
                    Text("All objectives").tag(nil as LabOutcome?)
                    Text("Convert a win").tag(LabOutcome.win)
                    Text("Defend a draw").tag(LabOutcome.draw)
                }
            }
            Picker("Evidence", selection: $query.exact) {
                Text("All evidence").tag(nil as Bool?)
                Text("Exact tablebase").tag(true)
                Text("Engine estimate").tag(false)
            }
            Divider()
            options("Sort by", $query.order)
        } label: {
            Label("Filters", systemImage: "line.3.horizontal.decrease.circle")
        }.fixedSize()
    }

    private func options<T: CaseIterable & Hashable & RawRepresentable>(_ title: String, _ selection: Binding<T>) -> some View
        where T.RawValue == String {
        Picker(title, selection: selection) {
            ForEach(Array(T.allCases), id: \.self) { Text($0.rawValue).tag($0) }
        }
    }
}

private struct LabImporter: View {
    let library: Library
    let saved: () -> Void
    @Environment(LocalEngine.self) private var engine
    @State private var details = LabMetadata()
    @State private var text = ""
    @State private var ply = 0
    @State private var working = false
    @State private var errorText: String?

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Add an offline study or one completed game. The side to move will play from the bottom.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("FEN or PGN").font(.headline)
                    Spacer()
                    Button("Open file…", action: choose)
                }
                TextEditor(text: $text).font(.body.monospaced()).accessibilityLabel("FEN or PGN")
                    .border(Desk.muted.opacity(0.3))
                HStack {
                    TextField("Start after", value: $ply, format: .number.grouping(.never)).frame(width: 64)
                    Stepper("Half-moves", value: $ply, in: 0...8192).labelsHidden()
                    Text("half-moves · use 0 for FEN").foregroundStyle(Desk.muted)
                }
                Text("For a nonzero half-move clock, include the game history in PGN.")
                    .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            }.frame(width: 286)
            ScrollView { LabFields(details: $details) }
        }.disabled(working)
        if let errorText { Text(errorText).font(.callout) }
        Button(working ? "Cancel" : "Verify and save") { working.toggle() }
            .disabled(details.title.isEmpty || text.isEmpty).buttonStyle(DeskButton(primary: true, wide: true))
            .task(id: working) {
                guard working else { return }
                defer { working = false }
                errorText = nil
                do {
                    let study = try await LabStudy.parse(name: details.title, original: Data(text.utf8), ply: ply)
                    try await library.saveStudy(study, metadata: details, using: engine)
                    saved()
                } catch {
                    if !Task.isCancelled { errorText = error.localizedDescription }
                }
            }
    }

    private func choose() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = ["fen", "pgn", "txt"].compactMap { UTType(filenameExtension: $0) }
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do {
            let bytes = try StudyDocument.readFile(url)
            guard !bytes.isEmpty, let input = String(data: bytes, encoding: .utf8) else { throw LabError.invalid }
            text = input
            if details.title.isEmpty { details.title = url.deletingPathExtension().lastPathComponent }
            errorText = nil
        } catch { errorText = "Choose a UTF-8 file up to 1 MB." }
    }
}

struct LabReplayControls: View {
    @Binding var ply: Int
    let range: ClosedRange<Int>

    var body: some View {
        // A held arrow can repeat before SwiftUI refreshes the disabled state.
        HStack {
            Button("Previous move") { ply = max(range.lowerBound, ply - 1) }
                .disabled(ply == range.lowerBound).keyboardShortcut(.leftArrow, modifiers: [])
            Text("\(ply - range.lowerBound) / \(range.upperBound - range.lowerBound)").monospacedDigit()
            Button("Next move") { ply = min(range.upperBound, ply + 1) }
                .disabled(ply == range.upperBound).keyboardShortcut(.rightArrow, modifiers: [])
        }
    }
}

struct LabSourceReplay: View {
    let seed: LabExercise
    let library: Library
    let runID: UUID
    @Environment(\.closeWorkspace) private var dismiss
    @State private var boardList = [Position]()
    @State private var moves = [Move]()
    @State private var ply = 0
    @State private var failed = false

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                WorkspaceBackButton { dismiss() }
                Text(seed.source.label).font(.headline).lineLimit(1)
                Spacer()
            }
            if boardList.indices.contains(ply) {
                ChessBoard(position: boardList[ply], side: seed.side,
                           highlight: ply > 0 ? moves[ply - 1] : nil, replayPly: ply)
                    .onChange(of: ply, initial: true) { _, value in
                        library.sawLabBoard(boardList[value], source: seed.source, screen: .source, ply: value, run: runID)
                    }
                LabReplayControls(ply: $ply, range: 0...moves.count)
            } else if failed {
                EmptyPane("Source unavailable", systemImage: "books.vertical")
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(24).background(Desk.base)
        .task {
            switch seed.source {
            case .personal(let id, let index):
                guard let game = library.gamesByID[id]?.game,
                      game.positions.indices.contains(index) else { failed = true; return }
                (boardList, moves, ply) = (game.positions, game.moves, index)
            case .reference(let id, _, let index):
                let shelf = ReferenceShelf()
                shelf.load()
                guard let source = shelf.sources.first(where: { $0.id == id }),
                      let game = try? await source.originalGame(seed.source) else { failed = true; return }
                (boardList, moves, ply) = (game.positions, game.moves, index)
            case .study: failed = true
            }
        }
    }
}
