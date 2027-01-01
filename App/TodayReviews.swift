import SwiftUI
import TrainerCore

enum TodayActivity: Equatable {
    case decisions, puzzles, study(StudyReviewGroup)
}

struct TodayReviews: View {
    let badge: ReviewBadge
    let estimate: String
    var catchUp: (() -> Void)?
    let start: (TodayActivity) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(estimate).fixedSize()
                    Spacer(minLength: 12)
                    if badge.hasChoices { toggle }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(estimate).fixedSize(horizontal: false, vertical: true)
                    if badge.hasChoices { toggle }
                }
            }
            if expanded, badge.hasChoices {
                VStack(spacing: 6) {
                    if badge.count > 3, let catchUp {
                        Button("Review up to three", action: catchUp)
                            .buttonStyle(DeskButton(wide: true))
                            .help("Start with the oldest reviews. The rest keep their dates.")
                    }
                    row(.decisions, "Saved decisions", "bookmark", badge.decisions)
                    row(.study(.due), "Study reviews", "books.vertical", badge.studies)
                    row(.puzzles, "Reference puzzles", "puzzlepiece.extension", badge.puzzles)
                    if badge.count > 0 && badge.newStudies > 0 { Divider() }
                    row(.study(.new), "New study positions", "book", badge.newStudies)
                }
                if !scope.isEmpty {
                    Text(scope)
                        .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: badge.hasChoices) { if !badge.hasChoices { expanded = false } }
    }

    private var scope: String {
        var text = [String]()
        if badge.decisions > DueReviews.decisionLimit {
            text.append("Up to \(DueReviews.decisionLimit) saved decisions per set.")
        }
        if badge.puzzles > 1 { text.append("Up to five reference puzzles per set, one per game.") }
        if badge.newStudies > 0 { text.append("New positions enter review after your first attempt.") }
        return text.joined(separator: " ")
    }

    private var summary: String {
        guard badge.newStudies > 0 else { return badge.description }
        guard badge.count > 0 else { return newDescription }
        return "\(badge.description) · \(badge.newStudies.formatted()) new"
    }

    private var newDescription: String {
        badge.newStudies == 1 ? "1 new study position" : "\(badge.newStudies.formatted()) new study positions"
    }

    private var toggle: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 5) {
                Text(summary)
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption.bold())
            }.font(.callout.weight(.semibold)).fixedSize()
        }
        .buttonStyle(QuietButton())
        .accessibilityLabel(badge.count > 0 && badge.newStudies > 0 ? "\(badge.description), \(newDescription)" : summary)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .help(expanded ? "Hide practice choices" : "Choose what to practice")
    }

    @ViewBuilder
    private func row(_ activity: TodayActivity, _ title: String, _ symbol: String, _ count: Int) -> some View {
        if count > 0 {
            Button { start(activity) } label: {
                HStack(spacing: 8) {
                    Image(systemName: symbol).frame(width: 16)
                    Text(title)
                    Spacer()
                    Text(count.formatted()).monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption)
                }
            }
            .buttonStyle(DeskButton(wide: true))
            .accessibilityLabel(activity == .study(.new) ? "\(title), \(count)" : "\(title), \(count) due")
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
