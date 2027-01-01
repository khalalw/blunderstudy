import SwiftUI
import TrainerCore

struct TacticalInsightsView: View {
    let library: Library
    let filter: InsightsView.PositionFilter

    var body: some View {
        ReportSnapshot(revision: library.changeNumber, filter: filter, loading: "Checking replies…", insights: library) {
            [games = library.games, analyses = library.analyses, practice = library.practice, filter] in
            let scope = filter.scope
            return await TacticalInsights(items: games, analyses: analyses, practice: practice, pool: scope.pool,
                                          days: scope.days == 0 ? nil : scope.days, side: filter.side,
                                          phase: filter.phase, clock: filter.clock)
        } content: { report in
            if report.games == 0 {
                EmptyPane("No matching games", systemImage: "magnifyingglass",
                          description: Text("Try a different color, game group or period."))
            } else if report.yourReplies.examples.isEmpty && report.theirReplies.examples.isEmpty {
                EmptyPane("No confirmed mistakes", systemImage: "chart.bar",
                          description: Text(report.reviewedBothSides == 0 ?
                            "Check both sides with Build report or Complete report in Games." :
                            "Try a different game phase or time range."))
            } else {
                TacticalBreakdown(library: library, report: report).id(filter)
            }
        }
    }
}

private struct TacticalBreakdown: View {
    let library: Library
    let report: TacticalInsights
    @State private var showYours: Bool?
    @State private var selected: GameMoment?
    @State private var missedOnly = false

    private var yours: Bool {
        if report.theirReplies.examples.isEmpty { return true }
        if report.yourReplies.examples.isEmpty { return false }
        return showYours ?? true
    }

    private var current: TacticalInsights.Summary { yours ? report.yourReplies : report.theirReplies }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("How often did each side take the chance after a mistake? Phase and time left refer to your turn.")
                    .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                comparison
                let visible = missedOnly ? current.examples.filter { $0.effect == .missed } : current.examples
                HStack {
                    Text(yours ? "After their mistakes" : "After your mistakes")
                        .font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    InsightPracticeButton(library: library, moments: visible.compactMap { $0.practiceMoment })
                    Toggle("Unpunished only", isOn: $missedOnly).toggleStyle(.checkbox)
                }
                Text("\(current.full) fully punished · \(current.partial) partly punished · \(current.missed) unpunished")
                    .font(.headline)
                if current.noChance + current.unknown + current.absent + current.forced > 0 {
                    Text("Excluded from rates · No real chance (\(current.noChance)) · \(current.unknown) unclear · \(current.forced) forced · \(current.absent) without a reply")
                        .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                }
                if missedOnly && current.missed == 0 {
                    Text("No unpunished mistakes in this group.").foregroundStyle(Desk.muted)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { example in
                            game(example)
                            Divider()
                        }
                    }
                }
            }.padding(.trailing, 6)
        }
        .workspaceDestination(item: $selected) { MomentReview(library: library, moment: $0, title: "Insights") }
    }

    private var comparison: some View {
        let theirs = report.theirReplies
        let escaped = theirs.missedRate.map { " (\(percent($0)))" } ?? ""
        let cost = report.yourReplies.averageLoss.map {
            $0.formatted(.number.precision(.fractionLength(1))) + " percentage points of win chance per reply"
        } ?? "Too few measured replies or too many unclear replies"
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                Text("After a mistake").frame(width: 130, alignment: .leading)
                Text("Fully punished").frame(width: 112, alignment: .trailing)
                Text("Rate").frame(maxWidth: .infinity, alignment: .leading)
            }.font(.callout.weight(.medium)).foregroundStyle(Desk.muted).padding(.horizontal, 12)
            row("Your replies", report.yourReplies, us: true)
            row("Their replies", theirs, us: false)
            Divider().padding(.vertical, 4)
            Text(theirs.resolved == 0 ? "No graded replies to your mistakes" :
                "You escaped \(theirs.missed) of \(Desk.count(theirs.resolved, "mistake"))\(escaped)").font(.headline)
            Text("Your opportunity cost · \(cost) (\(report.yourReplies.measured) measured)")
                .fixedSize(horizontal: false, vertical: true)
            Text("\(report.reviewedBothSides) of \(Desk.count(report.games, "game")) with analysis for both sides. Rates and averages need 10 replies across 3 games and at most 20% unclear.")
                .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
        }.monospacedDigit().deskPanel(12)
    }

    private func percent(_ rate: Double) -> String {
        rate.formatted(.percent.precision(.fractionLength(1)))
    }

    private func row(_ label: String, _ summary: TacticalInsights.Summary, us: Bool) -> some View {
        let active = yours == us
        let rate = summary.fullRate.map(percent)
        return Button {
            showYours = us
            missedOnly = false
        } label: {
            HStack(spacing: 12) {
                Text(label).fontWeight(.medium).frame(width: 130, alignment: .leading)
                Text("\(summary.full) of \(summary.resolved)").frame(width: 112, alignment: .trailing)
                GeometryReader { space in
                    if let fraction = summary.fullRate {
                        Capsule().fill(Desk.rule)
                        Capsule().fill(Desk.mint).frame(width: space.size.width * fraction)
                    }
                }.frame(height: 7)
                Text(rate ?? "—").fontWeight(.semibold).frame(width: 60, alignment: .trailing)
                Image(systemName: active ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(Desk.muted).frame(width: 12)
            }
            .padding(.horizontal, 12).frame(minHeight: 40)
            .modifier(DeskSelection(selected: active))
        }
        .buttonStyle(.plain).disabled(summary.examples.isEmpty)
        .accessibilityLabel("\(label), fully punished \(summary.full) of \(summary.resolved), \(rate ?? "insufficient data for a rate")")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func game(_ example: TacticalInsights.Example) -> some View {
        let item = example.mistake.item
        let time = example.time.map(ClockReading.timeLeft) ?? "No clock"
        let moves = move(example.mistake) + (example.reply.map { "  →  " + move($0) } ?? "")
        let loss = example.loss.map { $0.formatted(.number.precision(.fractionLength(1))) + " pp lost" }
        return Button {
            selected = example.mistake
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(moves).fontWeight(.medium)
                    Text("\(item.opponent) · \(item.date) · \(example.phase.rawValue) · \(time)")
                        .font(.callout).foregroundStyle(Desk.muted)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(example.outcome.label).fontWeight(.medium)
                    if let loss { Text(loss).font(.callout).foregroundStyle(Desk.muted) }
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Desk.muted)
            }.padding(.vertical, 8).padding(.horizontal, 6).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityLabel("Review \(moves) as \(item.side.rawValue) against \(item.opponent), \(item.date), \(example.phase.rawValue), \(time), \(example.outcome.label), \(loss ?? "")")
    }

    private func move(_ moment: GameMoment) -> String {
        "\(moment.position.fullmoveNumber)\(moment.position.turn == .white ? "." : "…") \(moment.san)"
    }
}
