import SwiftUI
import TrainerCore

/// Shared by the empty library and the Add collection popover.
struct ReferenceCollections: View {
    let sources: [ReferenceSource]
    let download: (ReferencePack) -> Void
    let choose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Add reference games").font(.title2.bold())
                Text("Explore completed games and find practice positions. These collections stay separate from your personal results.")
                    .foregroundStyle(Desk.muted)
            }
            ForEach(ReferencePack.all) { pack in
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(pack.name).font(.headline)
                        Text(pack.detail).font(.callout).foregroundStyle(Desk.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Link("Lichess", destination: URL(string: "https://database.lichess.org/")!)
                            Link(pack.license, destination: pack.licenseURL)
                            Text(ByteCountFormatter.string(fromByteCount: pack.bytes, countStyle: .file))
                                .foregroundStyle(Desk.muted)
                        }.font(.caption).tint(Desk.accent).buttonStyle(.link)
                    }
                    Spacer(minLength: 0)
                    if let source = sources.first(where: { $0.pack == pack }), (try? source.checkFile()) != nil {
                        Label("Added", systemImage: "checkmark").font(.callout.bold()).foregroundStyle(Desk.mint)
                            .accessibilityLabel("\(pack.name) already added")
                    } else {
                        Button("Download", systemImage: "arrow.down.circle") { download(pack) }
                            .buttonStyle(DeskButton(primary: true)).fixedSize()
                            .accessibilityLabel("Download \(pack.name)")
                    }
                }.deskPanel(14)
            }
            HStack {
                Text("Have your own games?").foregroundStyle(Desk.muted)
                Spacer()
                Button("Import PGN…", systemImage: "doc.badge.plus", action: choose)
                    .buttonStyle(DeskButton())
            }
            if sources.contains(where: \.isArchive) {
                Label("Older collections are reserved for saved work and reviews.", systemImage: "archivebox")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
        }
    }
}
