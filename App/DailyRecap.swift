import SwiftUI
import TrainerCore

struct DailyRecap: View {
    let library: Library
    let session: DailySession
    let close: () -> Void
    let shownReferences: Set<UUID>
    @State private var summary: DailySummary?
    private var highlights: [DailyHighlight] { summary?.highlights ?? [] }
    @State private var reviewing: DailyHighlight?

    var body: some View {
        let done = session.results.filter(\.completed)
        let elapsed = Int(session.elapsed)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Session complete").font(.displayTitle).accessibilityAddTraits(.isHeader)
                        Text("\(Desk.count(done.count, "position")) completed  ·  \(elapsed / 60) min \(elapsed % 60) sec")
                            .monospacedDigit().foregroundStyle(Desk.muted)
                        if done.count != session.results.count {
                            Text("\(session.results.count - done.count) skipped or unfinished").foregroundStyle(Desk.muted)
                        }
                    }
                    if let summary {
                        let example = highlights.first { $0.nextGameQuestion != nil }
                        if let example, let question = example.nextGameQuestion, let idea = example.cardIdea {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("For your next game").font(.headline).foregroundStyle(Desk.accent)
                                Text(question).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                                Text(idea).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        results(summary, completed: done.count)
                        if let date = summary.nextReview {
                            Text(Self.nextReview(date)).font(.callout).foregroundStyle(Desk.muted)
                        }
                        if !highlights.isEmpty {
                            HStack(alignment: .top, spacing: 16) {
                                ForEach(highlights) { item in card(item) }
                            }
                        }
                        LaterDecisionLink(library: library, session: session)
                        if !summary.reasons.isEmpty {
                            DisclosureGroup("Why these positions?") {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(summary.reasons, id: \.number) { reason in
                                        HStack(alignment: .firstTextBaseline) {
                                            Text("\(reason.number)").monospacedDigit()
                                            Text(reason.text).fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .foregroundStyle(Desk.muted).padding(.top, 8)
                            }
                        }
                    } else {
                        ProgressView("Preparing your recap…")
                    }
                }
                .frame(maxWidth: highlights.count > 1 ? 744 : 490, alignment: .leading)
                .padding(28).frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            Button("Done") { if library.endToday(session) { close() } }
                .keyboardShortcut(.defaultAction).buttonStyle(DeskButton(primary: true, wide: true))
                .frame(maxWidth: 490).padding(.horizontal, 28).padding(.vertical, 16)
        }
        .task(id: library.practiceChangeNumber) {
            guard library.practice.daily?.id == session.id else { return }
            let found = await library.practice.dailySummary(games: library.gamesByID, analyses: library.analyses,
                                                            shownReferences: shownReferences)
            if !Task.isCancelled { summary = found }
        }
        .workspaceDestination(item: $reviewing) { item in
            PreviousPuzzleReview(puzzle: PreviousPuzzle(highlight: item), highlight: item)
                .analysisHost("Back to position")
        }
    }

    private func results(_ summary: DailySummary, completed: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            tally("Your games · Practice", summary.personal, result: "sound")
            tally("Your games · Due reviews", summary.reviews, result: "sound")
            tally("Unfamiliar puzzles", summary.unfamiliar, result: "solved")
            tally("Puzzle reviews", summary.puzzleReviews, result: "solved")
            tally("Sample positions", summary.samples, result: "sound")
            tally("Saved lines", summary.recall, result: "recalled")
            if summary.endings > 0 { Text(Desk.count(summary.endings, "endgame")) }
            if !summary.ungraded.isEmpty {
                let positions = summary.ungraded.map(String.init).joined(separator: ", ")
                Text("Ungraded · \(summary.ungraded.count == 1 ? "Position" : "Positions") \(positions)")
            }
            let other = completed - summary.graded - summary.ungraded.count - summary.studies - summary.endings
            if other > 0 { Text("\(other) unscored or unavailable") }
            if completed > other {
                Text("First results are saved separately. Retries leave them unchanged.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func tally(_ label: String, _ tally: DailySummary.Tally, result: String) -> some View {
        if tally.attempts > 0 || tally.assisted > 0 {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(.headline)
                Spacer()
                if tally.attempts > 0 { Text("\(tally.successes) of \(tally.attempts) \(result)") }
                if tally.assisted > 0 { Text("\(tally.assisted) assisted").foregroundStyle(Desk.muted) }
            }
            .monospacedDigit().accessibilityElement(children: .combine)
        }
    }

    static func nextReview(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let day: String
        if date <= now { return "A position from this session is due again. Open Today to practice." }
        if calendar.isDate(date, inSameDayAs: now) { day = "today" }
        else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                calendar.isDate(date, inSameDayAs: tomorrow) { day = "tomorrow" }
        else { day = date.formatted(date: .abbreviated, time: .omitted) }
        return "Next review from this session · \(day) at \(date.formatted(date: .omitted, time: .shortened)). Open Today to try it again."
    }

    private func card(_ item: DailyHighlight) -> some View {
        let board = item.root.board
        return Button { reviewing = item } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    ChessBoard(position: board, side: board.turn, coordinateInset: 0, showsCoordinates: false)
                        .frame(width: 124, height: 124).allowsHitTesting(false).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.title).font(.headline)
                        Text(item.detail).font(.callout).foregroundStyle(Desk.muted)
                        if let date = item.due {
                            Text("Due \(date.formatted(date: .abbreviated, time: .omitted))").font(.callout)
                        }
                        Label("Replay", systemImage: "arrow.right").labelStyle(.titleAndIcon)
                            .font(.headline).foregroundStyle(Desk.accent).padding(.top, 4)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .deskPanel(14).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Review this position without changing the first result.")
    }
}

extension DailyHighlight {
    var title: String {
        switch outcome {
        case .miss: reference && puzzleLine ? "Position \(id) · Off the line" : "Position \(id) · Miss"
        case .hint: "Position \(id) · Hint used"
        case .sound: reference ? "Position \(id) · Solved" : "Position \(id) · Sound"
        case .ungraded: "Position \(id) · Ungraded"
        case .recalled: "Position \(id) · Line recalled"
        case .different: "Position \(id) · Off the saved line"
        case .revealed: "Position \(id) · Line revealed"
        case .ending: "Position \(id) · Endgame"
        case .lostGoal(let exact): "Position \(id) · \(exact ? "Missed goal" : "Possible slip")"
        }
    }

    fileprivate var detail: String {
        switch outcome {
        case .hint: return "First try counted as a miss"
        case .revealed: return "Review your saved replies"
        case .different:
            guard let move = played.first.flatMap(root.board.parse) else { return "Review your move" }
            return "First try · \(root.board.numberedSAN(move))"
        case .ending, .lostGoal:
            guard let move = played.first.flatMap(root.board.parse) else { return "Replay the ending" }
            return "You played \(root.board.san(move))"
        default:
            let moves = root.board.replayForDisplay(played)
            guard let last = moves.last else { return "Review your move" }
            return moves.count == 1 ? "First try · \(last.san)" : "First try · move \(moves.count / 2 + 1) · \(last.san)"
        }
    }
}
