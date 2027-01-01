import SwiftUI
import TrainerCore

struct CompareInsightsView: View {
    let library: Library
    let pool: MaterialPool
    @Environment(\.calendar) private var calendar
    private enum Mode { case samples, trends, flow }
    @State private var mode = Mode.samples
    @State private var trend = CompareInsights.Filter()
    @State private var period = ReportPeriod.month
    @State private var selectedPeriod: Date?
    @State private var metric = CompareInsights.Metric.misses
    @State private var a = CompareInsights.Filter(period: .month)
    @State private var b = CompareInsights.Filter(period: .priorMonth)
    @State private var side: BoardPerspective?
    @State private var days = 0

    private struct Request: Hashable {
        let pool: MaterialPool
        let metric: CompareInsights.Metric
        let a, b: CompareInsights.Filter
        let tables: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SegmentedChoice(title: "Comparison", selection: $mode,
                                options: [("Two samples", .samples), ("Trends", .trends), ("Game flow", .flow)]).fixedSize()
                Spacer()
                if mode == .flow {
                    Picker("Your color", selection: $side) {
                        Text("Both colors").tag(nil as BoardPerspective?)
                        Text("White").tag(BoardPerspective.white)
                        Text("Black").tag(BoardPerspective.black)
                    }.labelsHidden().fixedSize()
                    Picker("Period", selection: $days) {
                        ForEach([7, 30, 90], id: \.self) { Text("\($0) days").tag($0) }
                        Text("All time").tag(0)
                    }.labelsHidden().fixedSize()
                } else {
                    Picker("Measure", selection: $metric) {
                        ForEach(CompareInsights.Metric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.fixedSize()
                }
            }
            if mode == .flow {
                GameFlowInsightsView(library: library, scope: ReportScope(pool: pool, days: days), side: side)
            } else {
                ReportSnapshot(revision: library.changeNumber, filter: pool) { [items = library.games] in
                    CompareInsights.families(in: items, pool: pool)
                } content: { families in
                    Group {
                        if mode == .trends {
                            filters("", $trend, families)
                            TimelineView(.everyMinute) { clock in
                                history(at: clock.date)
                            }
                        } else {
                            VStack(spacing: 6) {
                                filters("A", $a, families)
                                filters("B", $b, families)
                            }
                            comparison
                        }
                    }.onChange(of: families) {
                        if let name = trend.opening, !families.contains(name) { trend.opening = nil }
                        if let name = a.opening, !families.contains(name) { a.opening = nil }
                        if let name = b.opening, !families.contains(name) { b.opening = nil }
                    }
                }
            }
        }
        .onChange(of: metric) {
            if metric == .score {
                a.endgameType = nil
                b.endgameType = nil
                trend.endgameType = nil
            }
        }
    }

    private func filters(_ name: String, _ sample: Binding<CompareInsights.Filter>, _ families: [String]) -> some View {
        let gameFilters = HStack(spacing: 6) {
            if !name.isEmpty {
                Text(name).font(.headline).frame(width: 20)
                Picker("Period \(name)", selection: sample.period) {
                    ForEach(CompareInsights.Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
            }
            Picker("Color \(name)", selection: sample.side) {
                Text("Both colors").tag(nil as BoardPerspective?)
                Text("White").tag(BoardPerspective.white)
                Text("Black").tag(BoardPerspective.black)
            }.fixedSize()
            Picker("Opening \(name)", selection: sample.opening) {
                Text("All openings").tag(nil as String?)
                ForEach(families, id: \.self) { Text($0).tag(Optional($0)) }
            }.frame(minWidth: 105, maxWidth: .infinity, alignment: .leading)
            .help(sample.wrappedValue.opening ?? "All openings")
            Picker("Opponent \(name)", selection: sample.opponent) {
                Text("All opponents").tag(nil as CompareInsights.Opponent?)
                ForEach(CompareInsights.Opponent.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }.fixedSize()
            .help("Similar means within 100 rating points of you at game time. Unknown means a rating is missing or invalid.")
        }
        let moveFilters = HStack(spacing: 6) {
            if metric != .score {
                Picker("Phase \(name)", selection: sample.phase) {
                    Text("All phases").tag(nil as Skill?)
                    ForEach([Skill.opening, .middle, .end], id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }.fixedSize()
                if sample.wrappedValue.phase == .end {
                    Picker(name.isEmpty ? "Endgame type" : "Endgame type \(name)", selection: sample.endgameType) {
                        Text("All endgames").tag(nil as EndgameType?)
                        ForEach(EndgameType.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }.fixedSize()
                    .help("Uses the pieces on the board before your move, including any piece you can recapture.")
                }
                Picker("Time left \(name)", selection: sample.clock) {
                    Text("Any time left").tag(nil as ConversionInsights.Clock?)
                    ForEach(ConversionInsights.Clock.options(for: pool), id: \.self) {
                        Text($0.label).tag(Optional($0))
                    }
                }.fixedSize()
                Picker("Material \(name)", selection: sample.material) {
                    Text("Any material").tag(nil as CompareInsights.Material?)
                    ForEach(CompareInsights.Material.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }.fixedSize()
                .help("If you can take back on the same square, material includes the rest of the exchange. A pawn counts 1, a bishop or knight 3, a rook 5 and a queen 9.")
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { gameFilters; moveFilters }
            VStack(alignment: .leading, spacing: 5) {
                gameFilters
                moveFilters.padding(.leading, name.isEmpty ? 0 : 26)
            }
        }.labelsHidden().controlSize(.small)
    }

    private struct TrendRequest: Hashable {
        let pool: MaterialPool
        let metric: CompareInsights.Metric
        let filter: CompareInsights.Filter
        let period: ReportPeriod
        let calendar: Calendar
        let interval: DateInterval
        let tables: Int
    }

    private func history(at date: Date) -> some View {
        // Only the current calendar interval invalidates the report at rollover.
        let request = TrendRequest(pool: pool, metric: metric, filter: trend, period: period,
                                   calendar: calendar, interval: period.interval(containing: date, calendar: calendar),
                                   tables: EndgameTables.shared.installationGeneration)
        return ReportSnapshot(revision: library.changeNumber, filter: request, loading: "Loading trends…", insights: library) {
            [games = library.games, analyses = library.analyses, practice = library.practice] in
            await CompareInsights.Trends(items: games, analyses: analyses, practice: practice, pool: request.pool,
                                         metric: request.metric, filter: request.filter, period: request.period,
                                         calendar: request.calendar)
        } content: { report in
            TrendResults(library: library, metric: metric, report: report, endgames: trend.phase == .end, period: $period, selection: $selectedPeriod)
                .id(request)
        }
        .onChange(of: period) { selectedPeriod = nil }
    }

    private var comparison: some View {
        let request = Request(pool: pool, metric: metric, a: a, b: b, tables: EndgameTables.shared.installationGeneration)
        return ReportSnapshot(revision: library.changeNumber, filter: request, loading: "Comparing samples…", insights: library) {
            [games = library.games, analyses = library.analyses, practice = library.practice] in
            await CompareInsights(items: games, analyses: analyses, practice: practice, pool: request.pool,
                                  metric: request.metric, a: request.a, b: request.b)
        } content: { report in
            SampleResults(library: library, metric: metric, report: report,
                          endgamesA: a.phase == .end, endgamesB: b.phase == .end).id(request)
        }
    }
}

private struct SampleResults: View {
    let library: Library
    let metric: CompareInsights.Metric
    let report: CompareInsights
    let endgamesA, endgamesB: Bool
    @State private var showB = false

    var body: some View {
        let sample = showB ? report.b : report.a
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(metric.rawValue).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text(metric.explanation).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                    summary(report.a, second: false)
                    summary(report.b, second: true)
                    difference
                    Text("\(Desk.count(report.sharedGames, "game")) in both samples before move filters. Prior periods come directly before the corresponding recent period.")
                        .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                }.monospacedDigit().deskPanel(14)
                CompareExamples(library: library, metric: metric, name: showB ? "Sample B" : "Sample A",
                                sample: sample, endgames: showB ? endgamesB : endgamesA)
            }.padding(.trailing, 6)
        }
    }

    @ViewBuilder private var difference: some View {
        if report.sameSamples {
            Text("A and B use the same games and filters.").fontWeight(.medium)
        } else if let gap = report.gap {
            let assessment = switch gap.assessment {
            case .tooFew: "Too few games to tell."
            case .chance: "Could be chance."
            case .likely: "Likely a real difference."
            }
            let range = if let lower = gap.lower, let upper = gap.upper {
                "95% range  \(points(lower)) to \(points(upper)) pp"
            } else { "" }
            let change = "Gap (B − A)  \(points(gap.value)) pp"
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) {
                    Text(change).fontWeight(.semibold)
                    if !range.isEmpty { Text(range).foregroundStyle(Desk.muted) }
                    Spacer()
                    Text(assessment).fontWeight(.medium)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(change).fontWeight(.semibold)
                    if !range.isEmpty { Text(range).foregroundStyle(Desk.muted) }
                    Text(assessment).fontWeight(.medium)
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("B minus A, \(points(gap.value)) percentage points. \(range) \(assessment)")
            .help("The 95% range uses 2,000 samples of whole games. Each side needs 20 contributing games and a value between 0% and 100%.")
        }
    }

    private func points(_ value: Double) -> String {
        // Keep small nonzero endpoints distinguishable from a range that includes zero.
        let precision: NumberFormatStyleConfiguration.Precision =
            value != 0 && abs(value) < 0.01 ? .significantDigits(1...2) : .fractionLength(2)
        return value.formatted(.number.sign(strategy: .always(includingZero: false)).precision(precision))
    }

    private func summary(_ sample: CompareInsights.Sample, second: Bool) -> some View {
        let name = second ? "B" : "A"
        let value = sample.value.map(metric.display)
        let selected = showB == second
        return Button {
            showB = second
        } label: {
            HStack(spacing: 10) {
                Text(name).font(.headline).frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(sample.counts) · \(Desk.count(sample.games, "game")) searched").fontWeight(.medium)
                    Text(sample.coverage).font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if metric != .loss {
                    GeometryReader { space in
                        if let rate = sample.value {
                            Capsule().fill(Desk.rule)
                            Capsule().fill(second ? Desk.cyan : Desk.primaryFill).frame(width: space.size.width * rate)
                        }
                    }.frame(maxWidth: 180).frame(height: 8)
                }
                Text(value ?? "—").font(.title3.weight(.semibold)).frame(width: 82, alignment: .trailing)
                Image(systemName: selected ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(Desk.muted)
            }.padding(10).modifier(DeskSelection(selected: selected))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sample \(name), \(sample.counts), \(value ?? "insufficient data"), \(sample.games) games searched, \(sample.coverage)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Show the contributing games and positions")
    }
}

extension CompareInsights.Metric {
    var explanation: String {
        switch self {
        case .misses: "Misses among graded choices. Each rate needs 10 choices in 3 games."
        case .loss: "Average win chance lost per choice in percentage points (pp). Needs 10 measured choices in 3 games."
        case .conversion: "Wins after the first confirmed winning position. Each rate needs 10 qualifying games."
        case .tactics: "How often you fully punished a mistake. Needs 10 graded replies in 3 games and at most 20% unclear."
        case .score: "Wins plus half a point per draw, divided by games played. Each score needs 10 games."
        }
    }

    func display(_ value: Double) -> String {
        self == .loss ? value.formatted(.number.precision(.fractionLength(1))) + " pp" :
            value.formatted(.percent.precision(.fractionLength(1)))
    }
}

struct CompareExamples: View {
    let library: Library
    let metric: CompareInsights.Metric
    let name: String
    let sample: CompareInsights.Sample
    let endgames: Bool
    @State private var missesOnly = false
    @State private var selected: GameMoment?

    var body: some View {
        let visible = missesOnly ? sample.examples.filter(\.missed) : sample.examples
        HStack {
            Text("\(name) · \(Desk.count(visible.count, metric == .score ? "game" : "position"))")
                .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            if metric != .score {
                InsightPracticeButton(library: library, moments: visible.map(\.moment), offerConversion: endgames)
            }
            if metric == .misses || metric == .loss {
                Toggle("Misses only", isOn: $missesOnly)
            }
        }
        if sample.examples.isEmpty {
            Text(metric == .score && sample.games > 0 ? "These games have no moves to review." : sample.games == 0 ? "No matching games. Try another period, opening or color." :
                 "No qualifying positions. Check analysis in Games or widen the filters.")
                .foregroundStyle(Desk.muted)
        } else if visible.isEmpty {
            Text("No misses in this sample.").foregroundStyle(Desk.muted)
        }
        LazyVStack(spacing: 0) {
            ForEach(visible) { example in
                comparisonLink(example)
                Divider()
            }
        }
        .workspaceDestination(item: $selected) {
            let endgame = metric != .score && $0.item.game.phases.at($0.ply) == .end
            MomentReview(library: library, moment: $0, title: "Insights",
                         beforeMove: endgame || metric == .conversion || metric == .tactics)
        }
    }

    private func comparisonLink(_ example: CompareInsights.Example) -> some View {
        let moment = example.moment
        let item = moment.item
        let label = example.loss.map { $0.formatted(.number.precision(.fractionLength(1))) + " pp lost" }
            ?? example.label.capitalized
        let phase = item.game.phases.at(moment.ply)
        let stage = phase == .end ? "\(moment.position.endgameType.rawValue) endgame" : phase.rawValue
        let context = metric == .score ? item.side.rawValue.capitalized :
            "\(stage) · \(example.time.map(ClockReading.timeLeft) ?? "No clock")"
        return Button {
            selected = moment
        } label: {
            HStack {
                Text(moment.insightMove).fontWeight(.medium).frame(width: 105, alignment: .leading)
                Text("\(item.opponent) · \(item.date)").lineLimit(1)
                Spacer()
                Text(context).foregroundStyle(Desk.muted)
                Text(label).fontWeight(.medium)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Desk.muted)
            }.padding(.vertical, 9).padding(.horizontal, 6).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityLabel("Review \(moment.insightMove) against \(item.opponent), \(item.date), \(context), \(label)")
    }
}

extension GameMoment {
    var insightMove: String {
        "\(position.fullmoveNumber)\(position.turn == .white ? "." : "…") \(san)"
    }
}
