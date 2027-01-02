import SwiftUI
import TrainerCore
import UniformTypeIdentifiers

struct StudyChoices: View {
    @Binding var details: StudyPhase?
    @Binding var objective: StudyObjective?
    var filtering = false

    var body: some View {
        Picker("Phase", selection: $details) {
            Text(filtering ? "All phases" : "Unspecified").tag(nil as StudyPhase?)
            ForEach(StudyPhase.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
        }
        Picker("Objective", selection: $objective) {
            Text(filtering ? "All objectives" : "Open study").tag(nil as StudyObjective?)
            ForEach(StudyObjective.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
        }
    }
}

struct StudyForm: View {
    struct Diagram: Identifiable {
        let id = UUID()
        let position: Position
        let side: BoardPerspective
        let captured: Bool
    }

    let diagram: Diagram?
    @Binding var details: LabMetadata
    let save: (Study) throws -> Void
    @State private var text = ""
    @State private var problem: String?
    @Environment(\.closeWorkspace) private var dismiss
    @Environment(\.chessnutEnabled) private var chessnutEnabled

    private var ready: Bool {
        !details.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (diagram != nil || !text.isEmpty)
    }

    var body: some View {
        HStack(spacing: 0) {
            if let diagram {
                preview(diagram)
            } else {
                document
            }
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    WorkspaceBackButton(diagram == nil ? "Back to studies" : "Back to setup", action: dismiss)
                    Spacer()
                    Button("Save study", action: submit)
                        .buttonStyle(DeskButton(primary: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(!ready)
                }
                if let problem { Text(problem).foregroundStyle(Desk.rose) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("New study").font(.trainingTitle).accessibilityAddTraits(.isHeader)
                        Text("Enter a title to save. Other details are optional.").foregroundStyle(Desk.muted)
                        LabFields(details: $details)
                        StudyChoices(details: $details.phase, objective: $details.objective)
                        Text("Your labels describe the study. Endgame Lab verifies an objective before scoring.")
                            .font(.callout).foregroundStyle(Desk.muted)
                        if let diagram {
                            Divider()
                            Text("FEN").font(.headline)
                            Text(diagram.position.fen).font(.callout.monospaced()).textSelection(.enabled)
                        }
                    }.padding(4)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .positionInspector()
        }
        .background(Desk.base)
    }

    private func preview(_ diagram: Diagram) -> some View {
        PositionCanvas {
            HStack {
                Text(chessnutEnabled && diagram.captured ? "Chessnut diagram" : "Study position")
                    .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(diagram.position.turn == .white ? "White to move" : "Black to move").font(.headline)
            }
        } board: { _ in
            ChessBoard(position: diagram.position, side: diagram.side, inspectPieces: true, coordinateInset: 0)
        }
    }

    private var document: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("FEN or annotated PGN").font(.trainingTitle)
                Spacer()
                Button("Open file…", action: choose).buttonStyle(DeskButton())
            }
            TextEditor(text: $text).font(.body.monospaced()).accessibilityLabel("FEN or annotated PGN")
                .border(Desk.rule)
            Text("One position or game, including legal variations and brace comments. Keep it local and only use completed games.")
                .foregroundStyle(Desk.muted)
        }.padding(24)
    }

    private func submit() {
        guard ready else { return }
        do {
            if let diagram {
                try save(Study(position: diagram.position, metadata: details, captured: diagram.captured))
            } else {
                try save(Study.importing(text, metadata: details))
            }
        } catch { problem = error.localizedDescription }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["fen", "pgn", "txt"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try StudyDocument.readFile(url)
            guard !data.isEmpty, let input = String(validating: data, as: UTF8.self) else {
                throw LabError.invalid
            }
            text = input
            if details.title.isEmpty { details.title = url.deletingPathExtension().lastPathComponent }
            problem = nil
        } catch { problem = "Choose a UTF-8 file up to 1 MB." }
    }
}

struct StudySearchRequest: Equatable {
    let query: LabSearch
    let hidden: Set<String>
    let revision: Int

    @MainActor init(_ query: LabSearch, in library: Library) {
        self.query = query
        hidden = library.hiddenLabBoards
        // Study, lab and source edits publish practice. A game checkpoint
        // must leave the results and the reader's scroll position in place.
        revision = library.practiceChangeNumber
    }
}

struct StudyBrowser<Header: View>: View {
    let library: Library
    @Binding var query: LabSearch
    let open: (Study) -> Void
    let remove: (Study) -> Void
    @ViewBuilder let header: () -> Header
    @State private var selected: LabMatch?
    @State private var problem: String?
    @State private var entries = [StudyMatch]()
    @State private var endings = [LabMatch]()
    @State private var published: StudySearchRequest?
    @Environment(\.closeWorkspace) private var close

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header()
            Divider()
            results.padding(24)
            if let problem { Text(problem).foregroundStyle(Desk.rose).padding([.horizontal, .bottom], 24) }
        }
        .workspaceDestination(item: $selected) { match in
            StudyEnding(library: library, match: match, query: $query, leaveLibrary: close)
                .analysisHost("Back to study")
        }
    }

    private var results: some View {
        let request = StudySearchRequest(query, in: library)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField("Search titles, books, concepts, notes or a starting FEN", text: $query.text)
                    .textFieldStyle(.roundedBorder)
                LabFilters(query: $query, studies: true)
                if query != LabSearch() { Button("Clear") { query = LabSearch() } }
            }
            if published == request {
                if entries.isEmpty && endings.isEmpty {
                    if query != LabSearch() {
                        EmptyPane("No matching studies", systemImage: "magnifyingglass",
                                  description: Text("Clear your search and filters to see all studies."))
                    } else if !request.hidden.isEmpty {
                        PracticeHold(library: library, title: "No visible studies",
                                     explanation: "Finish practice to see all studies.")
                    } else {
                        EmptyPane("No studies yet", systemImage: "book.closed",
                                  description: Text("Choose New study to set a position or import a PGN. You can also choose Study in a completed game."))
                    }
                } else {
                    List {
                        if !entries.isEmpty {
                            Section("Notebook") { ForEach(entries) { entry in row(entry) } }
                        }
                        if !endings.isEmpty {
                            Section("Endgame Lab") {
                                ForEach(endings) { match in
                                    Button {
                                        do {
                                            let seed = match.seed
                                            try checkLabSource(seed)
                                            guard library.lab.contains(match),
                                                  library.sawLabBoard(seed.line.board, source: seed.source, screen: .study,
                                                                      ply: seed.line.moves.count) else { throw LabError.changed }
                                            selected = match
                                            problem = nil
                                        } catch { problem = error.localizedDescription }
                                    } label: {
                                        label(match.metadata.title, pieces: [match.metadata.collection,
                                             match.provenance, match.material, match.due ? "Due" : ""])
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            } else {
                ProgressView("Searching studies…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: request) {
            do {
                if !request.query.text.isEmpty { try await Task.sleep(for: .milliseconds(120)) }
                let shelf = ReferenceShelf()
                shelf.load()
                let sources = await LabLibrary.availableSources(shelf.sources)
                let rows = try await library.practice.searchStudies(request.query, games: library.gamesByID, hidden: request.hidden)
                let labs = try await library.lab.search(request.query, linked: sources, hidden: request.hidden)
                try Task.checkCancellation()
                guard request == StudySearchRequest(query, in: library) else { return }
                entries = rows
                endings = labs.flatMap(\.choices)
                published = request
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func label(_ title: String, pieces: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            Text(pieces.filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(Desk.muted).lineLimit(2)
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    private func row(_ entry: StudyMatch) -> some View {
        let study = entry.study
        return HStack {
            Button { open(study) } label: {
                label(study.title, pieces: [study.collection, study.metadata.source, study.metadata.location,
                     entry.phase?.rawValue ?? "", Desk.count(study.nodes.count - 1, "move"),
                     entry.newPositions > 0 ? Desk.count(entry.newPositions, "new position") : "",
                     entry.lastPractice.map { "Practiced " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "",
                     entry.review.map { $0 <= .now ? "Due" : "Review " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""])
            }.buttonStyle(.plain)
            if !study.collection.isEmpty || !study.metadata.conceptNames.isEmpty {
                Menu("Related") {
                    if !study.collection.isEmpty {
                        Button(study.collection) { query = LabSearch(); query.collection = study.collection }
                    }
                    ForEach(study.metadata.conceptNames, id: \.self) { name in
                        Button(name) { query = LabSearch(); query.concept = name }
                    }
                }.fixedSize()
            }
            Button("Delete study", systemImage: "trash") { remove(study) }.labelStyle(.iconOnly)
        }
    }
}

/// A Lab note can have unsaved edits too. Keep it on the same protected
/// workspace stack as the study editor until the player saves or cancels.
private struct StudyEnding: View {
    let library: Library
    let match: LabMatch
    @Binding var query: LabSearch
    let leaveLibrary: @MainActor () -> Void
    @State private var playing = false
    @State private var sparring: AnalysisBoard?
    @State private var problem: String?
    @Environment(\.openLab) private var openLab
    @Environment(\.closeWorkspace) private var close
    @Environment(LocalEngine.self) private var engine
    var options = LabOptions()

    var body: some View {
        VStack(alignment: .leading) {
            if library.lab.contains(match), library.canPreviewLab(match.seed.line.board) {
                detail
                if let problem { Text(problem).foregroundStyle(Desk.rose) }
            } else {
                WorkspaceBackButton("Studies", action: close)
            }
        }.padding(24)
    }

    private var detail: some View {
        let seed = match.seed
        let available = library.lab.current == nil &&
            library.validForLab(seed) && (seed.line.board.smallEnding || engine.url != nil)
        return VStack(alignment: .leading, spacing: 16) {
            LabDetails(match: match, details: match.metadata, available: available,
                       close: { close() }, save: { metadata in
                try checkLabSource(seed)
                try library.updateLabMetadata(metadata, for: match)
                close()
            }, related: { query = $0; close() }, practice: { playing = true })
            HStack {
                AnalysisLink(title: "Analyze", side: seed.side, library: library, gameID: seed.source.gameID) {
                    try AnalysisBoard(line: seed.line)
                }
                Button("Play this out") { sparring = try? AnalysisBoard(line: seed.line) }
                    .buttonStyle(DeskButton())
            }
        }
        .disabled(playing)
        .overlay {
            if playing { Button("Cancel check") { playing = false }.keyboardShortcut(.cancelAction).deskPanel() }
        }
        .workspaceDestination(item: $sparring) { board in
            SparringReview(board: board, side: seed.side, backTitle: "Back to study", localOnly: true)
        }
        .task(id: playing) {
            guard playing else { return }
            defer { if !Task.isCancelled { playing = false } }
            do {
                try await seed.checkTables()
                try Task.checkCancellation()
                try checkLabSource(seed)
                guard library.lab.contains(match),
                      library.canPreviewLab(seed.line.board),
                      library.startLab(seed, selection: .chosen, settings: options.settings) else { throw LabError.changed }
                close()
                leaveLibrary()
                openLab()
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}
