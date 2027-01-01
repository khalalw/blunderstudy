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
        let due = done.filter(\.due).count
        let elapsed = Int(session.elapsed)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Session complete").font(.displayTitle).accessibilityAddTraits(.isHeader)
                    if let summary {
                        if summary.graded > 0 {
                            Text("\(summary.sound) of \(summary.graded) sound").font(.trainingTitle).monospacedDigit()
                        }
                        if !summary.ungraded.isEmpty {
                            let positions = summary.ungraded.map(String.init).joined(separator: ", ")
                            Text("Ungraded · \(summary.ungraded.count == 1 ? "Position" : "Positions") \(positions)")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if summary.studies > 0 { Text(Desk.count(summary.studies, "study position")) }
                        if summary.endings > 0 { Text(Desk.count(summary.endings, "endgame")) }
                        let other = done.count - summary.graded - summary.ungraded.count - summary.studies - summary.endings
                        if other > 0 { Text("\(other) unscored or unavailable").foregroundStyle(Desk.muted) }
                    }
                    Text("\(Desk.count(done.count, "position")) completed  ·  \(elapsed / 60) min \(elapsed % 60) sec")
                        .monospacedDigit().foregroundStyle(Desk.muted)
                    if due > 0 { Text("\(Desk.count(due, "scheduled review")) completed") }
                    if done.count != session.results.count {
                        Text("\(session.results.count - done.count) skipped or unfinished").foregroundStyle(Desk.muted)
                    }
                }

                if let takeaway = highlights.compactMap(\.reminder).first ?? highlights.compactMap(\.cardIdea).first
                    ?? highlights.first?.prompt {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("For your next game").font(.headline).foregroundStyle(Desk.accent)
                        Text(takeaway).fixedSize(horizontal: false, vertical: true)
                        if let date = summary?.nextReview {
                            Text(Self.nextReview(date)).font(.callout).foregroundStyle(Desk.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).deskPanel(14)
                }

                if let summary, !summary.explanations.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(summary.explanations, id: \.self) { reason in
                            let numbers = summary.picks.keys.sorted().filter { summary.picks[$0] == reason }
                            let prefix = numbers.count == 1 ? "Position" : "Positions"
                            Text("\(prefix) \(numbers.map(String.init).formatted(.list(type: .and)))").font(.headline)
                            Text(reason).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if !highlights.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Worth revisiting").font(.trainingTitle).accessibilityAddTraits(.isHeader)
                        HStack(alignment: .top, spacing: 16) {
                            ForEach(highlights) { item in
                                card(item)
                            }
                        }
                    }
                }

                Button("Done") { if library.endToday(session) { close() } }
                    .keyboardShortcut(.defaultAction).buttonStyle(DeskButton(primary: true, wide: true))
                if let summary, !summary.reasons.isEmpty {
                    DisclosureGroup("Why these positions?") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(summary.reasons, id: \.number) { reason in
                                HStack(alignment: .firstTextBaseline) {
                                    Text("\(reason.number)").monospacedDigit()
                                    Text(reason.text).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Text("Each activity keeps its own results and review dates.").font(.callout)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(Desk.muted).padding(.top, 8)
                    }
                }
            }
            .frame(maxWidth: highlights.count > 1 ? 744 : 490, alignment: .leading)
            .padding(32).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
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
                        Label("Review", systemImage: "arrow.right").labelStyle(.titleAndIcon)
                            .font(.headline).foregroundStyle(Desk.accent).padding(.top, 4)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let idea = item.cardIdea,
                   highlights.contains(where: { $0.reminder != nil }) || highlights.first(where: { $0.cardIdea != nil })?.id != item.id {
                    Text(idea).fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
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
        case .miss: "Position \(id) · Miss"
        case .hint: "Position \(id) · Hint used"
        case .sound: "Position \(id) · Sound"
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

    fileprivate var prompt: String {
        switch outcome {
        case .recalled, .different, .revealed: "When you recognize a familiar position, check what changed on the last move before playing your prepared reply."
        case .ending, .lostGoal: "Before trading, picture the ending and count how many moves each king needs."
        default: "Before you move, picture your opponent’s strongest check or capture. Does your idea still work?"
        }
    }

    fileprivate var reminder: String? {
        switch focus {
        case .skill(.check): "When checked, look for captures and blocks as well as king moves."
        case .skill(.opening): "Before developing, check what your opponent’s last move threatens."
        case .skill(.middle): "Before committing to a plan, look for your opponent’s most forcing reply."
        case .skill(.end): "Before trading, picture the ending and check whose king arrives first."
        case .conversion: "Before simplifying a winning ending, check that the resulting position still wins."
        case .holding: "When defending an ending, look for a route to a drawn position before trading."
        default: nil
        }
    }
}
