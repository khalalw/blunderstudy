import SwiftUI
import TrainerCore

struct GamePreparation: View {
    let library: Library
    let item: LibraryGame
    let ply: Int
    let variation: Move?
    let go: (Int) -> Void
    @State private var message: String?

    private var entry: OpeningEntry? {
        guard ply > 0, ply <= item.game.moves.count else { return nil }
        let index = variation == nil ? ply - 1 : ply
        guard index > 0, index < 20, item.game.positions[index].turn == item.side,
              library.gamesByID[item.id]?.side == item.side, library.analyses[item.id]?.disputed(index) != true else { return nil }
        return OpeningCoverage(games: [item], analyses: library.analyses, practice: library.practice,
                               pool: MaterialPool(item), side: item.side, days: nil)
            .entries.first { $0.example.ply == index && !$0.overlaps(library.hiddenLabBoards) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if variation == nil {
                ReportSnapshot(revision: library.changeNumber, filter: item.id) {
                    [item, sources = library.gamesByID, practice = library.practice, analyses = library.analyses, hidden = library.hiddenLabBoards] in
                    try? PreparationDeparture.first(in: item, sources: sources, practice: practice, analyses: analyses, hidden: hidden)
                } content: { departure in
                    if let departure, library.analyses[item.id]?.disputed(departure.moment.ply) != true {
                        let index = departure.moment.ply
                        let move = departure.moment.position.numberedSAN(item.game.moves[index])
                        let status = departure.outsideReply ? "Reply outside preparation" : "Different from preparation"
                        Button("\(status) · \(move)") { go(index + 1) }
                            .buttonStyle(.link).help("Go to the first departure from your current preparation.")
                        if ply == index + 1 {
                            let expected = departure.expected.map(departure.moment.position.san).joined(separator: ", ")
                            let verdict = departure.grade == .miss ? "Verified miss" :
                                departure.grade == .sound ? "Sound move" : "Move quality unknown"
                            Text((expected.isEmpty ? "No response saved" : "Prepared \(expected)") + " · " + verdict)
                                .font(.callout).foregroundStyle(Desk.muted)
                        }
                    }
                }
            }
            if let entry {
                let move = variation ?? item.game.moves[entry.example.ply]
                if entry.prepared == nil, entry.drill != nil, variation == nil, entry.misses > 0 {
                    Button("Try another response") { go(entry.example.ply) }
                        .help("This move was a verified miss. Try a different reply before saving it for recall.")
                } else if entry.prepared == nil, entry.drill != nil, entry.position.legalMoves.contains(move) {
                    Button("Save \(entry.position.san(move)) to repertoire") {
                        guard let fresh = self.entry, fresh.id == entry.id, fresh.prepared == nil,
                              fresh.drill != nil, library.showsOpeningNames,
                              library.edit({ $0.prepare(move, for: fresh) }) else { return }
                        message = "Saved for recall in Repertoire → Drill due."
                    }
                    .help("Schedule this response in Repertoire → Drill due. Saving a move does not verify its quality.")
                } else if entry.prepared != nil, entry.drill != nil {
                    if let message { Text(message).font(.callout).foregroundStyle(Desk.muted) }
                    PreparationLink(library: library, target: .response(entry.id), side: item.side, pool: MaterialPool(item))
                }
            }
        }
        .onChange(of: ply) { message = nil }
    }
}
