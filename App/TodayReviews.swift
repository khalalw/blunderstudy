import SwiftUI
import TrainerCore

enum DueActivity: Equatable {
    case decisions, endings, puzzles, studies
}

struct TodayReviews: View {
    let badge: ReviewBadge
    let estimate: String
    let start: (DueActivity) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(estimate).fixedSize()
                    Spacer(minLength: 12)
                    if badge.count > 0 { toggle }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(estimate).fixedSize(horizontal: false, vertical: true)
                    if badge.count > 0 { toggle }
                }
            }
            if expanded, badge.count > 0 {
                VStack(spacing: 6) {
                    row(.decisions, "Saved decisions", "bookmark", badge.decisions)
                    row(.studies, "Study lines", "books.vertical", badge.studies)
                    row(.endings, "Endgames", "flag.checkered", badge.endings)
                    row(.puzzles, "Reference puzzles", "puzzlepiece.extension", badge.puzzles)
                }
                Text(scope)
                    .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: badge.count) { if badge.count == 0 { expanded = false } }
    }

    private var scope: String {
        var text = "Only due positions."
        if badge.decisions > DueReviews.decisionLimit {
            text += " Up to \(DueReviews.decisionLimit) decisions per set."
        }
        if badge.endings > 1 { text += " One endgame at a time." }
        if badge.puzzles > 1 { text += " Up to five puzzles per set, one per game." }
        return text
    }

    private var toggle: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 5) {
                Text(badge.description)
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption.bold())
            }.font(.callout.weight(.semibold)).foregroundStyle(Desk.accent).fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge.description)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .help(expanded ? "Hide review choices" : "Choose what to review")
    }

    @ViewBuilder
    private func row(_ activity: DueActivity, _ title: String, _ symbol: String, _ count: Int) -> some View {
        if count > 0 {
            Button { start(activity) } label: {
                HStack(spacing: 8) {
                    Image(systemName: symbol).frame(width: 16)
                    Text(title)
                    Spacer()
                    Text(String(count)).monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption)
                }
            }
            .buttonStyle(DeskButton(wide: true))
            .accessibilityLabel("Review \(title), \(count) due")
        }
    }
}

struct DuePuzzleRound: Identifiable {
    let id = UUID()
    let puzzles: [ReferencePuzzle]
    let sources: [ReferenceSource]

    @MainActor static func load(library: Library, store: ReferencePuzzleStore) async throws -> Self? {
        let linked = await ReferenceShelf.linkedCollections()
        let due = try await library.practice.todayReferenceReviews(in: library.gamesByID, linked: linked, store: store)
        try Task.checkCancellation()
        let shelf = ReferenceShelf()
        shelf.load()
        let sources = shelf.sources.filter { (try? $0.checkFile()) != nil }
        let available = Set(sources.map(\.id))
        let puzzles = ReferenceDeck.round(due.filter { $0.origins.contains { available.contains($0.digest) } })
        guard !puzzles.isEmpty else { return nil }
        return Self(puzzles: puzzles, sources: sources)
    }
}

struct DuePuzzlePlayer: View {
    let round: DuePuzzleRound
    @Environment(\.closeWorkspace) private var close
    @Environment(PuzzleRefill.self) private var refill
    @State private var index = 0
    @State private var recall = PuzzleRecall()

    var body: some View {
        let puzzle = round.puzzles[index]
        ReferenceTurn(seed: puzzle, sources: round.sources, remaining: round.puzzles.count - index,
                      directed: true, reason: nil, leave: close) { previous in
            if let previous { recall.previous = previous }
            if index + 1 < round.puzzles.count { index += 1 }
            else { close() }
        }
        .id(puzzle.id)
        .onDisappear { refill.inventoryChanged() }
        .analysisHost("Back to puzzles")
        .puzzleRecallHost(recall)
    }
}
