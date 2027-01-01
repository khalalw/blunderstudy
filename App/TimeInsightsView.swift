import SwiftUI
import TrainerCore

extension ClockReading {
    static func seconds(_ value: Int) -> String {
        (Double(value) / 100).formatted(.number.precision(.fractionLength(0...2))) + " s"
    }

    static func timeLeft(_ value: Int) -> String {
        (value >= 6000 ? format(value) : seconds(value)) + " left"
    }
}

struct InsightsView: View {
    enum Topic: String {
        case time = "Time management"
        case conversion = "Conversion & resilience"
        case tactics = "Tactical awareness"
        case openings = "Opening performance"
        case compare = "Compare"
    }

    let library: Library
    let scope: ReportScope
    let topic: Topic
    @State private var clock: ConversionInsights.Clock?
    @State private var metric = TimeInsights.Metric.remaining
    @State private var side: BoardPerspective?
    @State private var phase: Skill?

    struct PositionFilter: Hashable {
        let scope: ReportScope
        let side: BoardPerspective?
        let phase: Skill?
        let clock: ConversionInsights.Clock?
        let tables: Int
    }

    private var positions: PositionFilter {
        PositionFilter(scope: scope, side: side, phase: phase, clock: clock,
                       tables: EndgameTables.shared.installationGeneration)
    }

    private struct Filter: Hashable {
        let scope: ReportScope
        let metric: TimeInsights.Metric
        let side: BoardPerspective?
        let phase: Skill?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if topic != .compare { controls }
            switch topic {
            case .time:
                timeManagement
            case .conversion:
                ConversionInsightsView(library: library, filter: positions)
            case .tactics:
                TacticalInsightsView(library: library, filter: positions)
            case .compare:
                CompareInsightsView(library: library, pool: scope.pool).id(scope.pool)
            case .openings:
                OpeningInsightsView(library: library, scope: scope, side: side)
            }
        }
        .onChange(of: scope.pool.control) { clock = nil }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Text(topic.rawValue)
                .font(.displayTitle).lineLimit(1).minimumScaleFactor(0.72)
            Spacer()
            if topic == .time {
                SegmentedChoice(title: "Group moves by", selection: $metric,
                    options: TimeInsights.Metric.allCases.map { ($0.rawValue, $0) })
                    .frame(width: 188)
            } else if topic != .openings {
                Picker("Time left", selection: $clock) {
                    Text("Any time left").tag(nil as ConversionInsights.Clock?)
                    ForEach(ConversionInsights.Clock.options(for: scope.pool), id: \.self) {
                        Text($0.label).tag($0)
                    }
                }.labelsHidden().fixedSize()
            }
            Picker("Your color", selection: $side) {
                Text("Both colors").tag(nil as BoardPerspective?)
                Text("White").tag(BoardPerspective.white)
                Text("Black").tag(BoardPerspective.black)
            }.labelsHidden().fixedSize()
            if topic != .openings {
                Picker("Game phase", selection: $phase) {
                    Text("All phases").tag(nil as Skill?)
                    ForEach([Skill.opening, .middle, .end], id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
            }
        }
    }

    private var timeManagement: some View {
        let filter = Filter(scope: scope, metric: metric, side: side, phase: phase)
        return ReportSnapshot(revision: library.changeNumber, filter: filter, loading: "Checking clocks…", insights: library) {
            [games = library.games, analyses = library.analyses, practice = library.practice] in
            let scope = filter.scope
            return TimeInsights(items: games, analyses: analyses, practice: practice,
                                pool: scope.pool, days: scope.days == 0 ? nil : scope.days,
                                side: filter.side, phase: filter.phase, metric: filter.metric)
        } content: { report in
            results(report).id(filter)
        }
    }

    @ViewBuilder private func results(_ report: TimeInsights) -> some View {
        if report.games == 0 {
            EmptyPane("No matching games", systemImage: "magnifyingglass",
                description: Text("Try a different color, game group or period."))
        } else if report.total == 0 {
            EmptyPane("No choices in this phase", systemImage: "magnifyingglass",
                description: Text("Try another phase. Moves with only one legal reply are excluded."))
        } else if report.missingClock == report.total {
            EmptyPane("No clock readings", systemImage: "clock",
                description: Text(metric == .remaining ?
                    "These choices have no usable clock reading before the move. Try a different group or import games with clocks." :
                    "Time spent needs two reliable clock readings and a known increment. Try Time left or another group."))
        } else {
            TimeBreakdown(library: library, report: report, metric: metric)
        }
    }
}

private struct TimeBreakdown: View {
    let library: Library
    let report: TimeInsights
    let metric: TimeInsights.Metric
    @State private var selection: Int?
    @State private var missesOnly = false
    @State private var selectedMove: GameMoment?

    private var current: TimeInsights.Bucket? {
        report.buckets.first { $0.id == selection && $0.count > 0 } ?? report.buckets.first { $0.count > 0 }
    }

    var body: some View {
        ScrollViewReader { proxy in
            breakdown
                .onChange(of: selection) { proxy.scrollTo("moves") }
        }
        .workspaceDestination(item: $selectedMove) { MomentReview(library: library, moment: $0, title: "Insights") }
    }

    private var breakdown: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(metric == .remaining ?
                     "Miss rate by time on your clock before each move." :
                     "Miss rate by time charged for each move. Clock changes account for increments and can include server adjustments.")
                    .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 3) {
                    HStack(spacing: 12) {
                        Text(metric.rawValue).frame(width: 130, alignment: .leading)
                        Text("Games").frame(width: 65, alignment: .trailing)
                        Text("Graded").frame(width: 72, alignment: .trailing)
                        Text("Misses").frame(width: 65, alignment: .trailing)
                        Text("Miss rate").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.callout.weight(.medium)).foregroundStyle(Desk.muted).padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    ForEach(report.buckets) { bucket in
                        row(bucket, selected: bucket.id == current?.id)
                    }
                    Divider().padding(.vertical, 5)
                    Text("\(report.graded) of \(report.total) choices graded with timing  ·  \(Desk.count(report.games, "game")) searched")
                        .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(report.missingClock) without timing  ·  \(report.ungraded) ungraded  ·  \(report.disputed) disputed")
                        .foregroundStyle(Desk.muted).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                }
                .monospacedDigit().deskPanel(12)
                Text("Rates need at least 10 graded choices across 3 games per time range. Forced moves are excluded.")
                    .foregroundStyle(Desk.muted).font(.callout)
                if let current {
                    let visible = missesOnly ? current.examples.filter(\.missed) : current.examples
                    HStack {
                        Text("Moves · \(current.label)").font(.system(size: 18, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        InsightPracticeButton(library: library, moments: visible.map(\.moment))
                        Toggle("Misses only", isOn: $missesOnly)
                    }.id("moves")
                    if missesOnly && current.misses == 0 {
                        Text("No misses in this time range.").foregroundStyle(Desk.muted)
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { example in
                            move(example)
                            Divider()
                        }
                    }
                } else {
                    Text("No graded choices with timing. Check analysis in Games.").foregroundStyle(Desk.muted)
                }
            }
            .padding(.trailing, 6)
        }
    }

    private func row(_ bucket: TimeInsights.Bucket, selected: Bool) -> some View {
        let percent = bucket.rate?.formatted(.percent.precision(.fractionLength(1)))
        return Button {
            selection = bucket.id
        } label: {
            HStack(spacing: 12) {
                Text(bucket.label).fontWeight(.medium).frame(width: 130, alignment: .leading)
                Text("\(bucket.games)").frame(width: 65, alignment: .trailing)
                Text("\(bucket.count)").frame(width: 72, alignment: .trailing)
                Text("\(bucket.misses)").frame(width: 65, alignment: .trailing)
                GeometryReader { space in
                    if let rate = bucket.rate {
                        Capsule().fill(Desk.rule)
                        Capsule().fill(Desk.rose).frame(width: space.size.width * rate)
                    }
                }.frame(height: 7)
                Text(percent ?? "—").fontWeight(.semibold).frame(width: 60, alignment: .trailing)
                Image(systemName: selected ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(Desk.muted).frame(width: 12)
            }
            .padding(.horizontal, 12).frame(height: 36)
            .modifier(DeskSelection(selected: selected))
        }
        .buttonStyle(.plain).disabled(bucket.count == 0)
        .accessibilityLabel("\(bucket.label), \(Desk.count(bucket.games, "game")), \(Desk.count(bucket.misses, "miss", plural: "misses")) in \(bucket.count) graded choices, \(percent.map { $0 + " miss rate" } ?? "insufficient data for a rate")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func move(_ example: TimeInsights.Example) -> some View {
        let moment = example.moment
        let move = "\(moment.position.fullmoveNumber)\(moment.item.side == .white ? "." : "…") \(moment.san)"
        let time = metric == .spent ? ClockReading.seconds(example.time) + " spent" : ClockReading.timeLeft(example.time)
        let grade = example.missed ? "Miss" : "Sound"
        return Button {
            selectedMove = moment
        } label: {
            HStack(spacing: 12) {
                Text(move).fontWeight(.medium).frame(width: 106, alignment: .leading)
                Text("vs. \(moment.item.opponent)").lineLimit(1)
                Spacer()
                Text(moment.item.date).foregroundStyle(Desk.muted)
                Text(time).monospacedDigit().frame(width: 102, alignment: .trailing)
                Text(grade).fontWeight(.medium).foregroundStyle(example.missed ? Desk.rose : Desk.mint)
                    .frame(width: 56, alignment: .trailing)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Desk.muted)
            }
            .padding(.vertical, 10).padding(.horizontal, 6).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityLabel("Review \(move) against \(moment.item.opponent), \(moment.item.date), \(time), \(grade)")
    }
}
