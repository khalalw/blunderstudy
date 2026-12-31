import SwiftUI
import TrainerCore

struct ConversionInsightsView: View {
    let library: Library
    let scope: ReportScope
    let side: BoardPerspective?
    let phase: Skill?
    let clock: ConversionInsights.Clock?

    private struct Filter: Hashable {
        let scope: ReportScope
        let side: BoardPerspective?
        let phase: Skill?
        let clock: ConversionInsights.Clock?
        let tables: Int
    }

    var body: some View {
        let filter = Filter(scope: scope, side: side, phase: phase, clock: clock,
                            tables: EndgameTables.shared.installationGeneration)
        ReportSnapshot(revision: library.changeNumber, filter: filter, loading: "Checking positions…") {
            [games = library.games, analyses = library.analyses, practice = library.practice] in
            let scope = filter.scope
            return await ConversionInsights(items: games, analyses: analyses, practice: practice, pool: scope.pool,
                                            days: scope.days == 0 ? nil : scope.days, side: filter.side,
                                            phase: filter.phase, clock: filter.clock)
        } content: { report in
            if report.games == 0 {
                EmptyPane("No matching games", systemImage: "magnifyingglass",
                          description: Text("Try a different color, game group or period."))
            } else if report.evaluated == 0 {
                EmptyPane("No confirmed positions", systemImage: "chart.bar",
                          description: Text("Check analysis in Games. Both engine searches must agree on the position, or a local endgame table must verify it."))
            } else {
                ConversionBreakdown(library: library, report: report).id(filter)
            }
        }
    }
}

private extension ConversionInsights.Question {
    var title: String {
        switch self {
        case .conversion: "Won from a winning position"
        case .resilience: "Drew or won from a losing position"
        case .recovery: "Regained a winning position"
        }
    }

    var heading: String {
        switch self {
        case .conversion: "First winning positions"
        case .resilience: "First losing positions"
        case .recovery: "First lost advantages"
        }
    }

    var explanation: String {
        switch self {
        case .conversion: "Open your first confirmed winning position. The result shows how the game ended."
        case .resilience: "Open your first confirmed losing position. A draw or a win counts as a save."
        case .recovery: "After your move left you equal or worse, did you reach another winning position on a later turn? A gap in analysis can leave this unknown."
        }
    }
}

private struct ConversionBreakdown: View {
    let library: Library
    let report: ConversionInsights
    @State private var selection: ConversionInsights.Question?
    @State private var selected: GameMoment?

    private var current: ConversionInsights.Row? {
        report.rows.first { $0.id == selection && !$0.examples.isEmpty } ??
            report.rows.first { !$0.examples.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Each row counts a game once. Phase and time left refer to the first confirmed position on your turn.")
                    .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 3) {
                    HStack(spacing: 12) {
                        Text("Outcome").frame(width: 242, alignment: .leading)
                        Text("Games").frame(width: 92, alignment: .trailing)
                        Text("Rate").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.callout.weight(.medium)).foregroundStyle(Desk.muted).padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    ForEach(report.rows) { row in
                        summary(row)
                    }
                    Divider().padding(.vertical, 5)
                    Text("\(report.evaluated) of \(Desk.count(report.games, "game")) with at least one evaluated position")
                        .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                    Text("Rates need 10 games with a known outcome. Unknown recoveries are excluded.")
                        .font(.callout).foregroundStyle(Desk.muted).frame(maxWidth: .infinity, alignment: .leading)
                }.monospacedDigit().deskPanel(12)
                if let current {
                    Text(current.id.heading).font(.system(size: 18, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(current.id.explanation).foregroundStyle(Desk.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    LazyVStack(spacing: 0) {
                        ForEach(current.examples) { example in
                            game(example, question: current.id)
                            Divider()
                        }
                    }
                } else {
                    Text("No qualifying positions. Try a different phase, time range or game group.")
                        .foregroundStyle(Desk.muted)
                }
            }.padding(.trailing, 6)
        }
        .workspaceDestination(item: $selected) { MomentReview(library: library, moment: $0, title: "Insights", beforeMove: true) }
    }

    private func summary(_ row: ConversionInsights.Row) -> some View {
        let active = current?.id == row.id
        let percent = row.rate?.formatted(.percent.precision(.fractionLength(1)))
        let unknown = row.unknown == 0 ? "" : ", \(row.unknown) unknown"
        return Button {
            selection = row.id
        } label: {
            HStack(spacing: 12) {
                Text(row.id.title).fontWeight(.medium).frame(width: 242, alignment: .leading)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(row.successes) of \(row.resolved)")
                    if row.unknown > 0 {
                        Text("\(row.unknown) unknown").font(.caption).foregroundStyle(Desk.muted)
                    }
                }.frame(width: 92, alignment: .trailing)
                GeometryReader { space in
                    if let rate = row.rate {
                        Capsule().fill(Desk.rule)
                        Capsule().fill(Desk.mint).frame(width: space.size.width * rate)
                    }
                }.frame(height: 7)
                Text(percent ?? "—").fontWeight(.semibold).frame(width: 60, alignment: .trailing)
                Image(systemName: active ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(Desk.muted).frame(width: 12)
            }
            .padding(.horizontal, 12).frame(minHeight: 40)
            .modifier(DeskSelection(selected: active))
        }
        .buttonStyle(.plain).disabled(row.examples.isEmpty)
        .accessibilityLabel("\(row.id.title), \(row.successes) of \(row.resolved) games\(unknown), \(percent ?? "insufficient data for a rate")")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func game(_ example: ConversionInsights.Example, question: ConversionInsights.Question) -> some View {
        let moment = example.moment
        let item = moment.item
        let time = example.time.map(ClockReading.timeLeft) ?? "No clock"
        let side = item.side.rawValue.capitalized
        let result = example.result.rawValue
        let recovery = question == .recovery
        return HStack(spacing: 10) {
            Button {
                selected = moment
            } label: {
                HStack(spacing: 12) {
                    Text(move(moment)).fontWeight(.medium).frame(width: 96, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("vs. \(item.opponent)").lineLimit(1)
                        Text("\(side) · \(item.date)").font(.caption).foregroundStyle(Desk.muted).lineLimit(1)
                    }
                    Spacer()
                    Text(example.phase.rawValue).foregroundStyle(Desk.muted)
                    Text(time).monospacedDigit().frame(width: 82, alignment: .trailing)
                    Text(result).fontWeight(.medium).frame(width: 42, alignment: .trailing)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Desk.muted)
                }.padding(.vertical, 8).padding(.horizontal, 6).contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityLabel("Review before \(move(moment)) as \(side) against \(item.opponent), \(item.date), \(example.phase.rawValue), \(time), \(result)")
            if recovery {
                Group {
                    if let regained = example.regained {
                        Button("Regained · \(move(regained))") { selected = regained }
                            .buttonStyle(.link)
                            .accessibilityLabel("Review regained advantage before \(move(regained)) against \(item.opponent)")
                    } else {
                        Text(example.success == nil ? "Unknown" : "Not regained").foregroundStyle(Desk.muted)
                    }
                }.frame(width: 150, alignment: .trailing)
            }
        }
    }

    private func move(_ moment: GameMoment) -> String {
        "\(moment.position.fullmoveNumber)\(moment.item.side == .white ? "." : "…") \(moment.san)"
    }
}
