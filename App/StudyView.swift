import SwiftUI
import TrainerCore

private extension LibraryGame {
    // Keep saved study titles based on the original source metadata.
    var opening: String {
        sparringFinish ?? game.tags["Opening"] ?? game.tags["ECO"] ?? "Unknown opening"
    }
}

extension Library {
    func removeFromRepertoire(_ chapter: Study) -> Bool {
        var study = chapter
        study.repertoireSide = nil
        return saveStudy(study, replacing: chapter.updated)
    }

    fileprivate func gameStudy(_ item: LibraryGame, at ply: Int) -> Study? {
        practice.studies.first { $0.gameID == item.id && $0.ply == ply }
            ?? Study(item: item, ply: ply, title: "\(item.opening) · \(item.date) · ply \(ply)")
    }

    func reviewStudy(_ item: LibraryGame, variation tree: AnalysisBoard) throws -> Study {
        try reviewLine(item, variation: tree).study
    }

    func reviewLine(_ item: LibraryGame, variation tree: AnalysisBoard) throws -> (study: Study, moves: [String]) {
        guard let fork = tree.gameFork, var study = gameStudy(item, at: fork),
              let line = tree.variations(after: fork).first(where: { steps in
                  steps.contains { $0.id == tree.currentID }
              }) else { throw LabError.invalid }
        // Add the displayed continuation, then return to the selected move.
        study.go([])
        try study.add(line.map(\.move), in: item)
        study.go(line.prefix(tree.ply - fork).map(\.move.uci))
        return (study, line.map(\.move.uci))
    }
}

struct ScheduleReviewLine: View {
    let library: Library
    let item: LibraryGame
    let tree: AnalysisBoard
    @AppStorage(TodayOptions.includeStudiesKey) private var includeStudies = true
    @State private var scheduled = false
    @State private var issue: String?
    @State private var confirm = false

    var body: some View {
        Button("Schedule this line", systemImage: "calendar.badge.plus") { schedule() }
            .buttonStyle(DeskButton(wide: true))
            .help("Save this variation to Studies and schedule your moves for recall.")
            .alert("Replace saved replies?", isPresented: $confirm) {
                Button("Cancel", role: .cancel) {}
                Button("Replace and reschedule") { schedule(replace: true) }
            } message: {
                Text("Changed answers restart recall for those positions. Unchanged decisions keep their dates.")
            }
        if let issue { Text(issue).font(.callout).foregroundStyle(Desk.warning) }
        if scheduled {
            Text(includeStudies ? "Scheduled for Today. Existing reviews keep their dates." : "Saved to study reviews.")
                .font(.callout).foregroundStyle(Desk.muted)
            if !includeStudies { Toggle("Include scheduled study lines in Today", isOn: $includeStudies) }
        }
    }

    private func schedule(replace: Bool = false) {
        issue = nil
        scheduled = false
        do {
            library.finishPendingWrite()
            let (study, moves) = try library.reviewLine(item, variation: tree)
            let drill = try StudyDrill(study: study, item: item, side: item.side, start: [], lines: [moves])
            if !replace && library.practice.changedResponses(in: drill) > 0 { confirm = true; return }
            guard library.showsOpeningNames, library.saveStudy(study, scheduling: drill) else {
                issue = "Couldn’t schedule this line."
                return
            }
            scheduled = true
        } catch {
            issue = error.localizedDescription
        }
    }
}

struct StudyLink: View {
    let library: Library
    var item: LibraryGame?
    var ply = 0
    var seed: Study?
    var side: BoardPerspective?
    var repertoire = false
    var resumePath: [String]?
    var label: String?
    var prepare: (() async throws -> Study)?
    @State private var prepared: Study?
    @State private var loading = false
    @State private var issue: String?
    @Environment(\.isEnabled) private var enabled
    @State private var showing = false
    @State private var opened = Date.now

    var body: some View {
        Button(label ?? (repertoire ? "Repertoire" : seed != nil || prepare != nil ? "Save to Studies" : item == nil ? "Studies" : "Study"),
               systemImage: repertoire ? "point.3.connected.trianglepath.dotted" : "book.closed") {
            opened = .now
            if prepare != nil { loading = true } else { showing = true }
        }
        .buttonStyle(DeskButton())
        .disabled(loading)
        .task(id: loading) {
            guard loading, let prepare else { return }
            defer { loading = false }
            do {
                let value = try await prepare()
                guard !Task.isCancelled, enabled else { return }
                prepared = value
                showing = true
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
        .alert("Couldn’t prepare study", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") {}
        } message: { Text(issue ?? "") }
        .workspaceDestination(isPresented: $showing) {
            Notebook(library: library, item: item, ply: ply, opened: opened, seed: seed, prepared: prepared,
                     side: side, repertoire: repertoire, resumePath: resumePath)
                .analysisHost("Back to study")
        }
    }
}

struct StudyLibraryPage: View {
    let library: Library
    var repertoire = false
    @State private var opened = Date.now

    var body: some View {
        Notebook(library: library, item: nil, ply: 0, opened: opened, seed: nil,
                 side: nil, repertoire: repertoire, resumePath: nil, isRoot: true)
    }
}

private struct Notebook: View {
    let library: Library
    let item: LibraryGame?
    let ply: Int
    let opened: Date
    let seed: Study?
    var prepared: Study?
    let side: BoardPerspective?
    let repertoire: Bool
    let resumePath: [String]?
    var isRoot = false
    @State private var selected: Study?
    @State private var directFromGame = false
    @State private var query = LabSearch()
    @State private var lines = false
    @State private var chapterSide = BoardPerspective.white
    @State private var chapterName = ""
    @State private var addingChapter = false
    @State private var creating: StudySetup.Origin?
    @State private var initialized = false
    @State private var remove: Study?
    @State private var error = false
    @Environment(\.closeWorkspace) private var dismiss
    @Environment(\.chessnutEnabled) private var chessnutEnabled

    private var collections: [String] {
        let hidden = library.hiddenLabBoards
        let visible = library.practice.studies.filter { study in
            hidden.isEmpty || library.canBrowse(study)
        }
        return Set(visible.map(\.collection)).filter { !$0.isEmpty }.sorted()
    }

    private func open(_ entry: Study) {
        guard let fresh = library.practice.studies.first(where: { $0.id == entry.id }),
              library.saveStudy(fresh, resumeSeconds: Date.now.timeIntervalSince(opened)) else { error = true; return }
        selected = fresh
    }

    private var browserHeader: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                if isRoot {
                    Text("Library").font(.displayTitle).accessibilityAddTraits(.isHeader)
                } else {
                    WorkspaceBackButton(item == nil ? "Back" : "Back to game", action: dismiss)
                }
                SegmentedChoice(title: "Study library", selection: $lines,
                                options: [("Studies", false), ("Repertoire", true)])
                    .fixedSize()
                Spacer()
                if isRoot { ReferenceLink() }
            }
            HStack(spacing: 12) {
                Picker("Collection", selection: $query.collection) {
                    Text("All collections").tag("")
                    ForEach(collections, id: \.self) { Text($0).tag($0) }
                    if !query.collection.isEmpty && !collections.contains(query.collection) {
                        Text(query.collection).tag(query.collection)
                    }
                }.frame(maxWidth: 240)
                if !query.collection.isEmpty && collections.contains(query.collection) {
                    Button("Unfile") {
                        let name = query.collection
                        if library.edit({ $0.removeCollection(name) }) { query.collection = "" }
                    }.help("Remove the collection name from notebook entries, keeping the studies")
                }
                Spacer()
                StudyExchangeButtons(library: library, collection: query.collection, open: open)
                Menu(lines ? "New opening" : "New study") {
                    if lines {
                        Button("From starting position as " + chapterSide.rawValue.capitalized + "…") {
                            addingChapter = true
                        }
                    } else {
                        Button("Opening for White…") { chapterSide = .white; addingChapter = true }
                        Button("Opening for Black…") { chapterSide = .black; addingChapter = true }
                    }
                    Divider()
                    if chessnutEnabled {
                        Button("From Chessnut…") { creating = .setup(.chessnut) }
                    }
                    Button("Set position…") { creating = .setup(.manual) }
                    Button("Import FEN or annotated PGN…") { creating = .document }
                }.fixedSize()
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 14)
    }

    private func showStudies() {
        directFromGame = false
        selected = nil
    }

    private func editor(_ entry: Study) -> some View {
        StudyDetail(library: library, id: entry.id, side: side, lines: lines,
                    directBack: directFromGame ? (item == nil ? "Back" : "Back to game") : nil,
                    showStudies: showStudies, switchStudy: { selected = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isRoot, let selected {
                editor(selected)
            } else if lines {
                browserHeader
                Divider()
                RepertoireChapters(library: library, collection: query.collection, side: $chapterSide, open: open,
                                   remove: { remove = $0 })
            } else if initialized {
                // Opening a specific study should not start a catalog search
                // while onAppear is resolving its saved position.
                StudyBrowser(library: library, query: $query, open: open, remove: { remove = $0 }) { browserHeader }
            }
        }
        .workspaceDestination(item: $creating) { origin in
            StudySetup(origin: origin, details: newDetails) { entry in
                var entry = entry
                if lines { entry.repertoireSide = chapterSide }
                guard creating == origin, library.saveStudy(entry) else { throw LabError.changed }
                selected = entry
                creating = nil
            }
        }
        .workspaceDestination(item: isRoot ? $selected : .constant(nil)) { entry in
            editor(entry).analysisHost("Back to study")
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            lines = repertoire
            chapterSide = side ?? .white
            if let source = prepared ?? seed {
                let existing = library.practice.studies.first { $0.id == source.id }
                // An ordinary link reopens fresh notes. A prepared line includes edits to that version.
                var entry = prepared ?? existing ?? source
                if let resumePath { entry.go(resumePath) }
                guard library.saveStudy(entry, resumeSeconds: existing == nil ? nil : 0,
                                        replacing: existing == nil ? nil : prepared?.updated) else { error = true; return }
                directFromGame = true
                selected = entry
                return
            }
            guard let item else { return }
            if let entry = library.gameStudy(item, at: ply),
               library.saveStudy(entry, resumeSeconds: Date.now.timeIntervalSince(opened)) {
                directFromGame = true
                selected = entry
            } else { error = true }
        }
        .alert("New opening for " + chapterSide.rawValue.capitalized, isPresented: $addingChapter) {
            TextField("Chapter title", text: $chapterName)
            Button("Cancel", role: .cancel) { chapterName = "" }
            Button("Create") {
                var metadata = newDetails
                metadata.title = chapterName.trimmingCharacters(in: .whitespacesAndNewlines)
                metadata.phase = .opening
                guard var chapter = try? Study(position: Position(), metadata: metadata) else { error = true; return }
                chapter.repertoireSide = chapterSide
                guard library.saveStudy(chapter) else { error = true; return }
                lines = true
                selected = chapter
                chapterName = ""
            }.disabled(chapterName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || chapterName.count > 160)
        }
        .alert("Study unavailable", isPresented: $error) { Button("OK") {} } message: {
            Text("Check that the source is available and finish any overlapping practice first.")
        }
        .alert(lines ? "Remove this chapter?" : "Delete this study?", isPresented: Binding(
            get: { remove != nil }, set: { if !$0 { remove = nil } }
        ), presenting: remove) { study in
            Button("Cancel", role: .cancel) {}
            if lines {
                Button("Remove from Repertoire") {
                    if !library.removeFromRepertoire(study) { error = true }
                }
            }
            Button(lines ? "Delete Study" : "Delete", role: .destructive) {
                if !library.edit({ $0.removeStudy(study.id) }) { error = true }
            }
        } message: { study in
            if lines {
                Text("Removing “\(study.title)” from Repertoire keeps it in Studies with its notes and scheduled line reviews. Deleting the study removes all of them.")
            } else {
                Text("This deletes “\(study.title)”, its notes and its scheduled line reviews. Game and endgame reviews stay in your library.")
            }
        }
    }

    private var newDetails: LabMetadata {
        var details = LabMetadata()
        details.collection = query.collection
        return details
    }
}

// Keep the editor subscribed to the latest saved study while its browser
// remains mounted underneath. Cancel owns Escape during metadata edits.
private struct StudyDetail: View {
    let library: Library
    let id: UUID
    let side: BoardPerspective?
    let lines: Bool
    let directBack: String?
    let showStudies: @MainActor () -> Void
    let switchStudy: (Study) -> Void
    @State private var editing = false
    @Environment(\.closeWorkspace) private var dismiss

    var body: some View {
        if let selected = library.practice.studies.first(where: { $0.id == id }), library.canBrowse(selected),
           let root = selected.position(in: selected.gameID.flatMap { library.gamesByID[$0] }, at: []) {
            VStack(spacing: 0) {
                HStack {
                    if let directBack {
                        WorkspaceBackButton(directBack, action: dismiss)
                        Spacer()
                        Button("All studies", systemImage: "books.vertical", action: showStudies)
                            .buttonStyle(DeskButton())
                    } else {
                        WorkspaceBackButton(lines ? "Back to repertoire" : "Back to studies", action: showStudies)
                        Spacer()
                    }
                }
                .disabled(editing)
                .padding(.horizontal, 24).padding(.vertical, 12)
                Divider()
                StudyEditor(library: library, item: selected.gameID.flatMap { library.gamesByID[$0] }, root: root,
                            study: selected, initialSide: side, switchStudy: switchStudy, editing: $editing).id(selected.id)
            }
        } else {
            EmptyPane("Study unavailable", systemImage: "book.closed") {
                WorkspaceBackButton("Studies", action: showStudies)
            }
        }
    }
}

private struct StudySetup: View {
    enum Origin: Hashable, Identifiable {
        case setup(PositionEditor.Source), document
        var id: Self { self }
    }

    let origin: Origin
    @State var details: LabMetadata
    let save: (Study) throws -> Void
    @State private var captured = false
    @State private var diagram: StudyForm.Diagram?

    var body: some View {
        switch origin {
        case .setup(let source):
            PositionEditor(initial: nil, source: source, studyCapture: $captured) { position, side in
                diagram = StudyForm.Diagram(position: position, side: side, captured: captured)
            }
            .analysisHost("Back to setup")
            .workspaceDestination(item: $diagram) { preview in
                StudyForm(diagram: preview, details: $details, save: save)
            }
        case .document:
            StudyForm(diagram: nil, details: $details, save: save)
        }
    }
}

private struct StudyEditor: View {
    @Environment(\.chessnutEnabled) private var chessnutEnabled
    let library: Library
    let item: LibraryGame?
    let root: Position
    @State var study: Study
    let initialSide: BoardPerspective?
    @State private var tab = 0
    @State private var undo = [StudyEditSnapshot]()
    @State private var redo = [StudyEditSnapshot]()
    let switchStudy: (Study) -> Void
    @State private var problem: String?
    @State private var checking: Task<Void, Never>?
    @State private var matches = [GameMoment]()
    @State private var fen = ""
    @State private var finding = false
    @State private var removing = false
    @Binding var editing: Bool
    @State private var details = LabMetadata()
    @State private var sparring: AnalysisBoard?
    @State private var verifying = false
    @Environment(\.openLab) private var openLab
    var options = LabOptions()
    @Environment(LocalEngine.self) private var engine
    @Environment(\.openPractice) private var openPractice
    @Environment(\.closeWorkspace) private var dismiss
    @Environment(\.isEnabled) private var enabled

    private var acceptsMoves: Bool {
        enabled && !finding && !removing && !editing && !verifying && checking == nil && sparring == nil
    }

    private var board: Position { study.position(in: item) ?? root }
    private var side: BoardPerspective { initialSide ?? study.repertoireSide ?? item?.side ?? root.turn }
    private var line: [(position: Position, move: Move, san: String)] {
        root.replay(study.path) ?? []
    }

    var body: some View {
        let physical = TrainingTurn(id: "\(study.id)-\(study.path.joined())", position: board, phase: .answer,
                                    play: play)
        TrainingLayout(inspectorWidth: 350, physical: acceptsMoves ? physical : nil) {
            ChessBoard(position: board, side: side, highlight: line.last?.move, replayPly: line.count, play: play)
                .disabled(!acceptsMoves)
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
                    guard acceptsMoves, key.modifiers.intersection([.command, .shift, .control, .option]).isEmpty else { return .ignored }
                    if key.key == .leftArrow, !study.path.isEmpty { go(Array(study.path.dropLast())) }
                    if key.key == .rightArrow, let child = study.children(of: study.path).first { go(child.id) }
                    return .handled
                }
        } inspector: {
            VStack(alignment: .leading, spacing: 12) {
                if editing {
                    editDetails
                } else {
                    studyHeader
                    navigation
                    SegmentedChoice(title: "Study tools", selection: $tab,
                                    options: [("Lines", 0), ("Notes", 1), ("Train", 2), ("Files", 3)])
                    switch tab {
                    case 0: linesPanel
                    case 1: notesPanel
                    case 2: trainingPanel
                    default: filesPanel
                    }
                }
                if let problem { Text(problem).foregroundStyle(Desk.rose) }
            }
        }
        .workspaceDestination(item: $sparring) { board in
            SparringReview(board: board, side: side, backTitle: "Back to study", localOnly: true)
        }
        .onDisappear { cancel() }
        .onChange(of: enabled) {
            if !enabled { cancel(); verifying = false }
            else { reloadIfChanged() }
        }
        .alert("Find a position in this study", isPresented: $finding) {
            TextField("Paste FEN", text: $fen)
            Button("Cancel", role: .cancel) {}
            Button("Find") { findFEN() }
        }
        .alert("Remove this branch and its notes?", isPresented: $removing) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { change { $0.removeBranch() } }
        } message: {
            Text("Reviews with fewer replies restart. Those with no replies are removed. Undo restores the branch and its review dates.")
        }
    }

    @ViewBuilder private var studyHeader: some View {
        HStack {
            Text(study.title).font(.trainingTitle).lineLimit(2)
            Spacer()
            Button("Edit study details", systemImage: "square.and.pencil") {
                cancel(); details = study.metadata; editing = true
            }.labelStyle(.iconOnly).buttonStyle(DeskButton()).disabled(verifying)
        }
        let subtitle = [study.collection, study.metadata.location, study.metadata.source].filter { !$0.isEmpty }
        if !subtitle.isEmpty { Text(subtitle.joined(separator: " · ")).font(.callout).foregroundStyle(Desk.muted) }
        HStack {
            AnalysisLink(title: "Analyze", side: side, library: library, gameID: item?.id) {
                try AnalysisBoard(line: study.legalLine(in: item, at: []), continuation: study.path)
            }
            ReferenceLink(side: side, gameID: item?.id, localOnly: true) { try AnalysisBoard(line: study.legalLine(in: item)) }
            Menu {
                Button("Play this out") { sparring = try? AnalysisBoard(line: study.legalLine(in: item)) }
                Button("Copy FEN") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(board.fen, forType: .string)
                }
                Button("Find FEN in this study…") { fen = ""; finding = true }
            } label: { Image(systemName: "ellipsis") }.fixedSize().accessibilityLabel("Position actions")
        }.disabled(verifying)
    }

    @ViewBuilder private var linesPanel: some View {
        branches
        if !study.note.isEmpty {
            Button { tab = 1 } label: {
                Label(study.note, systemImage: "note.text").lineLimit(3).foregroundStyle(Desk.muted)
            }.buttonStyle(.plain)
        }
        if study.nodes.count > 1 {
            Button("Train this line", systemImage: "repeat") { tab = 2 }
                .buttonStyle(DeskButton(primary: true, wide: true))
            RepertoireGraph(library: library, study: study, item: item, go: go)
        } else {
            Text("Play moves for either side. Go back and play a different move to add a branch.")
                .font(.callout).foregroundStyle(Desk.muted)
        }
        Picker("Repertoire", selection: Binding(get: { study.repertoireSide }, set: { value in
            change { $0.repertoireSide = value }
        })) {
            Text("Study only").tag(BoardPerspective?.none)
            Text("White").tag(Optional(BoardPerspective.white))
            Text("Black").tag(Optional(BoardPerspective.black))
        }
    }

    @ViewBuilder private var notesPanel: some View {
        if let item {
            Text(item.title).font(.headline)
            Text("\(item.opening) · source ply \(study.ply)").foregroundStyle(Desk.muted)
        }
        if !study.metadata.notes.isEmpty { Text(study.metadata.notes) }
        Text("Notes at this position").font(.headline)
        TextField("What changes here?", text: field(\.note, limit: 4096), axis: .vertical).lineLimit(3...8)
        if let node = study.nodes.first(where: { $0.id == study.path }) {
            if let before = node.beforeComments { Text(before.joined(separator: "\n")) }
            if !node.glyphs.isEmpty { Text(node.glyphs).font(.headline).foregroundStyle(Desk.accent) }
        }
        Button("Edit annotations and headers") { tab = 3 }
    }

    @ViewBuilder private var trainingPanel: some View {
        if let preferred = study.repertoireSide, study.nodes.count > 1 {
            PreparationLink(library: library, target: .chapter(study.id), side: preferred, pool: item.map(MaterialPool.init))
            Divider()
        }
        if study.nodes.count > 1 {
            StudyLineOptions(library: library, study: study, item: item, initialSide: side)
                .id(study.path)
            Divider()
        }
        StudyVerificationTools(library: library, study: study, item: item)
        ending
        Button("Play this out") { sparring = try? AnalysisBoard(line: study.legalLine(in: item)) }
            .buttonStyle(DeskButton(wide: true))
        links
    }

    @ViewBuilder private var filesPanel: some View {
        Text("Exchange PGN").font(.headline)
        StudyExchangeTools(library: library, study: study, item: item) { updated in
            cancel()
            if updated.id == study.id {
                undo.removeAll(); redo.removeAll()
                study = currentStudy ?? updated
            } else { switchStudy(updated) }
        }
        Divider()
        Text("Source").font(.headline)
        Text(study.document?.provenance(showBoardInput: chessnutEnabled) ?? item?.title ?? study.title).foregroundStyle(Desk.muted)
    }

    @ViewBuilder private var editDetails: some View {
        Text("Study details").font(.trainingTitle)
        LabFields(details: $details)
        StudyChoices(details: $details.phase, objective: $details.objective)
        if let document = study.document {
            Text("Original · " + document.provenance(showBoardInput: chessnutEnabled)).font(.callout).foregroundStyle(Desk.muted)
        }
        HStack {
            Button("Cancel") { editing = false; problem = nil }.keyboardShortcut(.cancelAction)
            Button("Save details") {
                change { try $0.updateMetadata(details) }
                if problem == nil { editing = false }
            }.buttonStyle(DeskButton(primary: true))
        }
    }

    @ViewBuilder private var ending: some View {
        if board.labEnding, study.document != nil {
            Button(verifying ? "Cancel verification" : "Verify and practice in Endgame Lab") {
                cancel()
                verifying.toggle()
            }.buttonStyle(DeskButton(wide: true))
            .disabled(library.lab.current != nil || !library.canPreviewLab(board))
            .task(id: verifying) {
                guard verifying else { return }
                defer { if !Task.isCancelled { verifying = false } }
                do {
                    try await library.startStudyEnding(study, engine: engine, settings: options.settings)
                    dismiss()
                    openLab()
                } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            }
            Text("Selected practice keeps an existing review date. Use Endgame Lab for due reviews.")
                .font(.callout).foregroundStyle(Desk.muted)
        }
    }

    @ViewBuilder private var navigation: some View {
        HStack {
            Group {
                Button("Starting position", systemImage: "backward.end") { go([]) }
                    .help("Starting position").disabled(study.path.isEmpty)
                Button("Previous move", systemImage: "chevron.left") { go(Array(study.path.dropLast())) }
                    .help("Previous move").disabled(study.path.isEmpty).keyboardShortcut(.leftArrow, modifiers: .command)
                let child = study.children(of: study.path).first
                Button("Next move", systemImage: "chevron.right") { if let child { go(child.id) } }
                    .help("Next move").disabled(child == nil).keyboardShortcut(.rightArrow, modifiers: .command)
            }.labelStyle(.iconOnly).buttonStyle(DeskButton())
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward") { restore(undoing: true) }
                .labelStyle(.iconOnly).buttonStyle(DeskButton()).disabled(undo.isEmpty).help("Undo edit")
            Button("Redo", systemImage: "arrow.uturn.forward") { restore(undoing: false) }
                .labelStyle(.iconOnly).buttonStyle(DeskButton()).disabled(redo.isEmpty).help("Redo edit")
            if !study.path.isEmpty {
                Menu("Branch") {
                    Button("Move up") { change { $0.reorderBranch(by: -1) } }
                    Button("Move down") { change { $0.reorderBranch(by: 1) } }
                    Button("Make main line") { change { $0.promoteBranch() } }
                    Button("Remove branch…", role: .destructive) { removing = true }
                }
            }
        }
        if !line.isEmpty {
            Text(line.map(\.san).joined(separator: "  ")).font(.body.monospaced()).lineLimit(2).truncationMode(.head)
            if tab == 0, let result = study.nodes.first(where: { $0.id == study.path })?.check {
                Text(result.verdict).bold()
                Text(result.detail).foregroundStyle(Desk.muted)
                Button("Add preferred line") {
                    let parent = Array(study.path.dropLast())
                    change { value in
                        value.go(parent)
                        for uci in result.bestLine.prefix(12) {
                            guard let move = value.position(in: item)?.parse(uci) else { throw LabError.invalid }
                            try value.add(move, in: item)
                        }
                        value.go(parent)
                    }
                }
            }
            if tab == 0 {
                if checking != nil { Button("Stop checking") { cancel() } }
                else { Button("Check last move") { check() }.disabled(engine.url == nil) }
            }
        }
    }

    @ViewBuilder private var branches: some View {
        let next = study.children(of: study.path)
        if !next.isEmpty {
            Text("Continuations").font(.headline)
            ForEach(next) { node in
                if let token = node.id.last, let move = board.parse(token) {
                    Button {
                        go(node.id)
                    } label: {
                        HStack {
                            Text(board.san(move)).monospaced()
                            if !node.glyphs.isEmpty { Text(node.glyphs) }
                            Spacer()
                            if let verdict = node.check?.verdict { Text(verdict).font(.callout) }
                        }
                    }.buttonStyle(DeskButton(wide: true))
                }
            }
        }
        if let item, study.path.isEmpty, item.game.moves.indices.contains(study.ply) {
            Button("Played · " + item.game.san[study.ply]) { play(item.game.moves[study.ply]) }
            if let result = library.analyses[item.id]?.reportMove(at: study.ply)?.assessment,
               let best = board.parse(result.best) { Button("Engine · " + board.san(best)) { play(best) } }
        }
        if let item, let uci = library.practice.preparedMove(in: item, board: board), let move = board.parse(uci) {
            Button("Repertoire · " + board.san(move)) { play(move) }
        }
    }

    @ViewBuilder private var links: some View {
        if let item, let source = study.source {
            let attempts = library.practice.attempts.filter { $0.exercise == source }
            Text("Source decision · \(Desk.count(attempts.count, "attempt")) · \(Desk.count(attempts.filter { $0.score == .miss }.count, "miss", plural: "misses"))")
            if !attempts.isEmpty {
                DisclosureGroup("Practice history") {
                    ForEach(attempts.reversed().prefix(10)) { attempt in
                        LabeledContent(attempt.submitted.formatted(), value: attempt.san + " · " + (attempt.score?.rawValue ?? "Pending"))
                    }
                }
            }
            if study.canPractice(item), !library.isDisputed(source) {
                if let date = library.practice.dueDate(source) {
                    Text("Review \(date.formatted())").foregroundStyle(Desk.muted)
                } else {
                    Button("Save source for review") { library.edit { $0.scheduleReview(source, days: 1) } }
                }
                if library.practice.hasDecisionAnswer(source, in: library.gamesByID, analyses: library.analyses) {
                    Button("Practice source decision") {
                        if library.beginDecisions([source], minutes: 0) {
                            dismiss()
                            openPractice()
                        } else { problem = "This decision is still spaced from a related review." }
                    }.disabled(library.practice.hasSavedSession)
                }
            }
        }
        let runs = library.lab.studyRuns(study.id)
        if !runs.isEmpty {
            DisclosureGroup("Endgame attempts (\(runs.count))") {
                ForEach(runs.reversed().prefix(10)) { run in
                    let outcome = run.firstMiss != nil ? "Missed" :
                        run.result?.rawValue ?? (run.lessonCompleted ? "Completed" : "Unfinished")
                    LabeledContent(run.started.formatted(), value: run.assisted ? "\(outcome) · Hint" : outcome)
                }
            }
        }
        DisclosureGroup("In your games (\(matches.count))") {
            ForEach(matches.prefix(20)) { match in
                Button("\(match.item.date) · \(match.item.opening) · ply \(match.ply)") {
                    let saved = library.practice.studies.first { $0.source == match.id }
                    if let next = saved ?? Study(item: match.item, ply: match.ply, title: match.item.opening),
                       library.saveStudy(next) { switchStudy(next) }
                }
            }
        }.task(id: board.fen) {
            let games = library.games, value = study, position = board
            let rows = await Task.detached {
                var results = [GameMoment]()
                for game in games {
                    if Task.isCancelled { break }
                    results.append(contentsOf: value.matchingDecisions(position, in: game))
                }
                return results
            }.value
            if !Task.isCancelled { matches = rows }
        }
    }

    private func field(_ key: WritableKeyPath<Study,String>, limit: Int) -> Binding<String> {
        Binding(get: { study[keyPath: key] }, set: { text in change { $0[keyPath: key] = String(text.prefix(limit)) } })
    }

    private var currentStudy: Study? {
        library.practice.studies.first { $0.id == study.id }
    }

    private func reloadIfChanged() {
        if let saved = currentStudy, saved.updated != study.updated {
            undo.removeAll()
            redo.removeAll()
            study = saved
        }
    }

    private func restore(undoing: Bool) {
        let before = library.checkpointStudy(study)
        guard let snapshot = undoing ? undo.last : redo.last,
              library.saveStudy(snapshot.value, replacing: study.updated, restoring: snapshot) else {
            problem = "This edit is no longer available."
            return
        }
        cancel()
        if undoing { undo.removeLast(); redo.append(before) }
        else { redo.removeLast(); undo.append(before) }
        if let saved = currentStudy { study = saved }
    }

    private func change(_ body: (inout Study) throws -> Void) {
        do {
            var next = study
            try body(&next)
            let before = library.checkpointStudy(study)
            guard library.saveStudy(next, replacing: study.updated), let saved = currentStudy else {
                reloadIfChanged()
                problem = "Study changed or unavailable. Please try again."
                return
            }
            if next.path != study.path { cancel(); verifying = false }
            if next.nodes != study.nodes || next.metadata != study.metadata || next.repertoireSide != study.repertoireSide {
                undo = Array(undo.suffix(24)) + [before]
                redo.removeAll()
            }
            study = saved
            problem = nil
        } catch { problem = error.localizedDescription }
    }
    private func play(_ move: Move) {
        guard acceptsMoves else { return }
        change { try $0.add(move, in: item) }
    }
    private func go(_ path: [String]) { change { $0.go(path) } }
    private func cancel() { checking?.cancel(); checking = nil }

    private func check() {
        let path = study.path
        guard let move = line.last?.move else { return }
        checking = Task {
            defer { if !Task.isCancelled { checking = nil } }
            do {
                let parent = try study.legalLine(in: item, at: Array(path.dropLast()))
                let result = try await engine.evaluate(position: parent.board, initial: parent.boards[0].fen,
                                                       prefix: parent.moves.map(\.uci), move: move)
                try Task.checkCancellation()
                guard study.path == path else { return }
                change { try $0.record(result, at: path, in: item) }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func findFEN() {
        guard let position = try? Position(fen: fen),
              let found = study.nodes.first(where: { study.position(in: item, at: $0.id)?.fen == position.fen })
        else { problem = "No matching FEN in this study."; return }
        go(found.id)
    }

}
