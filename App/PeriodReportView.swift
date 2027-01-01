import SwiftUI
import TrainerCore

struct ReportActions: View {
    let library: Library
    var period: (pool: MaterialPool, window: DateInterval)?
    @State private var confidence = false
    @State private var transfer = false

    var body: some View {
        Group {
            if period != nil {
                Menu("More reports", systemImage: "ellipsis") {
                    Button("Confidence") { confidence = true }
                    Button("Transfer · Experimental") { transfer = true }
                }
                .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden)
                .fixedSize().help("More reports")
            } else {
                Button("Confidence") { confidence = true }
            }
        }
        .workspaceDestination(isPresented: $confidence) { ConfidenceReport(library: library, period: period) }
        .workspaceDestination(isPresented: $transfer) { TransferPage(library: library) }
    }
}

private struct ConfidenceReport: View {
    @Environment(\.closeWorkspace) private var dismiss
    let library: Library
    let period: (pool: MaterialPool, window: DateInterval)?
    @State private var allHistory = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                WorkspaceBackButton("Reports", action: dismiss)
                Spacer()
                if period != nil {
                    SegmentedChoice(title: "Confidence scope", selection: $allHistory,
                                    options: [("Selected group and period", false), ("All history", true)])
                        .fixedSize()
                }
            }.padding(.horizontal, 22).padding(.top, 14)
            let filter = allHistory ? nil : period
            CalibrationView(library: library, pool: filter?.pool, window: filter?.window)
                .id(allHistory)
        }
    }
}

struct PeriodReportView: View {
    let library: Library
    let pool: MaterialPool
    @Environment(LocalEngine.self) private var engine
    @Environment(\.analysisHold) private var hold
    @State private var period = ReportPeriod.week
    @State private var date = Date.now
    @State private var focus = Topic.summary
    @State private var selected: GameMoment?
    @State private var attempt: Attempt?
    @State private var game: LibraryGame?

    private var window: DateInterval { period.interval(containing: date) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SegmentedChoice(title: "Period", selection: $period,
                                options: ReportPeriod.allCases.map { ($0.rawValue, $0) })
                    .frame(width: 192)
                Spacer()
                if window.end <= .now { Button("Today") { date = .now } }
                Button("Previous period", systemImage: "chevron.left") { step(-1) }.labelStyle(.iconOnly)
                Text(title).font(.headline).monospacedDigit()
                Button("Next period", systemImage: "chevron.right") { step(1) }
                    .labelStyle(.iconOnly).disabled(window.end > .now)
                ReportActions(library: library, period: (pool, window))
            }
            ReportSnapshot(revision: library.changeNumber, filter: Load(window: window, pool: pool),
                           loading: "Checking this period…") {
                [games = library.games, analyses = library.analyses, practice = library.practice, temporary = library.temporary, pool, window] in
                let items = games.filter { item in
                    MaterialPool(item) == pool && item.game.playedAt.map { $0 >= window.start && $0 < window.end } == true
                }
                let exact = await EndgameTables.shared.confirmedChoices(items: items, analyses: analyses)
                let now = Date.now
                let examples = temporary ? nil : try? ReferencePuzzleStore.shared.exampleResults(in: window, now: now)
                let report = PeriodReport(games: games, analyses: analyses, practice: practice, pool: pool, window: window,
                                          now: now, confirmedEndings: exact)
                return (report, examples)
            } content: { report, examples in
                results(report, examples: examples)
            }
        }
        .workspaceDestination(item: $selected) { MomentReview(library: library, moment: $0, title: "Reports") }
        .workspaceDestination(item: $attempt) { AttemptReview(library: library, id: $0.id) }
        .workspaceDestination(item: $game) { item in
            GameReview(item: item, library: library, backTitle: "Reports") { game = nil }
        }
    }

    private enum Topic: String, CaseIterable {
        case summary = "Training review", practice = "Practice", later = "In later games"
        case patterns = "Recurring themes", games = "Games"
    }

    private func results(_ report: PeriodReport, examples: ExampleSummary?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Before the first analysis, keep setup and the game list in reach.
            // A quiet week can still have practice from older games.
            let awaitingAnalysis = !report.games.isEmpty && report.skills.checked == 0 &&
                report.firstTries.isEmpty && report.retention.isEmpty && report.practiced.isEmpty &&
                report.later.isEmpty && examples?.results.isEmpty != false
            if awaitingAnalysis {
                analysisStatus(report)
            } else {
                SegmentedChoice(title: "Report", selection: $focus,
                                options: Topic.allCases.map { ($0.rawValue, $0) })
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    switch awaitingAnalysis ? .games : focus {
                    case .summary:
                        summary(report, examples: examples)
                    case .practice:
                        reviews(report)
                    case .later:
                        laterGames(report, details: true)
                    case .patterns:
                        if report.skills.checked == 0 { analysisStatus(report) }
                        mistakes(report)
                    case .games:
                        Text("Games completed this period").font(.title3.bold())
                        if !awaitingAnalysis && report.skills.checked == 0 { analysisStatus(report) }
                        if !report.games.isEmpty, !library.showsOpeningNames { HiddenOpening(library: library) }
                        ForEach(report.games) { item in
                            row("vs. \(item.opponent) · \(item.date)", item.result, item: item) { game = item }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.id(focus).id(window)
            HStack {
                Text("\(Desk.count(report.games.count, "game"))  ·  \(report.skills.checked) of \(report.skills.total) moves checked  ·  \(report.skills.disputed) disputed")
                Spacer()
                if report.undated > 0 { Text("\(Desk.count(report.undated, "undated game")) excluded") }
            }.font(.callout).foregroundStyle(Desk.muted)
        }
    }

    @ViewBuilder private func summary(_ report: PeriodReport, examples: ExampleSummary?) -> some View {
        Text(period == .week ? "Weekly training review" : "Monthly training review").font(.title2.bold())
        if !report.practiced.isEmpty {
            Text("Practiced · \(report.practiced.prefix(3).map(\.title).joined(separator: " · "))")
                .foregroundStyle(Desk.muted)
        }
        HStack(spacing: 10) {
            tally("First tries", sound: report.firstTries.count { $0.score == .sound },
                  total: report.firstTries.count, detail: "Sound moves")
            tally("Due reviews", sound: report.retention.count { $0.score == .sound },
                  total: report.retention.count, detail: "Passed on return")
            let puzzles = examples?.results.values
            tally("Unfamiliar puzzles", sound: puzzles?.reduce(0) { $0 + $1.solved } ?? 0,
                  total: puzzles?.reduce(0) { $0 + $1.attempted } ?? 0,
                  detail: examples == nil ? "Results unavailable" :
                    examples?.unreadable != 0 ? "Results incomplete" : "Solved · All groups")
        }
        if let next = report.nextPractice, let first = next.moments.first {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Practice next").font(.callout).foregroundStyle(Desk.muted)
                    Text(next.title).font(.title3.bold())
                }
                Spacer()
                Button("Review a move") { selected = first }.buttonStyle(QuietButton())
                InsightPracticeButton(library: library, moments: next.moments)
            }.deskPanel(14)
        } else if report.skills.checked == 0 {
            analysisStatus(report)
        } else {
            Text("Keep up with scheduled reviews on Today. Try an unfamiliar puzzle to test a fresh position.")
        }
        laterGames(report, details: false)
    }

    private func tally(_ title: String, sound: Int, total: Int, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            Text(total == 0 ? "—" : "\(sound) of \(total)").font(.title2.bold().monospacedDigit())
            Text(detail).font(.callout).foregroundStyle(Desk.muted)
        }.deskPanel(14).accessibilityElement(children: .combine)
    }

    private struct Load: Equatable {
        let window: DateInterval
        let pool: MaterialPool
    }

    private var title: String {
        if period == .month { return window.start.formatted(.dateTime.month(.wide).year()) }
        let last = window.end.addingTimeInterval(-1)
        return window.start.formatted(.dateTime.month().day()) + " – " + last.formatted(.dateTime.month().day().year())
    }

    private func step(_ direction: Int) {
        date = direction > 0 ? window.end : window.start.addingTimeInterval(-1)
    }

    @ViewBuilder private func analysisStatus(_ data: PeriodReport) -> some View {
        let games = data.games.count == 1 ? "this game" : "these \(data.games.count) games"
        if data.games.isEmpty {
            Text("No dated games in this period. Try a different week or month.")
        } else if data.skills.total == 0 {
            Text("You made no moves in \(games).")
        } else if engine.url == nil {
            HStack {
                Text("Connect Stockfish to find patterns in \(games).")
                AnalysisSettingsLink { Text("Connect Stockfish") }.buttonStyle(DeskButton())
            }
        } else if !library.reportingGames.isDisjoint(with: data.games.map(\.id)) {
            Text("Checking moves for patterns…")
        } else if data.games.contains(where: { library.analyses[$0.id]?.state == .queued }) {
            if library.analysisProblem != nil {
                Text("Analysis stopped. Retry in Games.")
            } else if let hold {
                Text(hold.rawValue)
            } else {
                Text(library.busy == nil ? "Checking moves for patterns…" : "Analysis queued.")
            }
        } else {
            HStack {
                Text("Analyze \(games) to find patterns.")
                Button("Queue analysis") { library.setAnalysis(.queued, for: data.games) }
                    .buttonStyle(DeskButton()).disabled(library.busy != nil)
            }
        }
    }

    @ViewBuilder private func mistakes(_ data: PeriodReport) -> some View {
        Text("Recurring mistakes in games").font(.system(size: 16, weight: .semibold))
        Text("\(DecisionPattern.recurrenceRule) Themes can overlap.")
            .foregroundStyle(.secondary)
        let themes = data.recurringThemes
        if themes.isEmpty {
            Text(data.skills.emptyMessage)
        }
        let misses = data.skills.groups.prefix(3).flatMap(\.examples).filter { $0.grade == .miss }
        ForEach(themes) { group in
            DisclosureGroup("\(group.id.title) · \(group.misses) missed of \(group.resolved) graded") {
                ForEach(group.examples.filter { !$0.disputed && $0.grade == .miss }) { example in
                    moment(example.moment, value: example.moment.san)
                }
            }.deskPanel(12)
        }
        if !misses.isEmpty {
            DisclosureGroup("All verified misses · \(misses.count)") {
                ForEach(misses) { example in moment(example.moment, value: example.moment.san) }
            }.deskPanel(12)
        }
    }

    @ViewBuilder private func reviews(_ report: PeriodReport) -> some View {
        Text("First tries").font(.title3.bold())
        Text("Your first unaided answers to new positions from this group. Hints and retries stay out.")
            .foregroundStyle(Desk.muted)
        if report.firstTries.isEmpty { Text("No graded first tries in this period.") }
        answers(report.firstTries)
        Divider()
        Text("Due reviews").font(.title3.bold())
        Text("Graded returns to scheduled positions. Hints count as misses. Early attempts and retries stay out.")
            .foregroundStyle(Desk.muted)
        if report.retention.count < 10 || Set(report.retention.map(\.exercise)).count < 3 {
            Text("Too little evidence to summarize retention.")
        }
        answers(report.retention)
    }

    private func answers(_ attempts: [Attempt]) -> some View {
        ForEach(attempts) { answer in
            row("\(answer.submitted.formatted(date: .abbreviated, time: .shortened)) · \(answer.san)",
                answer.score == .sound ? "Sound" : "Missed") { attempt = answer }
        }
    }

    @ViewBuilder private func laterGames(_ report: PeriodReport, details: Bool) -> some View {
        HStack {
            Text("In later games · Experimental").font(.title3.bold())
            Spacer()
            if !details && !report.later.isEmpty {
                Button("See all examples") { focus = .later }.buttonStyle(.link)
            }
        }
        if report.transfer.invalidated {
            Text("The original defense is disputed or no longer verifiable.")
        }
        if report.later.isEmpty {
            Text("Practice a defense or a reply to check from synced rated rapid or blitz games. After feedback, look here for similar decisions in your next 90 days of play.")
                .foregroundStyle(Desk.muted)
        } else {
            ForEach(report.later) { skill in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(skill.id.title).font(.headline)
                        Spacer()
                        Button("Original exercise") {
                            if let original = skill.original { attempt = original }
                            else { selected = skill.source }
                        }.buttonStyle(.link)
                            .accessibilityLabel("Review original exercise · \(skill.id.title)")
                    }
                    if window.start > skill.feedback.addingTimeInterval(90 * 86400) {
                        Text("The 90 days after feedback ended before this period. Choose an earlier date.")
                    } else if skill.graded > 0 {
                        Text(skill.id == .material ?
                             "You protected the piece in \(skill.sound) of \(skill.graded) new positions." :
                             "You found a sound reply in \(skill.sound) of \(skill.graded) new positions.")
                    } else {
                        Text("No graded choices in new positions during this period.")
                    }
                    if let recall = skill.recall, !skill.missesAfterRecall.isEmpty {
                        let count = Desk.count(Set(skill.missesAfterRecall.map { $0.item.id }).count, "game")
                        let missed = skill.id == .material ? "left a piece exposed" : "missed a stronger reply to check"
                        Text("You passed this review on \(recall.submitted.formatted(date: .abbreviated, time: .omitted)), then \(missed) in \(count).")
                    }
                    if details {
                        Text("First feedback on \(skill.feedback.formatted(date: .abbreviated, time: .omitted)) · \(skill.complete) of \(skill.games) games fully checked · \(skill.repeats) repeats · \(skill.excluded) excluded · \(skill.choices.count - skill.graded) unresolved")
                            .font(.callout).foregroundStyle(Desk.muted)
                        ForEach(skill.choices) { choice in
                            moment(choice.moment, value: outcome(choice, skill: skill.id))
                        }
                    }
                }.deskPanel(14)
            }
            Text(details ?
                "Only new positions from the same account, site and clock within 90 days of feedback count. A game must start after feedback and finish in this period. A position can involve both skills." :
                "These examples can’t show whether practice helped.")
                .font(.callout).foregroundStyle(Desk.muted)
        }
    }

    private func outcome(_ row: LaterDecisions.Choice, skill: DecisionContext) -> String {
        guard let grade = row.grade else { return "Unresolved" }
        if skill == .material { return grade == .sound ? "Protected" : "Left exposed" }
        return grade == .sound ? "Sound" : "Missed"
    }

    private func moment(_ example: GameMoment, value detail: String) -> some View {
        row("vs. \(example.item.opponent) · \(example.item.date) · Move \(example.ply / 2 + 1)", detail, item: example.item) { selected = example }
    }

    private func row(_ text: String, _ value: String, item: LibraryGame? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading) {
                    Text(text)
                    if library.showsOpeningNames, let name = item?.game.openingName {
                        Text(name).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer()
                Text(value).bold()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.padding(.vertical, 7).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
