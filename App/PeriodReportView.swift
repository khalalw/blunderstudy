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
                    Picker("Confidence scope", selection: $allHistory) {
                        Text("Selected group and period").tag(false)
                        Text("All history").tag(true)
                    }.deskSegments().labelsHidden().fixedSize()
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
    @State private var report: PeriodReport?
    @State private var focus = 0
    @State private var selected: GameMoment?
    @State private var attempt: Attempt?
    @State private var game: LibraryGame?

    private var window: DateInterval { period.interval(containing: date) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Picker("Period", selection: $period) {
                    ForEach(ReportPeriod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.deskSegments().labelsHidden().frame(width: 192)
                Spacer()
                if window.end <= .now { Button("Today") { date = .now } }
                Button("Previous period", systemImage: "chevron.left") { step(-1) }.labelStyle(.iconOnly)
                Text(title).font(.headline).monospacedDigit()
                Button("Next period", systemImage: "chevron.right") { step(1) }
                    .labelStyle(.iconOnly).disabled(window.end > .now)
                ReportActions(library: library, period: (pool, window))
            }
            if let report {
                // Due reviews can come from games played before this period.
                let hasResults = report.skills.checked > 0 || !report.retention.isEmpty || !report.transfer.later.rows.isEmpty
                if hasResults {
                    HStack(spacing: 10) {
                        metric(0, "Recurring themes", report.skills.hasEnoughForRecurrence ? "\(report.recurringThemes.count)" : "—", "arrow.triangle.2.circlepath")
                        metric(1, "Due reviews passed", "\(report.retention.filter { $0.score == .sound }.count) / \(report.retention.count)", "calendar")
                        metric(2, "Unfamiliar defenses", "\(report.transfer.later.saves) / \(report.transfer.later.resolved)", "shield")
                    }
                }
                if hasResults || report.undated > 0 {
                    HStack {
                        if hasResults {
                            Button(Desk.count(report.games.count, "game")) { focus = 3 }.buttonStyle(.link)
                            Text("·  \(report.skills.checked) / \(report.skills.total) moves checked  ·  \(report.skills.disputed) disputed")
                            Spacer()
                        }
                        if report.undated > 0 {
                            Text(report.undated == 1 ? "1 undated game excluded" : "\(report.undated) undated games excluded")
                        }
                    }.foregroundStyle(.secondary).font(.callout)
                }
                let unchecked = report.skills.checked == 0 && (!hasResults || focus == 0)
                if unchecked {
                    if report.skills.total > 0 { Text(report.skills.emptyMessage) }
                    analysisStatus(report)
                }
                if !unchecked || !report.games.isEmpty {
                    Divider()
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            switch unchecked ? 3 : focus {
                            case 0: mistakes(report)
                            case 1: reviews(report.retention)
                            case 2: transfer(report.transfer)
                            default:
                                Text("Games completed this period").font(.system(size: 16, weight: .semibold))
                                openingNotice(hasGames: !report.games.isEmpty)
                                ForEach(report.games) { item in
                                    row("vs. \(item.opponent) · \(item.date)", item.result, item: item) { game = item }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.id(focus).id(window)
                }
            } else {
                ProgressView("Checking this period…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: Load(window: window, revision: library.changeNumber)) {
            let games = library.games, analyses = library.analyses, practice = library.practice
            let task = Task.detached(priority: .userInitiated) { [pool, window] in
                let items = games.filter { MaterialPool($0) == pool && $0.game.playedAt.map(window.contains) == true }
                let exact = await EndgameTables.shared.confirmedChoices(items: items, analyses: analyses)
                return PeriodReport(games: games, analyses: analyses, practice: practice, pool: pool, window: window,
                                    confirmedEndings: exact)
            }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { report = result }
        }
        .onChange(of: window) { report = nil }
        .workspaceDestination(item: $selected) { MomentReview(library: library, moment: $0, title: "Reports") }
        .workspaceDestination(item: $attempt) { AttemptReview(library: library, id: $0.id) }
        .workspaceDestination(item: $game) { item in
            GameReview(item: item, library: library, backTitle: "Reports") { game = nil }
        }
    }

    private struct Load: Equatable {
        let window: DateInterval
        let revision: Int
    }

    private var title: String {
        if period == .month { return window.start.formatted(.dateTime.month(.wide).year()) }
        let last = window.end.addingTimeInterval(-1)
        return window.start.formatted(.dateTime.month().day()) + " – " + last.formatted(.dateTime.month().day().year())
    }

    private func step(_ direction: Int) {
        date = direction > 0 ? window.end : window.start.addingTimeInterval(-1)
    }

    private func metric(_ index: Int, _ label: String, _ value: String, _ symbol: String) -> some View {
        Button { focus = index } label: {
            VStack(alignment: .leading, spacing: 7) {
                Label(label, systemImage: symbol).font(.callout.weight(.medium))
                Text(value == "0 / 0" ? "—" : value).font(.title.bold().monospacedDigit())
            }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                .background(focus == index ? Desk.accent.opacity(0.14) : Desk.surface)
                .overlay(alignment: .bottom) { if focus == index { Rectangle().fill(Desk.accent).frame(height: 3) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(focus == index ? .isSelected : [])
    }

    @ViewBuilder private func analysisStatus(_ data: PeriodReport) -> some View {
        let games = data.games.count == 1 ? "this game" : "these \(data.games.count) games"
        if data.games.isEmpty {
            Text("No dated games in this period. Try a different week or month.")
        } else if data.skills.total == 0 {
            Text("You made no moves in \(games).")
        } else if engine.url == nil {
            HStack {
                Text("Set up Stockfish to find patterns in \(games).")
                AnalysisSettingsLink { Text("Set up Stockfish") }.buttonStyle(DeskButton())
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
        openingNotice(hasGames: !themes.isEmpty || !misses.isEmpty)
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

    @ViewBuilder private func reviews(_ attempts: [Attempt]) -> some View {
        Text("Retention on due reviews").font(.system(size: 16, weight: .semibold))
        Text("Graded returns to existing FSRS cards since tracking began. Hints count as misses. Early attempts and retries are excluded.")
            .foregroundStyle(.secondary)
        if attempts.count < 10 || Set(attempts.map(\.exercise)).count < 3 {
            Text("Too little evidence to summarize retention.")
        }
        ForEach(attempts) { answer in
            row("\(answer.submitted.formatted(date: .abbreviated, time: .shortened)) · \(answer.san)",
                answer.score == .sound ? "Sound" : "Missed") { attempt = answer }
        }
    }

    @ViewBuilder private func transfer(_ ledger: TransferReport) -> some View {
        let later = ledger.later
        Text("Attacked pieces in unfamiliar positions · Experimental").font(.system(size: 16, weight: .semibold))
        if ledger.invalidated {
            Text("The original feedback is disputed or no longer verifiable.")
        } else if let date = ledger.feedback {
            Text("After feedback on \(date.formatted(date: .abbreviated, time: .omitted)) · \(later.complete) / \(later.items.count) later games analyzed · \(later.repeats.count) exact repeats excluded · \(later.uncertain) unresolved")
                .foregroundStyle(.secondary)
            if !later.enough { Text("Too little evidence for a comparison.") }
            openingNotice(hasGames: !later.rows.isEmpty)
            ForEach(later.rows) { example in
                moment(example.moment, value: example.review.outcome.title)
            }
        } else {
            Text("No comparison yet. Choose a group with synced rated rapid or blitz games and review a graded defense to start tracking later games.")
        }
    }

    private func moment(_ example: GameMoment, value detail: String) -> some View {
        row("vs. \(example.item.opponent) · \(example.item.date) · Move \(example.ply / 2 + 1)", detail, item: example.item) { selected = example }
    }

    @ViewBuilder private func openingNotice(hasGames: Bool) -> some View {
        if hasGames, !library.showsOpeningNames {
            HiddenOpening(library: library)
        }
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
