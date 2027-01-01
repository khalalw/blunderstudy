import SwiftUI
import TrainerCore

extension OpeningInsights.Row {
    var summaryLabel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).fontWeight(isAll ? .bold : .medium).fixedSize(horizontal: false, vertical: true)
            Text(isAll ? "Across openings" : "As \(side.rawValue.capitalized)")
                .font(.caption).foregroundStyle(Desk.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    var detailTitle: String { isAll ? name : "\(name) · \(side.rawValue.capitalized)" }
    var spokenName: String { isAll ? "\(name) across openings" : "\(name) as \(side.rawValue.capitalized)" }
}

struct OpeningInsightsView: View {
    let library: Library
    let scope: ReportScope
    let side: BoardPerspective?

    private struct Filter: Hashable {
        let scope: ReportScope
        let side: BoardPerspective?
    }

    var body: some View {
        let filter = Filter(scope: scope, side: side)
        ReportSnapshot(revision: library.changeNumber, filter: filter, loading: "Comparing openings…", insights: library) {
            [games = library.games, analyses = library.analyses, practice = library.practice] in
            let scope = filter.scope
            return await OpeningInsights(items: games, analyses: analyses, practice: practice, pool: scope.pool,
                                         days: scope.days == 0 ? nil : scope.days, side: filter.side)
        } content: { report in
            if report.rows.isEmpty {
                EmptyPane("No matching openings", systemImage: "magnifyingglass",
                          description: Text("Choose a group with completed games from the starting position, or try another color or period."))
            } else {
                OpeningBreakdown(library: library, scope: scope, rows: report.rows).id(filter)
            }
        }
    }
}

private struct OpeningBreakdown: View {
    let library: Library
    let scope: ReportScope
    let rows: [OpeningInsights.Row]
    @State private var selection: String?
    @State private var detailRequest = 0
    @State private var exploring: OpeningInsights.Row?
    @State private var selected: GameMoment?
    @State private var beforeMove = false
    @State private var repertoire: OpeningInsights.Row?

    var body: some View {
        ScrollViewReader { proxy in
            breakdown
                .onChange(of: detailRequest) { proxy.scrollTo("opening-details", anchor: .top) }
        }
        .workspaceDestination(item: $repertoire) { row in
            InsightRepertoire(library: library, scope: scope, side: row.side)
        }
        .workspaceDestination(item: $exploring) { row in
            VStack(alignment: .leading, spacing: 12) {
                WorkspaceBackButton("Insights") { exploring = nil }
                OpeningsView(library: library, scope: scope, side: row.side, path: row.path)
            }.padding(20)
        }
        .workspaceDestination(item: $selected) { MomentReview(library: library, moment: $0, title: "Insights", beforeMove: beforeMove) }
    }

    private var breakdown: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Better means you had the edge when the opening ended. Worse means your opponent did. Misses include mistakes on the last opening move.")
                    .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                if let current = rows.first(where: { $0.id == selection }) ?? rows.first {
                    VStack(spacing: 3) {
                        HStack(spacing: 8) {
                            Text("Opening").frame(maxWidth: .infinity, alignment: .leading)
                            Text("Games").frame(width: 55, alignment: .trailing)
                            Text("Score").frame(width: 75, alignment: .trailing)
                            Text("Better").frame(width: 90, alignment: .trailing)
                            Text("Worse").frame(width: 90, alignment: .trailing)
                            Text("Misses").frame(width: 95, alignment: .trailing)
                            Spacer().frame(width: 12)
                        }
                        .font(.callout.weight(.medium)).foregroundStyle(Desk.muted)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        ForEach(rows) { row in
                            summary(row, active: row.id == current.id)
                        }
                        Divider().padding(.vertical, 4)
                        Text("Draws score half a point. Game percentages need 10 results or evaluations. Miss rates need 10 graded choices across 3 games.")
                            .font(.callout).foregroundStyle(Desk.muted)
                            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    }.monospacedDigit().deskPanel(12)
                    details(current)
                }
            }.padding(.trailing, 6)
        }
    }

    private func summary(_ row: OpeningInsights.Row, active: Bool) -> some View {
        let points = (Double(row.wins) + Double(row.draws) / 2).formatted(.number.precision(.fractionLength(0...1)))
        let score = rate(row.score) ?? (row.wins * 2 + row.draws == 2 ? "1 pt" : "\(points) pts")
        let better = "\(row.better) of \(row.evaluated)"
        let worse = "\(row.worse) of \(row.evaluated)"
        let miss = "\(row.misses) of \(row.graded)"
        let balance = "\(row.better) better\(spokenRate(row.betterRate)), \(row.equal) equal, \(row.worse) worse\(spokenRate(row.worseRate))"
        return Button {
            selection = row.id
            // Reopening the selected row should also bring its details back into view.
            detailRequest += 1
        } label: {
            HStack(spacing: 8) {
                row.summaryLabel
                Text("\(row.games)").frame(width: 55, alignment: .trailing)
                Text(score).fontWeight(.semibold).frame(width: 75, alignment: .trailing)
                metric(row.betterRate, counts: better).frame(width: 90, alignment: .trailing)
                metric(row.worseRate, counts: worse).frame(width: 90, alignment: .trailing)
                metric(row.missRate, counts: miss).frame(width: 95, alignment: .trailing)
                Image(systemName: active ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(Desk.muted).frame(width: 12)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .modifier(DeskSelection(selected: active))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(row.spokenName), \(Desk.count(row.games, "game")), score \(score), \(row.evaluated) evaluated after the opening, \(balance), missed \(miss) graded opening choices\(spokenRate(row.missRate))")
        .accessibilityHint("Show results and games for this row")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func rate(_ value: Double?) -> String? {
        value?.formatted(.percent.precision(.fractionLength(1)))
    }

    private func spokenRate(_ value: Double?) -> String {
        rate(value).map { ", " + $0 } ?? ""
    }

    private func metric(_ value: Double?, counts: String) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let percent = rate(value) {
                Text(percent).fontWeight(.semibold)
                Text(counts).font(.caption).foregroundStyle(Desk.muted)
            } else {
                Text(counts)
            }
        }
    }

    @ViewBuilder private func details(_ row: OpeningInsights.Row) -> some View {
        let color = row.side.rawValue.capitalized
        HStack {
            Text(row.detailTitle).font(.system(size: 18, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            InsightPracticeButton(library: library, moments: row.decisions)
            Button("Repertoire") { repertoire = row }
                .buttonStyle(DeskButton())
                .help("Review gaps as \(color) in this game group and period.")
            if !row.isAll {
                Button("Explore line", systemImage: "arrow.triangle.branch") { exploring = row }
                    .buttonStyle(DeskButton())
                    .accessibilityLabel("Explore \(row.name) as \(color) in your openings")
                    .help("Open a matching game’s line in your opening explorer.")
            }
        }
        .id("opening-details")
        VStack(alignment: .leading, spacing: 4) {
            Text("\(Desk.count(row.wins, "win")) · \(Desk.count(row.draws, "draw")) · \(Desk.count(row.games - row.wins - row.draws, "loss", plural: "losses"))")
                .font(.headline)
            Text("\(row.better) better · \(row.equal) equal · \(row.worse) worse after the opening")
            Text("\(row.short) ended in the opening · \(row.games - row.short - row.evaluated) without a confirmed evaluation · \(row.graded) of \(row.choices) opening choices graded")
                .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
        }
        if !row.recurring.isEmpty {
            Text("Recurring misses across all openings").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(row.recurring) { miss in
                let moment = miss.example
                Button("Review before \(moveLabel(moment)) · missed in \(miss.games) games") {
                    beforeMove = true
                    selected = moment
                }.buttonStyle(.link)
            }
        }
        Text("End of the opening").font(.headline).accessibilityAddTraits(.isHeader)
        LazyVStack(spacing: 0) {
            ForEach(row.examples) { example in
                game(example)
                Divider()
            }
        }
    }

    private func moveLabel(_ moment: GameMoment) -> String {
        "\(moment.position.fullmoveNumber)\(moment.position.turn == .white ? "." : "…") \(moment.san)"
    }

    private func game(_ example: OpeningInsights.Example) -> some View {
        let item = example.item
        let status = example.balance?.rawValue ?? (example.endedEarly ? "Ended in opening" : "Unconfirmed")
        let review = example.review
        let after = review.map { "After " + moveLabel($0) }
        return Button {
            beforeMove = false
            selected = review
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.opponent).fontWeight(.medium).lineLimit(1)
                    Text(item.date).font(.caption).foregroundStyle(Desk.muted)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(status)
                    if let after { Text(after).font(.caption).foregroundStyle(Desk.muted) }
                }
                Text(example.result.rawValue).frame(width: 54, alignment: .trailing)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Desk.muted)
            }.padding(.vertical, 9).padding(.horizontal, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(review == nil)
        .accessibilityLabel("Review \(item.opponent), \(item.date), \(after ?? "No moves"), \(status), \(example.result.rawValue)")
    }
}

private struct InsightRepertoire: View {
    let library: Library
    let scope: ReportScope
    let side: BoardPerspective
    @State private var path: [Move]?

    var body: some View {
        RepertoireView(library: library, scope: scope, side: side) { path = $0 }
            .workspaceDestination(isPresented: Binding(get: { path != nil }, set: { if !$0 { path = nil } })) {
                if let path {
                    VStack(alignment: .leading, spacing: 12) {
                        WorkspaceBackButton("Repertoire") { self.path = nil }
                        OpeningsView(library: library, scope: scope, side: side, path: path)
                    }.padding(20)
                }
            }
    }
}
