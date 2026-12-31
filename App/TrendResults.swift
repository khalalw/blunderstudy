import SwiftUI
import TrainerCore

struct TrendResults: View {
    typealias Point = CompareInsights.Trends.Point
    let library: Library
    let metric: CompareInsights.Metric
    let report: CompareInsights.Trends
    let endgames: Bool
    @Binding var period: ReportPeriod
    @Binding var selection: Date?

    private var selected: Point? {
        report.points.first { $0.id == selection } ?? report.points.last { $0.sample.games > 0 } ?? report.points.last
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(metric.rawValue).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Spacer()
                        SegmentedChoice(title: "Group by", selection: $period,
                                        options: ReportPeriod.allCases.map { ($0.rawValue, $0) }).fixedSize()
                    }
                    Text(metric.explanation).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                    if let selected {
                        plot(selected)
                        Text("Select a period to see its games. The current \(period == .week ? "week" : "month") is still in progress.\(excluded)")
                            .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                        Divider()
                        HStack {
                            Text(selected.sample.counts).fontWeight(.medium)
                            Spacer()
                            Text(range(selected)).foregroundStyle(Desk.muted)
                        }
                        Text("\(Desk.count(selected.sample.games, "game")) searched · \(selected.sample.coverage)")
                            .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }.monospacedDigit().deskPanel(14)
                if let selected {
                    CompareExamples(library: library, metric: metric, name: title(selected), sample: selected.sample, endgames: endgames)
                }
            }.padding(.trailing, 6)
        }
    }

    private var excluded: String {
        report.undated == 0 ? "" : " Excluded \(Desk.count(report.undated, "undated game"))."
    }

    private func title(_ point: Point) -> String {
        if period == .month { return point.id.formatted(.dateTime.month(.wide).year()) }
        return "Week of " + point.id.formatted(.dateTime.month().day().year())
    }

    private func range(_ point: Point) -> String {
        guard point.sample.value != nil else { return "Insufficient data" }
        guard let lower = point.lower, let upper = point.upper else {
            return point.contributors < 20 ? "95% range needs 20 contributing games" : "No range at 0 or 100"
        }
        return "95% range  \(metric.display(lower)) to \(metric.display(upper))"
    }

    private func plot(_ current: Point) -> some View {
        let maximum = report.points.map { max($0.upper ?? 0, $0.sample.value ?? 0) }.max() ?? 0
        let scale = metric == .loss ? 1.0 : 100.0
        let top = [1.0, 2, 4, 6, 8, 10, 15, 20, 30, 40, 50, 60, 80, 100].first { $0 >= maximum * scale } ?? 100
        let height = 120.0
        return HStack(alignment: .bottom, spacing: 6) {
            VStack(alignment: .trailing, spacing: 4) {
                VStack(alignment: .trailing) {
                    Text(top.formatted() + (metric == .loss ? " pp" : "%"))
                    Spacer()
                    Text("0")
                }.frame(height: height)
                Text(period == .month ? "Month" : "Week")
                Text("Games")
            }.font(.callout).foregroundStyle(Desk.muted).padding(.bottom, 5)
            HStack(spacing: 0) {
                ForEach(report.points) { point in
                    let active = current.id == point.id
                    let value = point.sample.value.map(metric.display)
                    let date = period == .month ? point.id.formatted(.dateTime.month()) : point.id.formatted(.dateTime.month().day())
                    Button {
                        selection = point.id
                    } label: {
                        VStack(spacing: 4) {
                            Text(value ?? "—").fontWeight(.semibold)
                            bar(point, height: height, factor: height * scale / top, active: active)
                            Text(date).fontWeight(.medium)
                            Text(point.contributors.formatted()).foregroundStyle(Desk.muted)
                        }
                        .font(.callout).lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.vertical, 5).frame(maxWidth: .infinity)
                        .background(active ? Desk.segmentActive : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title(point)), \(value ?? "rate hidden"), \(Desk.count(point.contributors, "contributing game")), \(point.sample.counts), \(range(point))")
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityHint("Show the contributing games and positions")
                }
            }
        }
        .help("Counts include only games contributing to the measure. Vertical lines show 95% ranges from 2,000 whole-game samples.")
    }

    private func bar(_ point: Point, height: Double, factor: Double, active: Bool) -> some View {
        ZStack(alignment: .bottom) {
            VStack { Divider(); Spacer(); Divider(); Spacer(); Divider() }
            if let value = point.sample.value {
                RoundedRectangle(cornerRadius: 3)
                    .fill(active ? Desk.primaryFill : Desk.cyan.opacity(0.65))
                    .frame(maxWidth: 38).frame(height: value * factor)
                if let low = point.lower, let high = point.upper {
                    let whisker = Path { path in
                        let top = height - high * factor, bottom = height - low * factor
                        path.move(to: CGPoint(x: 5, y: top))
                        path.addLine(to: CGPoint(x: 5, y: bottom))
                        for y in [top, bottom] {
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: 10, y: y))
                        }
                    }
                    whisker.stroke(Desk.accent, lineWidth: 1.5)
                        .background(whisker.stroke(Desk.surface, lineWidth: 3))
                        .frame(width: 10)
                }
            }
        }.frame(height: height)
    }
}
