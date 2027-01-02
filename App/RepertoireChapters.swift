import SwiftUI
import TrainerCore

/// A chapter is a study with a preferred seat. Filtering the library only
/// changes its presentation. The graph and editor still work with the same UUID.
struct RepertoireChapters: View {
    let library: Library
    let collection: String
    @Binding var side: BoardPerspective
    let open: (Study) -> Void
    let remove: (Study) -> Void
    @State private var search = ""

    var body: some View {
        let chapters = library.practice.studies.filter {
            $0.repertoireSide == side && (collection.isEmpty || $0.collection == collection)
                && (search.isEmpty || [$0.title, $0.collection, $0.metadata.location, $0.metadata.author]
                    .joined(separator: " ").localizedCaseInsensitiveContains(search)) && library.canBrowse($0)
        }
        VStack(spacing: 22) {
            HStack(spacing: 14) {
                SegmentedChoice(title: "My side", selection: $side,
                                options: [("White", .white), ("Black", .black)])
                    .fixedSize()
                TextField("Find a chapter", text: $search).textFieldStyle(.roundedBorder)
                if !search.isEmpty { Button("Clear") { search = "" } }
            }
            if chapters.isEmpty {
                if !search.isEmpty || !collection.isEmpty {
                    EmptyPane("No matching chapters", systemImage: "point.3.connected.trianglepath.dotted",
                              description: Text("Try a different title, side or collection."))
                } else if !library.hiddenLabBoards.isEmpty {
                    PracticeHold(library: library, title: "No visible chapters",
                                 explanation: "Finish practice to see all chapters.")
                } else {
                    EmptyPane("No chapters for \(side.rawValue.capitalized) yet", systemImage: "point.3.connected.trianglepath.dotted",
                              description: Text("Choose New opening or give a study a repertoire side under Lines."))
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(chapters, id: \.id) { chapter in
                            row(chapter)
                        }
                    }
                }
            }
        }.padding(28).frame(maxWidth: 920, maxHeight: .infinity, alignment: .top)
    }

    private func row(_ chapter: Study) -> some View {
        HStack(spacing: 0) {
            Button { open(chapter) } label: {
                HStack(spacing: 16) {
                    Image(systemName: "book.closed").font(.title2).foregroundStyle(Desk.accent)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(chapter.title).font(.headline).lineLimit(2)
                        Text([chapter.collection, chapter.metadata.location,
                              Desk.count(chapter.nodes.count - 1, "move")]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.callout).foregroundStyle(Desk.muted)
                    }
                    Spacer()
                    let count = library.practice.studyReviewCount(for: chapter.id)
                    if count > 0 {
                        Text("\(count) scheduled").font(.callout).foregroundStyle(Desk.muted)
                    }
                    Image(systemName: "chevron.right").foregroundStyle(Desk.muted)
                }.padding(16).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button("Remove chapter \(chapter.title)", systemImage: "trash") {
                remove(chapter)
            }
            .labelStyle(.iconOnly)
            .help("Remove from Repertoire or delete study…")
            .padding(.trailing, 16)
        }.deskPanel(0)
    }
}
