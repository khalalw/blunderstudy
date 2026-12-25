import SwiftUI
import TrainerCore
import UniformTypeIdentifiers

/// Use one exchange preview for the notebook and the currently open chapter.
struct StudyExchangeButtons: View {
    let library: Library
    let collection: String
    let open: (Study) -> Void
    @State private var importing = false
    @State private var exporting = false

    var body: some View {
        Menu("PGN") {
            Button("Import games as studies…") { importing = true }
            Button("Export studies…") { exporting = true }
        }
        .fixedSize()
        .sheet(isPresented: $importing) {
            ExchangeReader(library: library, target: nil, collection: collection, open: open)
        }
        .sheet(isPresented: $exporting) {
            ExchangeWriter(library: library, target: nil, collection: collection)
        }
    }
}

struct StudyExchangeTools: View {
    let library: Library
    let study: Study
    let item: LibraryGame?
    let open: (Study) -> Void
    @State private var importing = false
    @State private var exporting = false
    @State private var editing = false

    var body: some View {
        let node = study.nodes.first { $0.id == study.path }
        if let before = node?.beforeComments {
            Text("Before this move").font(.headline)
            Text(before.joined(separator: "\n"))
        }
        if let glyphs = node?.glyphs, !glyphs.isEmpty { Text("Annotations · " + glyphs).bold() }
        Button("Edit PGN annotations…") { editing = true }
        HStack {
            Button("Merge PGN…") { importing = true }
            Button("Export PGN…") { exporting = true }
        }
        .sheet(isPresented: $editing) { ExchangeEditor(library: library, study: study, open: open) }
        .sheet(isPresented: $importing) {
            ExchangeReader(library: library, target: study, collection: study.collection, open: open)
        }
        .sheet(isPresented: $exporting) {
            ExchangeWriter(library: library, target: study, collection: study.collection)
        }
        if let item, !study.hasPlayedLine {
            StudyWholeGameButton(library: library, item: item, collection: study.collection, open: open)
        }
    }
}

struct StudyWholeGameButton: View {
    let library: Library
    let item: LibraryGame
    var collection: String = ""
    let open: (Study) -> Void
    @State private var problem: String?

    var body: some View {
        Button("Annotate whole game") {
            do {
                let existing = library.practice.studies.first { $0.gameID == item.id && $0.hasPlayedLine }
                let entry = try existing ?? Study.wholeGame(item, collection: collection)
                guard library.saveStudy(entry) else { throw LabError.changed }
                open(entry)
            } catch { problem = error.localizedDescription }
        }
        .alert("Unable to open this game", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: { Text(problem ?? "") }
    }
}

private struct ExchangeEditor: View {
    let library: Library
    let study: Study
    let open: (Study) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var tags = [StudyTag]()
    @State private var before = ""
    @State private var glyphs = ""
    @State private var problem: String?
    @State private var showTags = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("PGN annotations").font(.title2.bold())
            if !study.path.isEmpty {
                TextField("Comment before this move", text: $before, axis: .vertical).lineLimit(2...5)
                HStack {
                    ForEach(Array(["!", "?", "!!", "??", "!?", "?!"].enumerated()), id: \.offset) { index, mark in
                        Button(mark) { glyphs += (glyphs.isEmpty ? "" : " ") + "$\(index + 1)" }
                            .accessibilityLabel("Add \(mark), glyph \(index + 1)")
                    }
                    Button("Clear") { glyphs = "" }
                }
                TextField("Numeric annotations such as $1 $14", text: $glyphs)
            }
            DisclosureGroup("PGN headers · may include names and ratings", isExpanded: $showTags) {
                ScrollView {
                    VStack(alignment: .leading) {
                        ForEach(tags.indices, id: \.self) { i in
                            HStack {
                                TextField("Name", text: $tags[i].name).frame(width: 130)
                                TextField("Value", text: $tags[i].value)
                                Button("Remove", systemImage: "minus.circle") { tags.remove(at: i) }
                                    .labelStyle(.iconOnly).accessibilityLabel("Remove header \(i + 1)")
                            }
                        }
                        Button("Add header") { tags.append(StudyTag("", "")) }
                    }
                }.frame(height: 192)
            }
            Text("The result and starting position stay tied to the source. Edit the comment after a move in the notebook.").foregroundStyle(.secondary)
            if let problem { Text(problem).foregroundStyle(Desk.rose) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save annotations") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 530)
        .onAppear {
            tags = study.editableTags
            let node = study.nodes.first { $0.id == study.path }
            before = node?.beforeComments?.joined(separator: "\n") ?? ""
            glyphs = (node?.nags ?? []).map { "$\($0)" }.joined(separator: " ")
        }
    }

    private func save() {
        do {
            let values = glyphs.split(whereSeparator: \.isWhitespace)
            let codes = values.compactMap { Int($0.first == "$" ? $0.dropFirst() : $0) }
            guard codes.count == values.count, codes.count <= 32, codes.allSatisfy({ (0...255).contains($0) }) else {
                problem = "Use up to 32 glyphs from $0 through $255, separated by spaces."
                return
            }
            guard var current = library.practice.studies.first(where: { $0.id == study.id }),
                  current.path == study.path else { throw LabError.changed }
            try current.editPGN(tags: tags, before: before, glyphs: codes)
            guard library.saveStudy(current) else { throw LabError.changed }
            dismiss()
            open(current)
        } catch { problem = error.localizedDescription }
    }
}

private struct ExchangeReader: View {
    let library: Library
    let target: Study?
    @State var collection: String
    let open: (Study) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var records = [StudyExchangeRecord]()
    @State private var selected = Set<Int>()
    @State private var problem: String?
    @State private var reading: Task<[StudyExchangeRecord], Error>?
    @State private var pasted = ""
    @State private var revision: Date?

    private var choices: [StudyExchangeRecord] {
        records.filter { $0.study.map(library.canBrowse) == true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(target == nil ? "Import PGN as studies" : "Merge into this study").font(.title2.bold())
            Text("Use completed games or independent analysis only. Each record stays local, with its original text.").foregroundStyle(.secondary)
            if target == nil { TextField("Collection", text: $collection) }
            if records.isEmpty, reading == nil {
                Text("Paste annotated PGN or choose a UTF-8 file.")
                TextEditor(text: $pasted).font(.body.monospaced()).frame(height: 190).accessibilityLabel("Annotated PGN")
                HStack {
                    Button("Choose file…") { choose() }
                    Button("Preview pasted games") { read(nil) }.disabled(pasted.isEmpty)
                }
            } else if reading != nil {
                ProgressView("Checking games and variations…")
            } else {
                if target != nil {
                    Text("Pick one return. New lines and annotations will be appended. Current headers, notes and branch order stay intact.")
                }
                List(records) { record in
                    if let incoming = record.study, library.canBrowse(incoming) {
                        row(incoming, number: record.id)
                    } else {
                        Text("Record \(record.id) · " + (record.problem ?? "Unavailable during practice"))
                            .foregroundStyle(Desk.rose)
                    }
                }.frame(height: 236)
                HStack {
                    Button("Start over") { records = []; selected = []; problem = nil }
                    Spacer()
                    Text("\(selected.count) of \(records.count) selected")
                }
            }
            if let problem { Text(problem).foregroundStyle(Desk.rose) }
            HStack {
                Spacer()
                Button("Cancel") { reading?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button(target == nil ? "Import selected" : "Merge selected") { save() }
                    .disabled(selected.isEmpty || reading != nil).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 600)
        .onDisappear { reading?.cancel() }
        .onAppear { revision = library.practice.studies.first { $0.id == target?.id }?.updated }
    }

    private func row(_ incoming: Study, number: Int) -> some View {
        let item = target?.gameID.flatMap { library.gamesByID[$0] }
        let match = target?.canMerge(incoming, in: item) ?? true
        let existing = Set(target?.nodes.map(\.id) ?? [])
        let added = incoming.nodes.filter { !existing.contains($0.id) && !$0.id.isEmpty }.count
        let already = library.practice.studies.contains {
            $0.document?.original == incoming.document?.original && library.canBrowse($0)
        }
        return Toggle(isOn: Binding(get: { selected.contains(number) }, set: { value in
            if value {
                if target != nil { selected.removeAll() }
                selected.insert(number)
            } else { selected.remove(number) }
        })) {
            VStack(alignment: .leading) {
                Text("\(number) · " + incoming.title).bold()
                if !match { Text("Different game or root. Import it separately from Studies.").foregroundStyle(Desk.rose) }
                else {
                    Text("\(added) new moves · \(incoming.nodes.filter { !$0.note.isEmpty || $0.nags != nil || $0.beforeComments != nil }.count) annotated positions")
                    if target == nil && already { Text("Already imported. Select to keep a separate copy.").foregroundStyle(.secondary) }
                    if target != nil {
                        Text(incoming.hasPlayedLine ? "Same played line and compatible details. Confirm this is your game." : "Same starting FEN. Confirm this is your analysis.")
                        DisclosureGroup("Review returned annotations") {
                            ForEach(incoming.nodes.filter { !$0.note.isEmpty || $0.nags != nil || $0.beforeComments != nil }) { node in
                                let path = incoming.position(in: nil, at: [])?.replay(node.id)?.map(\.san).joined(separator: " ") ?? ""
                                VStack(alignment: .leading) {
                                    Text(path + " " + node.glyphs).bold()
                                    if let before = node.beforeComments { Text("Before · " + before.joined(separator: "\n")) }
                                    if !node.note.isEmpty { Text(node.note) }
                                }
                            }
                        }
                    }
                }
            }
        }.disabled(!match)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "pgn") ?? .data, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        read(url)
    }

    private func read(_ url: URL?) {
        let text = pasted
        problem = nil
        let job = Task.detached(priority: .userInitiated) {
            if let url {
                return try StudyExchangeRecord.read(StudyDocument.readFile(url, collection: true))
            }
            return try StudyExchangeRecord.read(Data(text.utf8))
        }
        reading = job
        Task {
            defer { reading = nil }
            do {
                let result = try await job.value
                guard !job.isCancelled else { return }
                records = result
                if target == nil {
                    var seen = Set(library.practice.studies.compactMap { $0.document?.original })
                    for row in choices {
                        if let source = row.study?.document?.original, seen.insert(source).inserted { selected.insert(row.id) }
                    }
                }
            } catch { if !job.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func save() {
        do {
            let entries = choices.filter { selected.contains($0.id) }.compactMap(\.study)
            guard entries.count == selected.count else { throw LabError.changed }
            let saved: Study
            if let target {
                guard var current = library.practice.studies.first(where: { $0.id == target.id }),
                      current.updated == revision, entries.count == 1 else { throw LabError.changed }
                try current.merge(entries[0], in: target.gameID.flatMap { library.gamesByID[$0] })
                guard library.saveStudy(current) else { throw LabError.changed }
                saved = current
            } else { saved = try library.importStudies(entries, collection: collection) }
            dismiss()
            open(saved)
        } catch { problem = error.localizedDescription }
    }
}

private struct ExchangeWriter: View {
    let library: Library
    let target: Study?
    let collection: String
    @Environment(\.dismiss) private var dismiss
    @State private var mode: StudyShareMode = .privateCopy
    @State private var selected = Set<UUID>()
    @State private var returned: Int?
    @State private var preview: Data?
    @State private var problem: String?

    private var visible: [Study] {
        library.practice.studies.filter { entry in
            (target.map { $0.id == entry.id } ?? (collection.isEmpty || collection == entry.collection)) && library.canBrowse(entry)
        }
    }

    private var ids: [UUID] { visible.map(\.id).filter(selected.contains) }

    private var hasSource: Bool {
        guard let target, library.hiddenLabBoards.isEmpty else { return false }
        return target.originalPGN(in: target.gameID.flatMap { library.gamesByID[$0] }) != nil
    }

    private var history: [String] { target?.exchange?.returns ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export PGN").font(.title2.bold())
            if target == nil {
                if visible.isEmpty {
                    ContentUnavailableView("No studies to export", systemImage: "book.closed",
                        description: Text("Add a study or choose another collection."))
                        .frame(maxWidth: .infinity)
                } else {
                    Text(collection.isEmpty ? "Select studies in notebook order." : "Collection · " + collection)
                    List(visible) { study in
                        Toggle(study.title, isOn: Binding(get: { selected.contains(study.id) }, set: { value in
                            if value { selected.insert(study.id) } else { selected.remove(study.id) }
                        }))
                    }.frame(height: 128)
                    HStack {
                        Button("Select all") { selected = Set(visible.map(\.id)) }
                        Button("Clear") { selected.removeAll() }
                        Spacer()
                        Text("\(selected.count) selected")
                    }
                }
            }
            Picker("Include", selection: $mode) {
                ForEach(StudyShareMode.allCases, id: \.self) { option in
                    if option != .original || hasSource || (!history.isEmpty && library.hiddenLabBoards.isEmpty) {
                        Text(option.rawValue).tag(option)
                    }
                }
            }
            if mode == .original, !history.isEmpty {
                Picker("Original", selection: $returned) {
                    if hasSource { Text("Initial PGN").tag(Int?.none) }
                    ForEach(history.indices, id: \.self) { index in
                        Text("Merged return \(index + 1)").tag(Optional(index))
                    }
                }
            }
            switch mode {
            case .privateCopy: Text("Moves, variations and starting board only. A distinctive line can identify a game.")
            case .analysis: Text("Includes all move comments and glyphs. Personal details in free text and clock annotations remain visible.")
            case .annotated, .original: Text("May include names, ratings, links, clock readings and private notes. Check the preview before saving.")
            }
            if let preview, !ids.isEmpty, ids.count == selected.count, mode != .original || library.hiddenLabBoards.isEmpty {
                ScrollView {
                    Text(String(data: preview, encoding: .utf8) ?? String(data: preview, encoding: .isoLatin1) ?? "")
                        .font(.body.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 186).padding(8).background(.background, in: RoundedRectangle(cornerRadius: 8))
            }
            if let problem { Text(problem).foregroundStyle(Desk.rose) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Preview") { generate() }.disabled(selected.isEmpty)
                Button("Save file…") { export() }.keyboardShortcut(.defaultAction)
                    .disabled(preview == nil || selected.count != ids.count)
            }
        }
        .padding(24).frame(width: 590)
        .onAppear {
            if let target { selected = [target.id] }
            if !hasSource { returned = history.indices.first }
        }
        .onChange(of: selected) { preview = nil; problem = nil }
        .onChange(of: mode) { preview = nil; problem = nil }
        .onChange(of: returned) { preview = nil; problem = nil }
    }

    private func generate() {
        do {
            guard ids.count == selected.count else { throw LabError.changed }
            preview = try library.studyExport(ids, mode: mode, returned: returned)
            problem = nil
        } catch { preview = nil; problem = error.localizedDescription }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Studies.pgn"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let preview, ids.count == selected.count,
                  try library.studyExport(ids, mode: mode, returned: returned) == preview else { throw LabError.changed }
            try preview.write(to: url, options: .atomic)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
