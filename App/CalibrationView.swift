import Charts
import SwiftUI
import TrainerCore

struct CalibrationView: View {
    let library: Library
    var pool: MaterialPool?
    var window: DateInterval?
    @State private var forecasts = [Forecast]()
    @State private var group = ForecastGroup.first
    @State private var selected = ""
    @State private var method = ""
    @State private var level: Int?
    @State private var detail: Forecast?
    @State private var search = ""

    var body: some View {
        let history = forecasts.filter { $0.group == group }
        let options = Set(history.map(\.setting)).sorted()
        let key = options.contains(selected) ? selected : history.first?.setting ?? ""
        let displayed = history.filter { $0.setting == key }
        let methods = Set(displayed.map(\.method)).sorted()
        let grade = methods.contains(method) ? method : methods.first ?? ""
        let rows = displayed.filter { $0.method == grade }
        let stats = Calibration(rows)
        ReportScroll {
            VStack(alignment: .leading, spacing: 18) {
                Text("Move confidence").font(.displayTitle)
                Picker("Practice history", selection: $group) {
                    ForEach(ForecastGroup.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.deskSegments().labelsHidden().onChange(of: group) { level = nil }
                if !options.isEmpty {
                    Picker("Decisions", selection: Binding(get: { key }, set: { selected = $0; level = nil })) {
                        ForEach(options, id: \.self) { Text($0).tag($0) }
                    }
                }
                if rows.isEmpty {
                    EmptyPane("No records in this group", systemImage: "chart.bar",
                        description: Text("Choose another group or change how often you’re asked in Settings → Training."))
                } else {
                    Text("\(displayed.filter { $0.probability != nil }.count) answered / \(displayed.filter(\.invited).count) invited across all grading methods")
                    DisclosureGroup("Coverage and timing") { coverage(displayed) }
                    Picker("Grading method", selection: Binding(get: { grade }, set: { method = $0; level = nil })) {
                        ForEach(methods, id: \.self) { Text($0).tag($0) }
                    }
                    if stats.count > 0 {
                        overview(rows, stats)
                        HStack(alignment: .top, spacing: 24) {
                            Chart {
                                LineMark(x: .value("Stated", 0), y: .value("Sound", 0)).foregroundStyle(Desk.muted)
                                LineMark(x: .value("Stated", 100), y: .value("Sound", 100)).foregroundStyle(Desk.muted)
                                ForEach(stats.levels) { bin in
                                    if let actual = bin.observed {
                                        PointMark(x: .value("Stated", bin.id), y: .value("Sound", actual * 100))
                                            .symbolSize(80).foregroundStyle(Desk.accent)
                                    }
                                }
                            }.chartXScale(domain: 0...100).chartYScale(domain: 0...100)
                                .chartXAxisLabel("Stated %").chartYAxisLabel("Sound %").frame(height: 190)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 9) {
                                Text("Forecast     Sound / graded").font(.headline)
                                ForEach(stats.levels) { bin in
                                    Button {
                                        level = level == bin.id ? nil : bin.id
                                    } label: {
                                        HStack {
                                            Text("\(bin.id)%").frame(width: 56, alignment: .leading)
                                            Text(bin.total == 0 ? "—" : "\(bin.sound) / \(bin.total)")
                                            Spacer()
                                            if level == bin.id { Image(systemName: "checkmark") }
                                        }.monospacedDigit()
                                    }.accessibilityLabel("\(bin.id) percent, \(bin.sound) of \(bin.total) sound")
                                }
                            }.frame(width: 220)
                        }.deskPanel()
                        Text(String(format: "Mean forecast %.1f%%   ·   Gap %+.1f points   ·   Brier %.3f   ·   Mean absolute gap %.3f",
                                    (stats.mean ?? 0) * 100, stats.gap ?? 0, stats.brier ?? 0, stats.deviation ?? 0))
                        if let value = stats.discrimination { Text(String(format: "Discrimination %.2f", value)) }
                    } else {
                        Text("No graded forecasts yet. The chart needs a confidence answer and a verified first move.")
                            .foregroundStyle(Desk.muted).deskPanel()
                    }
                    DisclosureGroup("How is this calculated?") { glossary }
                    Text(level.map { "Decisions at \($0)%" } ?? "Decisions").font(.headline)
                    LazyVStack(spacing: 6) {
                        ForEach(rows.filter { level == nil || $0.probability == level }) { row in
                            Button {
                                detail = row
                            } label: {
                                HStack {
                                    Text(row.date.formatted())
                                    Spacer()
                                    Text(row.probability.map { "\($0)%" } ?? "—")
                                    Text(row.status).frame(width: 140, alignment: .trailing)
                                    Image(systemName: "chevron.right")
                                }.padding(9).background(Desk.inset, in: RoundedRectangle(cornerRadius: 5))
                            }.buttonStyle(.plain).disabled(row.move == nil || !row.eligible || row.position(in: library.gamesByID, practice: library.practice) == nil)
                        }
                    }
                }
            }.frame(maxWidth: 840, alignment: .leading).padding(24)
        }
        .task(id: library.changeNumber) {
            let practice = library.practice, jobs = library.analyses
            let all = await Task.detached { practice.forecasts(analyses: jobs, hidingActive: true) }.value
            guard !Task.isCancelled else { return }
            forecasts = all.filter { row in
                (pool == nil || row.pool == pool) && (window.map { $0.start <= row.date && row.date < $0.end } ?? true)
            }
        }
        .workspaceDestination(item: $detail) { row in ForecastBoard(library: library, row: row) }
    }

    private func overview(_ rows: [Forecast], _ stats: Calibration) -> some View {
        let used = rows.filter(\.included)
        return VStack(alignment: .leading, spacing: 7) {
            Text("Observations · \(stats.sound) sound out of \(Desk.count(stats.count, "graded forecast"))").font(.title3.bold())
            Text("\(Desk.count(Set(used.compactMap(\.gameID)).count, "game"))   ·   \(Desk.count(Set(used.map(\.family)).count, "family", plural: "families"))")
            Text("These counts describe your decisions. Similar positions can repeat, and small groups can swing with one move.")
                .foregroundStyle(Desk.muted)
        }
    }

    @ViewBuilder private func coverage(_ rows: [Forecast]) -> some View {
        let groups = Dictionary(grouping: rows, by: \.status)
        let grades = rows.compactMap(\.grade)
        let times = rows.compactMap(\.seconds).sorted()
        let reply = Calibration(rows, reply: true)
        VStack(alignment: .leading, spacing: 7) {
            Text("\(rows.count) displayed · \(Desk.count(rows.filter(\.eligible).count, "eligible commitment")) · \(grades.filter { $0 == .sound }.count) sound / \(grades.count) graded including unprompted moves")
            ForEach(groups.keys.sorted(), id: \.self) { key in
                LabeledContent(key, value: String(groups[key]?.count ?? 0))
                    .accessibilityElement(children: .combine)
            }
            if !times.isEmpty { Text("Median active time · \(times[times.count / 2], specifier: "%.1f") s") }
            if reply.count > 0 {
                Text("Predicted replies · \(reply.sound) sound / \(Desk.count(reply.count, "graded forecast")). Brier \(reply.brier ?? 0, specifier: "%.3f")")
            }
        }.padding(.vertical, 8)
    }

    private var glossary: some View {
        let terms = [
            "Sound move": "A verified move that preserves the result or stays inside the review tolerance. A harder win can count. A later error is separate.",
            "Gap": "Mean forecast minus the observed sound share, in percentage points. Three sound moves out of four at 90% give +15 points.",
            "Brier": "Mean squared probability error from 0 to 1. Lower is better. An easier set can lower the score.",
            "Mean absolute gap": "Absolute gaps at the five levels, weighted by the number of graded forecasts at each.",
            "Discrimination": "Share of sound–miss pairs ranked correctly, with half credit for ties. One outcome alone gives no value.",
            "Due returns": "First unaided answer per scheduled card date. Early practice stays separate. A skipped question never becomes 50%.",
            "Evidence": "Grading uses matched engine estimates or exact tablebase results. Unknown grades, assistance, forced moves and disputes are excluded. The diagonal shows perfect agreement."
        ]
        return VStack(alignment: .leading, spacing: 8) {
            TextField("Find a definition", text: $search)
            ForEach(terms.keys.sorted().filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { key in
                Text(key).bold()
                Text(terms[key] ?? "").foregroundStyle(Desk.muted)
            }
        }.padding(.vertical, 8)
    }
}

private struct ForecastBoard: View {
    let library: Library
    let row: Forecast
    @Environment(\.closeWorkspace) private var dismiss
    @State private var alternative = false
    @State private var margins = [ConversionMargin]()
    @State private var step = 1

    var body: some View {
        if let board = row.position(in: library.gamesByID, practice: library.practice), let move = row.move {
            let comparison = library.practice.forecastAssessment(row.id)
            let line = alternative ? comparison?.bestLine ?? [] : comparison?.playedLine ?? [move]
            let replay = Replay(position: board, line: line, step: step)
            TrainingLayout(inspectorWidth: 260) {
                ChessBoard(position: replay.position, side: board.turn, highlight: replay.highlight, replayPly: replay.current, inspectPieces: true)
            } inspector: {
                VStack(alignment: .leading, spacing: 12) {
                    WorkspaceBackButton(wide: true) { dismiss() }
                    Text(row.probability.map { "\($0)% · \(row.status)" } ?? row.status).font(.title2.bold())
                    Text(row.cohort).foregroundStyle(Desk.muted)
                    if let comparison {
                        Picker("Line", selection: $alternative) {
                            Text("Played").tag(false)
                            Text("Alternative").tag(true)
                        }.deskSegments().onChange(of: alternative) { step = 1 }
                        Text(comparison.detail)
                    }
                    replay.controls($step)
                    if !margins.isEmpty {
                        Text("Conversion margin · local tables").font(.headline)
                        ForEach(margins, id: \.move) { margin in
                            Text("\(margin.move) · \(margin.replies) replies, then \(margin.minimumSaves)–\(margin.maximumSaves) winning choices")
                        }
                        Text("These are legal options. Personal difficulty is unverified.").foregroundStyle(Desk.muted)
                    }
                    if let time = row.seconds { Text("Decision · \(time, specifier: "%.1f") s") }
                    if let time = row.latency { Text("Confidence · \(time, specifier: "%.1f") s elapsed") }
                    if let p = row.replyProbability { Text("Reply · \(p)% · \(row.replyGrade?.rawValue ?? "Unresolved")") }
                    if let grade = row.followUp { Text("Follow-up · \(grade.rawValue)") }
                }
            }
            .task(id: row.id) {
                guard let item = row.exercise, let comparison, let decision = Decision(item, library: library.gamesByID) else { return }
                margins = (try? await EndgameTables.shared.margins(decision, played: move, alternative: comparison.best)) ?? []
            }
            .onAppear { if let item = row.exercise { library.revealedSolution(item) } }
        } else {
            HStack(spacing: 12) {
                WorkspaceBackButton { dismiss() }
                Text("This forecast is unavailable.")
            }
            .padding(22).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

struct ConfidentReview: View {
    let library: Library
    @Binding var training: Bool
    @State private var items = [Exercise]()
    @State private var endings = [LabExercise]()
    @Environment(\.openLab) private var openLab

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !endings.isEmpty && library.lab.current == nil && library.practice.daily == nil {
                Button("Review a confident endgame miss") {
                    if let seed = endings.first(where: { library.validForLab($0) }),
                       library.startLab(seed, selection: .chosen) { openLab() }
                }.buttonStyle(DeskButton(wide: true))
            }
            if !items.isEmpty && library.practice.daily == nil {
                Text("Confident misses").font(.trainingTitle)
                Text("Revisit first moves you rated 75% or 90%. Your previous answer stays hidden until you commit.")
                    .foregroundStyle(Desk.muted)
                Button("Review \(items.count) positions") {
                    let games = library.games, jobs = library.analyses
                    let current = library.practice.confidentMisses(games: games, analyses: jobs)
                    if !current.isEmpty, library.edit({ $0.start(items: current.shuffled(), minutes: 0, games: games, analyses: jobs) }),
                       library.practice.active?.current != nil { training = true }
                }.buttonStyle(DeskButton(wide: true))
            }
        }
        .task(id: library.changeNumber) {
            let games = library.games, jobs = library.analyses, practice = library.practice
            let current = await Task.detached {
                (practice.confidentMisses(games: games, analyses: jobs), practice.confidentEndings(analyses: jobs))
            }.value
            if !Task.isCancelled { items = current.0; endings = current.1 }
        }
    }
}
