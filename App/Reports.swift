import SwiftUI
import TrainerCore

struct ReportBody: View {
    let library: Library
    let scope: ReportScope

    var body: some View {
        ReportSnapshot(revision: library.changeNumber, filter: scope, loading: "Checking positions…") {
            [games = library.games, analyses = library.analyses, practice = library.practice, scope] in
            let dashboard = GameDashboard(games: games, analyses: analyses, pool: scope.pool,
                                          days: scope.days == 0 ? nil : scope.days)
            let verified = await EndgameTables.shared.confirmedChoices(items: dashboard.items, analyses: analyses)
            let report = SkillReport(items: dashboard.items, analyses: analyses, practice: practice, confirmedEndings: verified)
            return (report, report.endgamesByType)
        } content: { report, endings in
            SkillsView(library: library, data: report, endings: endings)
        }
    }
}

// A recommendation and a radar spoke can have the same skill but different
// denominators. Keep the filters attached to the selected set of examples.
struct SkillReview: Equatable {
    var group: Skill?
    var missesOnly = false
    var supportedOnly = false
    var endgameType: EndgameType?

    func selection(in data: SkillReport, endings: [EndgameType: SkillSummary])
        -> (summary: SkillSummary, suggested: Bool, rows: [SkillExample])? {
        let suggested = group == nil && data.recommendation != nil
        guard let groupSummary = data.groups.first(where: { $0.id == group }) ?? data.recommendation ??
                data.groups.first(where: { !$0.examples.isEmpty }) else { return nil }
        let summary: SkillSummary
        if !suggested, groupSummary.id == .end, let endgameType, let selected = endings[endgameType] {
            summary = selected
        } else {
            summary = groupSummary
        }
        let rows = summary.examples.filter {
            (!suggested || $0.grade != nil) && (!missesOnly || $0.grade == .miss) &&
                (!supportedOnly || $0.option == nil || $0.engineChoice)
        }
        return (summary, suggested, rows)
    }
}

private struct SkillsView: View {
    let library: Library
    let data: SkillReport
    let endings: [EndgameType: SkillSummary]
    @State private var patterns = false
    @State private var review = SkillReview()
    @State private var selected: GameMoment?
    @State private var limit = 12

    var body: some View {
        let selection = review.selection(in: data, endings: endings)
        let recurring = data.patterns.contains(where: \.recurring)
        ScrollViewReader { proxy in
          ReportScroll {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Skills in your games").font(.displayTitle).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if !data.patterns.isEmpty {
                        Button(recurring ? "Recurring decisions" : "Explore decisions", systemImage: "square.stack.3d.up") { patterns = true }
                            .buttonStyle(DeskButton())
                    }
                }
                Text("\(data.checked) of \(data.total) moves checked  ·  \(data.disputed) disputed")
                    .foregroundStyle(.secondary)
                if data.checked == 0 {
                    if !library.temporary { ExampleResults() }
                    EmptyPane(data.total == 0 ? "No games in this period" : data.emptyMessage,
                        systemImage: "chart.xyaxis.line",
                        description: Text("Choose a wider period or check the Stockfish queue in Games."))
                } else {
                    if let priority = data.recommendation {
                        Button {
                            review = SkillReview()
                            proxy.scrollTo("decisions", anchor: .top)
                        } label: {
                            HStack {
                                Image(systemName: "scope").font(.title2)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Suggested review · \(priority.id.rawValue)").font(.headline)
                                    Text("You missed \(priority.misses) of \(priority.resolved) distinct graded positions in \(priority.distinctGames) games. That’s more often than on your other graded moves in this group. A gap this large is unlikely to occur by chance.")
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                            }.padding(12).background(Desk.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain)
                    } else if !recurring {
                        Text(data.emptyMessage)
                    }
                    DisclosureGroup("Show chart") {
                        Radar(groups: data.groups, focus: selection?.summary.id) { review = SkillReview(group: $0) }
                            .frame(maxWidth: .infinity).frame(height: 288)
                    }
                    VStack(spacing: 3) {
                        HStack {
                            Text("Skill")
                            Spacer()
                            Text("Games").frame(width: 110, alignment: .trailing)
                            Text("Sound / graded").frame(width: 98, alignment: .trailing)
                            Text("Rate").frame(width: 46, alignment: .trailing)
                        }
                        .font(.callout.bold()).foregroundStyle(Desk.muted)
                        .padding(.horizontal, 10).accessibilityHidden(true)
                        ForEach(data.groups) { row in
                            summaryButton(row.id.rawValue, row, selected: row.id == selection?.summary.id) {
                                review = SkillReview(group: row.id)
                                proxy.scrollTo("decisions", anchor: .top)
                            }
                        }
                    }
                    DisclosureGroup("How are skills counted?") {
                        Text("A rate needs 10 graded decisions across 3 games. Skills can overlap. Stockfish checks forks, pins and skewers. Sound alternatives count.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !library.temporary { ExampleResults() }
                    Divider().id("decisions")
                    if let (chosen, suggested, rows) = selection {
                        let showEndings = chosen.id == .end && !suggested && !endings.isEmpty
                        HStack {
                            Text(chosen.id.rawValue).font(.system(size: 19, weight: .semibold)).accessibilityAddTraits(.isHeader)
                            Spacer()
                            if suggested {
                                Button("Show full group") { review = SkillReview(group: chosen.id) }
                            } else if chosen.id == .mate {
                                Toggle("Engine picks", isOn: $review.supportedOnly)
                            }
                            if !showEndings { Toggle("Misses only", isOn: $review.missesOnly) }
                        }
                        let ungraded = chosen.examples.count - chosen.resolved
                        Text(chosen.id.explanation + (suggested
                            ? " Showing the graded positions behind this suggestion, once per board."
                            : (!showEndings && ungraded > 0 ? " \(ungraded) ungraded." : "")))
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if showEndings { endgameChoices }
                        if showEndings || !rows.isEmpty {
                            HStack {
                                let pending = showEndings && !review.missesOnly && ungraded > 0
                                Text(Desk.count(rows.count, "decision") + (pending ? " · \(ungraded) ungraded" : ""))
                                    .font(.headline)
                                Spacer()
                                if showEndings { Toggle("Misses only", isOn: $review.missesOnly) }
                                InsightPracticeButton(library: library, moments: rows.map(\.moment), offerConversion: showEndings)
                            }
                        }
                        if rows.isEmpty { Text("No matching decisions.").foregroundStyle(.secondary) }
                        let visible = rows.prefix(limit)
                        let tactics = visible.compactMap(\.tactic)
                        if !tactics.isEmpty {
                            let started = tactics.filter(\.started).count
                            let converted = tactics.filter(\.converted).count
                            let total = Desk.count(tactics.count, "opportunity", plural: "opportunities")
                            Text("\(total) shown  ·  \(started) started  ·  \(Desk.count(converted, "material gain"))")
                                .font(.headline).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                        }
                        LazyVStack(spacing: 0) {
                            ForEach(visible) { row in
                                HStack {
                                    Button { selected = row.moment } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("vs. \(row.moment.item.opponent)  ·  \(row.moment.item.date)").lineLimit(1)
                                            Text(summary(row, skill: chosen.id)).font(.callout).foregroundStyle(.secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                            if let tactic = row.tactic {
                                                Text("Stockfish example  ·  \(tactic.targets)  ·  \(tactic.line.joined(separator: " "))")
                                                    .font(.callout).foregroundStyle(Desk.muted)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    Text(row.grade?.rawValue.capitalized ?? "Unclear")
                                        .foregroundStyle(row.grade == .miss ? Desk.rose : .primary)
                                    ReviewMenu(library: library, exercise: row.id).fixedSize()
                                }.padding(.vertical, 9)
                                Divider()
                            }
                            if rows.count > limit {
                                Button("Show more · \(rows.count - limit) remaining") { limit += 12 }.padding()
                            }
                        }
                    }
                }
            }.padding(.trailing, 6).frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        .onChange(of: review) { limit = 12 }
        .onChange(of: Set(endings.keys)) {
            if let type = review.endgameType, endings[type] == nil { review.endgameType = nil }
        }
        .workspaceDestination(isPresented: $patterns) { PatternBrowser(library: library, report: data) }
        .workspaceDestination(item: $selected) {
            MomentReview(library: library, moment: $0, title: "Skills", beforeMove: selection?.summary.id == .end)
        }
    }

    private func summaryButton(_ title: String, _ row: SkillSummary, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).fontWeight(.medium)
                if selected { Image(systemName: "checkmark").foregroundStyle(Desk.accent).accessibilityHidden(true) }
                Spacer()
                Text(Desk.count(row.distinctGames, "game")).foregroundStyle(Desk.muted)
                    .frame(width: 110, alignment: .trailing)
                Text("\(row.sound)/\(row.resolved)").foregroundStyle(Desk.muted).frame(width: 98, alignment: .trailing)
                Text(row.rate.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—")
                    .fontWeight(.medium).frame(width: 46, alignment: .trailing)
            }.monospacedDigit().padding(.vertical, 6).padding(.horizontal, 10)
                .background(Desk.accent.opacity(selected ? 0.14 : 0.035), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityLabel("\(title), \(row.sound) sound out of \(row.resolved) graded, \(Desk.count(row.distinctGames, "game"))")
            .accessibilityValue(row.rate.map { $0.formatted(.percent.precision(.fractionLength(0))) }
                ?? "Rate unavailable. Requires 10 graded decisions across 3 games.")
    }

    private var endgameChoices: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Material before your move").font(.headline)
                Spacer()
                Text("Games").frame(width: 110, alignment: .trailing)
                Text("Sound / graded").frame(width: 98, alignment: .trailing)
                Text("Rate").frame(width: 46, alignment: .trailing)
            }.font(.callout).padding(.horizontal, 10).padding(.bottom, 3)
            if let all = data.groups.first(where: { $0.id == .end }) {
                summaryButton("All endgames", all, selected: review.endgameType == nil) { review.endgameType = nil }
            }
            ForEach(EndgameType.allCases, id: \.self) { type in
                if let summary = endings[type] {
                    summaryButton(type.rawValue, summary, selected: review.endgameType == type) {
                        review.endgameType = type
                    }
                }
            }
            Text("Each choice counts once. A game can appear in several types as pieces change. Rates need 10 graded choices across 3 games.")
                .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
    }

    private func summary(_ row: SkillExample, skill: Skill) -> String {
        var text = "Move \(row.moment.ply / 2 + 1)  ·  Played \(row.moment.san)"
        if skill == .end { text += "  ·  \(row.moment.position.endgameType.rawValue) ending" }
        if let tactic = row.tactic {
            guard tactic.started else { return text + "  ·  Different line" }
            text += "  ·  \(skill.rawValue) started"
            if let move = tactic.otherFollowUp { return text + "  ·  Different follow-up (engine suggested \(move))" }
            return text + (tactic.converted ? "  ·  Material gained" : "  ·  Gain unconfirmed")
        }
        if let line = row.matingLine, line.count > 1, let steps = row.moment.position.replay(line) {
            let label = row.grade == .miss ? "Missed mating line" : "Mating line"
            return text + "  ·  " + label + "  " + steps.map(\.san).joined(separator: " ")
        }
        if skill == .mate, !row.moment.san.hasSuffix("#"), let move = row.option {
            return text + (row.grade == .miss ? "  ·  Missed mate " : "  ·  Mate available ") + move
        }
        if let option = row.option {
            text += (row.engineChoice ? "  ·  Stockfish " : "  ·  Pattern example ") + option
        }
        return text
    }
}

private struct Radar: View {
    let groups: [SkillSummary]
    let focus: Skill?
    let select: (Skill) -> Void

    var body: some View {
        GeometryReader { proxy in
            let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
            let radius = max(35, min(center.x - 58, center.y - 32))
            let points = groups.indices.map { i in
                let angle = 2 * Double.pi * Double(i) / Double(groups.count)
                return CGPoint(x: sin(angle), y: -cos(angle))
            }
            ZStack {
                Canvas { context, _ in
                    func point(_ i: Int, _ scale: Double) -> CGPoint {
                        CGPoint(x: center.x + points[i].x * radius * scale, y: center.y + points[i].y * radius * scale)
                    }
                    for ring in 1...4 {
                        var grid = Path()
                        grid.addLines(groups.indices.map { point($0, Double(ring) / 4) })
                        grid.closeSubpath()
                        context.stroke(grid, with: .color(.secondary.opacity(0.32)), lineWidth: 1)
                    }
                    for i in groups.indices {
                        var axis = Path()
                        axis.move(to: center)
                        axis.addLine(to: point(i, 1))
                        context.stroke(axis, with: .color(.secondary.opacity(0.26)), lineWidth: 1)
                        guard let rate = groups[i].rate else { continue }
                        let tip = point(i, rate)
                        let next = (i + 1) % groups.count
                        if let other = groups[next].rate {
                            var sector = Path()
                            sector.addLines([center, tip, point(next, other)])
                            context.fill(sector, with: .color(Desk.rose.opacity(0.17)))
                            var edge = Path()
                            edge.addLines([tip, point(next, other)])
                            context.stroke(edge, with: .color(Desk.rose), lineWidth: 2)
                        }
                        context.fill(Path(ellipseIn: CGRect(x: tip.x - 4, y: tip.y - 4, width: 8, height: 8)),
                                     with: .color(groups[i].id == focus ? Desk.accent : Desk.rose))
                    }
                }
                ForEach(groups.indices, id: \.self) { i in
                    Button(groups[i].id.rawValue) { select(groups[i].id) }
                        .buttonStyle(.plain).font(.caption.weight(.medium))
                        .foregroundStyle(groups[i].id == focus ? Desk.accent : .secondary)
                        .position(x: center.x + points[i].x * (radius + 34), y: center.y + points[i].y * (radius + 20))
                }
            }.accessibilityHidden(true)
        }
    }
}

/// Transfer has its own filter. An exact clock can span several independent
/// comparisons, each anchored to that player's first feedback on that site.
struct TransferPage: View {
    let library: Library
    @Environment(\.closeWorkspace) private var dismiss
    @State private var control: String?
    @State private var detail: MaterialPool?

    var body: some View {
        ReportSnapshot(revision: library.changeNumber, filter: control) {
            [games = library.games, practice = library.practice, analyses = library.analyses, control] in
            let groups = TransferGroup.available(in: games, practice: practice)
            let active = control.flatMap { key in groups.contains { $0.pool.control == key } ? key : nil }
            let visible = TransferGroup.matching(groups, control: active)
            var reports = [MaterialPool: TransferReport]()
            for group in visible where group.registered {
                if Task.isCancelled { break }
                // Keep all games in the history so changing clocks cannot make a repeat new.
                reports[group.pool] = TransferReport(games: games, analyses: analyses, practice: practice, pool: group.pool)
            }
            return (groups, visible, reports)
        } content: { data in
            results(groups: data.0, visible: data.1, reports: data.2)
        }
    }

    private func results(groups: [TransferGroup], visible: [TransferGroup], reports: [MaterialPool: TransferReport]) -> some View {
        let clocks = Dictionary(groups.map { ($0.pool.control, $0.clock) }, uniquingKeysWith: { first, _ in first })
        let selected = detail.flatMap { visible.count > 1 && reports[$0] != nil ? $0 : nil }
        let filter = Binding<String?>(get: { control.flatMap { clocks[$0] != nil ? $0 : nil } }, set: { control = $0 })
        let single = selected ?? (visible.count == 1 ? visible.first?.pool : nil)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                if selected != nil {
                    WorkspaceBackButton("Transfer") { detail = nil }
                } else {
                    WorkspaceBackButton("Reports") { dismiss() }
                }
                Text("Transfer · Experimental").font(.headline)
                Spacer()
                if let single { Text(single.label).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                if selected == nil {
                    Picker("Time control", selection: filter) {
                        Text("All time controls").tag(String?.none)
                        ForEach(clocks.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { key in
                            Text(clocks[key] ?? key).tag(Optional(key))
                        }
                    }.labelsHidden().fixedSize().disabled(clocks.isEmpty)
                }
            }
            Text("Defense in later games").font(.displayTitle)
            Text("Only moves analyzed with the current attack detector count.")
                .font(.callout).foregroundStyle(.secondary)
            if let single, let report = reports[single] {
                TransferView(library: library, report: report).id(single)
            } else if reports.isEmpty {
                EmptyPane("Start with one defense", systemImage: "shield.lefthalf.filled",
                    description: Text("Practice a defense from a synced rated rapid or blitz game.\nYour first graded feedback sets a 90-day baseline.")) {
                    if !visible.isEmpty {
                        let count = Desk.count(visible.reduce(0) { $0 + $1.games }, "eligible game")
                        if visible.count == 1 {
                            Text(count).foregroundStyle(Desk.muted)
                        } else {
                            Menu {
                                ForEach(visible) { group in
                                    Text("\(group.pool.label) · \(Desk.count(group.games, "game"))")
                                }
                            } label: {
                                HStack {
                                    Text(count)
                                    Image(systemName: "chevron.down").accessibilityHidden(true)
                                }
                            }.fixedSize()
                            .accessibilityLabel(Text(count))
                            .accessibilityHint("Shows game counts by account and time control.")
                        }
                    }
                }
            } else {
                comparisons(visible, reports: reports)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: groups.map(\.pool), initial: true) {
            if let control, clocks[control] == nil { self.control = nil }
        }
        .onChange(of: selected) { if selected == nil { detail = nil } }
    }

    private func comparisons(_ groups: [TransferGroup], reports: [MaterialPool: TransferReport]) -> some View {
        VStack(alignment: .leading) {
            Text("Each group uses its own 90 days before and after feedback. Open a group to review the moves.")
                .foregroundStyle(Desk.muted)
            List(groups) { group in
                if let report = reports[group.pool] {
                    Button { detail = group.pool } label: {
                        HStack {
                            Text(group.pool.label).fontWeight(.medium)
                            Spacer()
                            if report.invalidated {
                                Text("Comparison unavailable")
                            } else {
                                Text("\(Desk.count(report.before.items.count, "game")) before · \(report.later.items.count) after")
                                    .monospacedDigit()
                            }
                            Image(systemName: "chevron.right").foregroundStyle(Desk.muted)
                        }.padding(.vertical, 8).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                } else {
                    HStack {
                        Text(group.pool.label)
                        Spacer()
                        Text("Awaiting first defense")
                    }.foregroundStyle(Desk.muted).padding(.vertical, 8)
                }
            }.listStyle(.inset)
        }
    }
}

private struct TransferView: View {
    let library: Library
    let report: TransferReport
    @State private var later = true
    @State private var repeats = false
    @State private var selected: MaterialRow?
    @State private var game: LibraryGame?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let date = report.feedback, !report.invalidated {
                Text("First feedback · \(date.formatted())  ·  \(report.trained) graded practice attempts  ·  \(report.coverageAtStart) games analyzed at registration")
                    .foregroundStyle(.secondary)
                Text(report.includesLabViews
                     ? "Recorded Endgame Lab views count as prior exposure. Earlier views may be missing."
                     : "This earlier comparison omits Endgame Lab previews when checking for repeats.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    card("Previous 90 days", report.before, false)
                    card("Following 90 days", report.later, true)
                }
                if let range = report.interval {
                    Text("Unadjusted difference · 95% interval \(range.lower, specifier: "%.1f") to \(range.upper, specifier: "%.1f") points. Resampled by game. Difficulty and opponent mix may differ.")
                } else if report.later.complete == 0 {
                    Text(report.later.items.isEmpty ? "No eligible later games yet." : "Analysis pending.")
                } else if report.later.rows.isEmpty {
                    Text("No qualifying situations yet.")
                }
                Text(report.before.enough && report.later.enough ?
                     "These counts cannot establish improvement. Detection and game difficulty remain uncertain." :
                     "Too little evidence for a comparison. Each period needs 30 resolved attacks in 20 games, 90% coverage and at most 10% unresolved.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                let period = later ? report.later : report.before
                HStack {
                    SegmentedChoice(title: "Positions", selection: $repeats,
                                    options: [
                                        ("New (\(period.rows.count))", false),
                                        ("Repeats (\(period.repeats.count))", true)
                                    ])
                        .frame(width: 235)
                    Spacer()
                    Menu("Games (\(period.items.count))") {
                        ForEach(period.items) { item in
                            Button("\(item.date) · vs. \(item.opponent)") { game = item }
                        }
                    }.fixedSize().disabled(period.items.isEmpty)
                }
                let rows = repeats ? period.repeats : period.rows
                if rows.isEmpty {
                    EmptyPane(period.items.isEmpty ? "Waiting for games" : "No matching attacks",
                        systemImage: "shield", description: Text("Only synced rated rapid and blitz games with known timing qualify."))
                } else {
                    List(rows) { row in
                        Button { selected = row } label: {
                            HStack {
                                Text(row.item.date)
                                Text(row.title)
                                Spacer()
                                Text(row.review.outcome.title)
                                Image(systemName: "chevron.right")
                            }.padding(.vertical, 5).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }.listStyle(.inset)
                }
                Text("\(report.excludedGames) games outside the comparison · \(period.excluded) unconfirmed or disputed attacks in this period")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                EmptyPane("Comparison unavailable", systemImage: "shield.lefthalf.filled",
                    description: Text("The original evidence has changed or been disputed."))
            }
        }
        .workspaceDestination(item: $selected) { row in MaterialDetail(library: library, item: row.item, ply: row.ply) }
        .workspaceDestination(item: $game) { item in
            GameReview(item: item, library: library, backTitle: "Transfer") { game = nil }
        }
    }

    private func card(_ title: String, _ period: TransferPeriod, _ isLater: Bool) -> some View {
        Button { later = isLater } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text("\(period.saves) / \(period.resolved) protected").font(.title2.bold().monospacedDigit())
                Text("\(period.distinct) games with decisions · \(period.uncertain) unresolved")
                if let range = period.sensitivity, period.uncertain > 0 {
                    Text("Including unknowns · \(range.lowerBound * 100, specifier: "%.0f")–\(range.upperBound * 100, specifier: "%.0f")% possible")
                }
                Text("\(period.complete) / \(period.items.count) games analyzed").foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(13)
                .background(Desk.cyan.opacity(later == isLater ? 0.16 : 0.05), in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(Desk.cyan.opacity(later == isLater ? 0.8 : 0.1)) }
        }.buttonStyle(.plain).accessibilityAddTraits(later == isLater ? .isSelected : [])
    }
}
