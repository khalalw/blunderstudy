import SwiftUI
import TrainerCore

struct GameFlowInsightsView: View {
    let library: Library
    let scope: ReportScope
    let side: BoardPerspective?

    private struct Filter: Hashable {
        let scope: ReportScope
        let side: BoardPerspective?
    }

    var body: some View {
        let filter = Filter(scope: scope, side: side)
        ReportSnapshot(revision: library.changeNumber, filter: filter, loading: "Following game phases…") {
            [games = library.games, analyses = library.analyses, practice = library.practice] in
            let scope = filter.scope
            return await GameFlowInsights(items: games, analyses: analyses, practice: practice, pool: scope.pool,
                                          days: scope.days == 0 ? nil : scope.days, side: filter.side)
        } content: { report in
            if report.rows.isEmpty {
                EmptyPane("No matching games", systemImage: "magnifyingglass",
                          description: Text("Try another color or period with completed games from the standard start."))
            } else {
                FlowBreakdown(library: library, rows: report.rows).id(filter)
            }
        }
    }
}

private struct FlowBreakdown: View {
    let library: Library
    let rows: [GameFlowInsights.Row]
    @State private var selection: String?
    @State private var request = 0
    @State private var selected: GameMoment?
    @State private var section = Section.games

    private enum Section { case games, slips, decisions }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Game flow").font(.displayTitle).accessibilityAddTraits(.isHeader)
                    Text("How often did you win after leaving the opening with an edge? Each game uses its own phase boundaries.")
                        .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                    if let row = rows.first(where: { $0.id == selection }) ?? rows.first {
                        overview(row)
                        details(row)
                    }
                }.padding(.trailing, 6)
            }.onChange(of: request) { proxy.scrollTo("flow-details", anchor: .top) }
        }
        .workspaceDestination(item: $selected) { MomentReview(library: library, moment: $0, title: "Insights") }
    }

    private func overview(_ current: GameFlowInsights.Row) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 8) {
                Text("Opening").frame(maxWidth: .infinity, alignment: .leading)
                Text("Games").frame(width: 50, alignment: .trailing)
                Text("Left better").frame(width: 86, alignment: .trailing)
                Text("Won from better").frame(width: 115, alignment: .trailing)
                Text("Middle misses").frame(width: 105, alignment: .trailing)
                Spacer().frame(width: 12)
            }.font(.callout.weight(.medium)).foregroundStyle(Desk.muted).padding(.horizontal, 12).padding(.vertical, 5)
            ForEach(rows) { row in
                let opening = row.opening
                let active = current.id == row.id
                Button {
                    selection = row.id
                    request += 1
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(opening.name).fontWeight(opening.isAll ? .bold : .medium).fixedSize(horizontal: false, vertical: true)
                            Text("As \(opening.side.rawValue.capitalized)").font(.caption).foregroundStyle(Desk.muted)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(opening.games)").frame(width: 50, alignment: .trailing)
                        metric(opening.betterRate, opening.better, opening.evaluated).frame(width: 86, alignment: .trailing)
                        metric(row.winRate, row.winsFromBetter, opening.better).frame(width: 115, alignment: .trailing)
                        metric(row.missRate, row.misses, row.graded).frame(width: 105, alignment: .trailing)
                        Image(systemName: active ? "chevron.down" : "chevron.right")
                            .font(.caption).foregroundStyle(Desk.muted).frame(width: 12)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .modifier(DeskSelection(selected: active))
                }.buttonStyle(.plain)
                .accessibilityLabel("\(opening.name) as \(opening.side.rawValue), \(opening.games) games, left better in \(opening.better) of \(opening.evaluated), won \(row.winsFromBetter) of those, missed \(row.misses) of \(row.graded) middlegame decisions")
                .accessibilityAddTraits(active ? .isSelected : [])
            }
            Divider().padding(.vertical, 4)
            Text("Game rates need 10 qualifying games. Middlegame miss rates need 10 graded choices across 3 games.")
                .font(.callout).foregroundStyle(Desk.muted).frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }.monospacedDigit().deskPanel(12)
    }

    private func metric(_ value: Double?, _ count: Int, _ total: Int) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let value { Text(value.formatted(.percent.precision(.fractionLength(1)))).fontWeight(.semibold) }
            Text("\(count) of \(total)").font(value == nil ? .body : .caption).foregroundStyle(Desk.muted)
        }
    }

    @ViewBuilder private func details(_ row: GameFlowInsights.Row) -> some View {
        let opening = row.opening
        Text("\(opening.name) · \(opening.side.rawValue.capitalized)").font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader).id("flow-details")
        VStack(alignment: .leading, spacing: 5) {
            Text("After opening   \(opening.better) better · \(opening.equal) equal · \(opening.worse) worse · \(opening.games - opening.evaluated - opening.short) unconfirmed · \(opening.short) ended early")
            Text("Into endgame   \(row.endBetter) better · \(row.endEqual) equal · \(row.endWorse) worse · \(row.endgames - row.endEvaluated) unconfirmed · \(opening.games - row.endgames) never reached it")
        }.foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
        HStack {
            SegmentedChoice(title: "Inspect", selection: $section,
                            options: [("Games", .games), ("Lost edges", .slips), ("Middlegame choices", .decisions)]).fixedSize()
            Spacer()
            if section == .slips {
                InsightPracticeButton(library: library, moments: row.examples.compactMap { $0.slip?.moment })
            } else if section == .decisions {
                InsightPracticeButton(library: library, moments: row.examples.flatMap { $0.decisions.map(\.moment) })
            }
        }
        switch section {
        case .games:
            Text("Select a move to review the position after that phase transition.").font(.callout).foregroundStyle(Desk.muted)
            LazyVStack(spacing: 0) {
                ForEach(row.examples) { example in
                    HStack {
                        let item = example.opening.item
                        Text("\(item.opponent) · \(item.date)").lineLimit(1)
                        Spacer()
                        transition("Opening", example.opening.review, example.opening.balance,
                                   endedEarly: example.opening.endedEarly)
                        transition("Endgame", example.endgame, example.endBalance)
                        Text(example.opening.result.rawValue).frame(width: 42, alignment: .trailing)
                    }.padding(.vertical, 8)
                    Divider()
                }
            }
        case .slips:
            let slips = row.examples.compactMap(\.slip)
            Text(slips.isEmpty ? "No confirmed middlegame edge losses." :
                 "First observed move per game that took you from better to equal or worse in the middlegame. Clock readings are from before the move.")
                .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            LazyVStack(spacing: 0) {
                ForEach(slips) { slip in
                    decision(slip.moment, slip.time, "Better → \(slip.after.rawValue)")
                }
            }
        case .decisions:
            Text("\(row.graded) of \(row.choices) middlegame choices graded · \(row.misses) misses").foregroundStyle(Desk.muted)
            LazyVStack(spacing: 0) {
                ForEach(row.examples) { game in
                    ForEach(game.decisions) { choice in
                        decision(choice.moment, choice.time, choice.missed ? "Miss" : "Sound")
                    }
                }
            }
        }
    }

    private func transition(_ title: String, _ moment: GameMoment?, _ balance: OpeningInsights.Balance?,
                            endedEarly: Bool = false) -> some View {
        let label = endedEarly ? "Ended early" : balance?.rawValue ?? "Unconfirmed"
        return Group {
            if let moment {
                Button { selected = moment } label: {
                    VStack(alignment: .trailing) {
                        Text("\(title) · \(label)")
                        Text(moment.insightMove).font(.caption).foregroundStyle(Desk.muted)
                    }
                }.buttonStyle(.link)
                .accessibilityLabel("Review \(title) after \(moment.insightMove) against \(moment.item.opponent), \(label)")
            } else {
                Text("No \(title.lowercased())").foregroundStyle(Desk.muted)
            }
        }.frame(width: 168, alignment: .trailing)
    }

    @ViewBuilder private func decision(_ moment: GameMoment, _ time: Int?, _ label: String) -> some View {
        Button { selected = moment } label: {
            HStack {
                Text(moment.insightMove).fontWeight(.medium).frame(width: 96, alignment: .leading)
                Text("\(moment.item.opponent) · \(moment.item.date)").lineLimit(1)
                Spacer()
                Text(time.map(ClockReading.timeLeft) ?? "No clock").foregroundStyle(Desk.muted)
                Text(label).fontWeight(.medium)
                Image(systemName: "chevron.right").font(.caption)
            }.padding(.vertical, 9).contentShape(Rectangle())
        }.buttonStyle(.plain)
        Divider()
    }
}
