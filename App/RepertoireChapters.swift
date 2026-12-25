import SwiftUI
import TrainerCore

/// A chapter is a study with a preferred seat. Filtering the library only
/// changes its presentation. The graph and editor still work with the same UUID.
struct RepertoireChapters: View {
    let library: Library
    let collection: String
    @Binding var side: BoardPerspective
    let open: (Study) -> Void
    let add: () -> Void
    @State private var search = ""

    var body: some View {
        let chapters = library.practice.studies.filter {
            $0.repertoireSide == side && (collection.isEmpty || $0.collection == collection)
                && (search.isEmpty || [$0.title, $0.collection, $0.metadata.location, $0.metadata.author]
                    .joined(separator: " ").localizedCaseInsensitiveContains(search)) && library.canBrowse($0)
        }
        VStack(spacing: 22) {
            HStack(spacing: 14) {
                Picker("My side", selection: $side) {
                    Text("White").tag(BoardPerspective.white)
                    Text("Black").tag(BoardPerspective.black)
                }.deskSegments().labelsHidden().fixedSize()
                TextField("Find a chapter", text: $search).textFieldStyle(.roundedBorder)
                Button("New opening", systemImage: "plus", action: add)
                    .buttonStyle(DeskButton(primary: true))
            }
            if chapters.isEmpty {
                EmptyPane("No matching chapters", systemImage: "point.3.connected.trianglepath.dotted",
                    description: Text("Start an opening for \(side.rawValue.capitalized) or open a study and choose a repertoire side under Lines."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(chapters, id: \.id) { chapter in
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
                                }.deskPanel(16).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }.padding(28).frame(maxWidth: 920, maxHeight: .infinity, alignment: .top)
    }
}
