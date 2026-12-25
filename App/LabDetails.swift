import SwiftUI
import TrainerCore

struct LabFields: View {
    @Binding var details: LabMetadata

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    Text("Title")
                    TextField("Study title", text: $details.title, axis: .vertical).lineLimit(1...3)
                }
                GridRow {
                    Text("Source")
                    HStack {
                        TextField("Book or other source", text: $details.source)
                        Toggle("Book", isOn: $details.book)
                    }
                }
                GridRow {
                    Text("Author")
                    TextField("Author", text: $details.author)
                }
                GridRow {
                    Text("Reference")
                    TextField("Chapter, section or page", text: $details.location)
                }
                GridRow {
                    Text("Collection")
                    TextField("Collection", text: $details.collection)
                }
                GridRow {
                    Text("Concepts")
                    TextField("Your concepts, separated by commas", text: $details.concepts, axis: .vertical).lineLimit(1...4)
                }
                GridRow {
                    Text("Tags")
                    TextField("Tags, separated by commas", text: $details.tags, axis: .vertical).lineLimit(1...3)
                }
            }
            Text("Notes").font(.headline)
            TextEditor(text: $details.notes).accessibilityLabel("Study notes")
                .frame(minHeight: 84).border(Desk.muted.opacity(0.3))
        }.textFieldStyle(.roundedBorder)
    }
}

extension LabMatch {
    var practiceHelp: String {
        due ? "Selected practice leaves the due date unchanged. Use Review due ending for a scheduled return."
            : "Start a selected Endgame Lab attempt."
    }
}

struct LabDetails: View {
    let match: LabMatch
    @State var details: LabMetadata
    let available: Bool
    let close: () -> Void
    let save: (LabMetadata) throws -> Void
    let related: (LabSearch) -> Void
    let practice: () -> Void
    @State private var problem: String?
    private var changed: Bool { details != match.metadata }

    var body: some View {
        HStack {
            if changed {
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            } else {
                WorkspaceBackButton { close() }
            }
            Spacer()
            if !details.conceptNames.isEmpty || !details.collection.isEmpty {
                Menu("Find related") {
                    ForEach(details.conceptNames, id: \.self) { name in
                        Button("Concept · " + name) {
                            var filter = LabSearch()
                            filter.concept = name
                            related(filter)
                        }
                    }
                    if !details.collection.isEmpty {
                        Button("Collection · " + details.collection) {
                            var filter = LabSearch()
                            filter.collection = details.collection
                            related(filter)
                        }
                    }
                }.disabled(changed).fixedSize()
            }
            Button("Save changes") {
                do { try save(details) }
                catch { problem = error.localizedDescription }
            }.disabled(!changed)
            Button("Practice", action: practice).disabled(!available || changed).help(match.practiceHelp)
        }
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                ChessBoard(position: match.seed.line.board, side: match.seed.side, inspectPieces: true)
                    .frame(width: 326, height: 326)
                Text(match.seed.side == .white ? "White to move" : "Black to move").font(.headline)
                Text(match.material)
                if match.due { Text(match.practiceHelp).font(.caption).foregroundStyle(Desk.muted) }
                let goal = match.seed.goal == .win ? "Convert a win" : "Defend a draw"
                Text(goal + (match.exact ? " · Exact tablebase" : " · Engine estimate"))
                Text("Original source · " + match.provenance).font(.callout).foregroundStyle(Desk.muted)
                    .lineLimit(2).help(match.provenance)
            }.frame(width: 326, alignment: .leading)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Study details").font(.trainingTitle)
                    LabFields(details: $details)
                    Text("Your concepts describe what you’re studying. The position check verifies the objective only.")
                        .font(.callout).foregroundStyle(Desk.muted)
                }
            }
        }
        if let problem { Text(problem).font(.callout) }
    }
}
