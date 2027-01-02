import SwiftUI
import TrainerCore

private extension GameDashboard {
    var awaitingAnalysis: Bool { history.screened == 0 && history.total > 0 }
}

struct DashboardView: View {
    let library: Library
    var onFilterChange: () -> Void = {}
    @Environment(GameImports.self) private var imports: GameImports?
    @State private var scope = GameDashboard.Scope.all
    @State private var days = 0
    @State private var focus = Focus.defense
    @State private var showDefended = false
    @State private var fullReport = false
    @State private var episodes = false
    @State private var selected: MaterialRow?
    @State private var game: LibraryGame?

    enum Focus: String {
        case games = "Games", coverage = "Analyzed", defense = "Attacked pieces"
        case uncertain = "Uncertain", disputed = "Disputed"
    }

    private struct Selection: Equatable { let scope: GameDashboard.Scope; let days: Int }

    var body: some View {
        let input = Selection(scope: scope, days: days)
        ReportSnapshot(revision: library.changeNumber, filter: input) { [games = library.games, analyses = library.analyses] in
            let scopes = GameDashboard.Scope.options(in: games)
            let selected = scopes.contains(input.scope) ? input.scope : scopes.first
            let report = selected.map {
                GameDashboard(games: games, analyses: analyses, scope: $0, days: input.days == 0 ? nil : input.days)
            }
            return (scopes, selected, report)
        } content: { data in
            dashboard(scopes: data.0, current: data.1, report: data.2)
        }
        .onChange(of: input, onFilterChange)
        .onChange(of: focus, onFilterChange)
        .onChange(of: showDefended, onFilterChange)
    }

    @ViewBuilder private func dashboard(scopes: [GameDashboard.Scope], current: GameDashboard.Scope?, report: GameDashboard?) -> some View {
        if let current, let report {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Game dashboard").font(.displayTitle)
                    Spacer()
                    if scopes.count > 1 {
                        Picker("Games", selection: Binding(get: { current }, set: { scope = $0 })) {
                            ForEach(scopes, id: \.self) { Text($0.label).tag($0) }
                        }.labelsHidden().frame(maxWidth: 240, alignment: .trailing)
                    } else {
                        Text(current.label).foregroundStyle(.secondary)
                    }
                    Picker("Period", selection: $days) {
                        Text("All time").tag(0)
                        ForEach([7, 30, 90], id: \.self) { Text("\($0) days").tag($0) }
                    }.labelsHidden().fixedSize()
                    if library.showsOpeningNames {
                        Button("Both sides") { episodes = true }.buttonStyle(DeskButton())
                    }
                }
                if report.undated > 0 {
                    Text(days == 0 ? "Includes \(report.undated) without a finish date" :
                            "\(report.undated) without a finish date · included only in All time")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !library.showsOpeningNames {
                    Text("\(Desk.count(report.items.count, "game"))  ·  \(report.wins)W  \(report.draws)D  \(report.losses)L  ·  \(report.history.screened) of \(report.history.total) moves checked")
                        .monospacedDigit().foregroundStyle(Desk.muted)
                    PracticeHold(library: library, title: "Move details hidden")
                } else if report.items.isEmpty {
                    EmptyPane("No games in this period", systemImage: "calendar") {
                        if days != 0 { Button("Show all time") { days = 0 } }
                    }
                } else {
                    cards(report)
                    HStack {
                        if focus == .defense, !report.protected.isEmpty, !report.exposed.isEmpty {
                            SegmentedChoice(title: "Attacked pieces", selection: $showDefended,
                                            options: [
                                                ("Left exposed (\(report.exposed.count))", false),
                                                ("Defended (\(report.protected.count))", true)
                                            ])
                                .fixedSize()
                        } else if focus == .defense, report.resolved > 0 {
                            Text(report.exposed.isEmpty ? "Defended" : "Left exposed").font(.headline)
                        } else {
                            Text(focus.rawValue).font(.headline)
                        }
                        Spacer()
                        Button("Uncertain · \(report.uncertain.count)") { focus = .uncertain }
                        Button("Disputed · \(report.disputed.count)") { focus = .disputed }
                    }
                    details(report)
                    Text("Uncertain and disputed moves are excluded from the defense count. Practice results are separate.")
                        .font(.caption).foregroundStyle(.secondary)
                        .help("Only findings from the current attack detector count. Some attacks may go undetected.")
                }
            }
            .padding(22).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .workspaceDestination(isPresented: $fullReport) {
                // Start in a matching game group even when the dashboard combines several clocks.
                MaterialView(library: library, pool: report.items.first.map(MaterialPool.init))
            }
            .workspaceDestination(isPresented: $episodes) {
                let period = days == 0 ? "" : " · Last \(days) days"
                EpisodeProgress(library: library, items: report.items, scope: "\(current.label) · All time controls\(period)")
            }
            .workspaceDestination(item: $game) { item in
                GameReview(item: item, library: library, backTitle: "Dashboard") { game = nil }
            }
            .workspaceDestination(item: $selected) { row in
                MaterialDetail(library: library, item: row.item, ply: row.ply)
            }
        } else {
            EmptyPane("No completed games", systemImage: "chart.bar",
                description: Text("Import a PGN or sync an account to see your results.")) {
                Button("Import games…") { imports?.chooseFile(in: library) }
                    .buttonStyle(DeskButton(primary: true))
            }
        }
    }

    private func cards(_ data: GameDashboard) -> some View {
        HStack(spacing: 0) {
            card(.games, "\(data.items.count)", "\(data.wins)W  \(data.draws)D  \(data.losses)L", Desk.accent)
            card(.coverage, "\(data.history.complete)/\(data.items.count)",
                 "\(data.history.screened)/\(data.history.total) moves", Desk.cyan)
            if data.resolved == 0 {
                card(.defense, "—", data.awaitingAnalysis ? "Analysis pending" : "No confirmed attacks", Desk.mint)
            } else {
                let misses = Desk.count(data.exposed.count, "miss", plural: "misses")
                card(.defense, "\(data.protected.count) of \(data.resolved)",
                     data.exposed.isEmpty ? "View defended moves" : "Review \(misses)", Desk.mint, suffix: "defended")
            }
        }
    }

    private func card(_ type: Focus, _ value: String, _ caption: String, _ tint: Color, suffix: String? = nil) -> some View {
        Button {
            focus = type
            showDefended = false
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack { Circle().fill(tint).frame(width: 7, height: 7); Text(type.rawValue).font(.callout.weight(.medium)) }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(value).font(.system(size: 27, weight: .semibold)).monospacedDigit()
                    if let suffix { Text(suffix).font(.headline) }
                }
                if suffix != nil {
                    HStack(spacing: 4) {
                        Text(caption)
                        Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
                    }.font(.caption.weight(.semibold)).foregroundStyle(Desk.accent)
                } else {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity, alignment: .leading)
            .padding(16).background(focus == type ? Desk.accent.opacity(0.07) : Desk.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(focus == type ? Desk.accent : Desk.rule).frame(height: focus == type ? 3 : 1) }
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(focus == type ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            if type == .defense {
                Button("Full report") { fullReport = true }
                    .buttonStyle(.link).font(.callout).tint(Desk.accent)
                    .accessibilityLabel("Full report for attacked pieces")
                    .help("Filter by game group, check coverage or queue analysis")
                    .padding(16)
            }
        }
    }

    private func decisions(_ data: GameDashboard) -> [MaterialRow] {
        switch focus {
        case .defense:
            data.exposed.isEmpty || (showDefended && !data.protected.isEmpty) ? data.protected : data.exposed
        case .uncertain: data.uncertain
        case .disputed: data.disputed
        default: []
        }
    }

    @ViewBuilder private func details(_ data: GameDashboard) -> some View {
        if focus == .games || focus == .coverage {
            List(data.items) { item in
                Button { game = item } label: {
                    HStack {
                        Text("vs. \(item.opponent)").font(.headline)
                        Text("\(item.date)  ·  \(item.timeControl)").foregroundStyle(.secondary)
                        Spacer()
                        Text(focus == .coverage ? (library.analyses[item.id]?.materialProgress(in: item) ?? "Not analyzed") : item.result)
                        Image(systemName: "chevron.right")
                    }.padding(.vertical, 5).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.listStyle(.inset)
        } else if decisions(data).isEmpty {
            let pending = data.awaitingAnalysis
            let missing = data.items.filter { library.canQueuePlayerMoves(in: $0) }
            EmptyPane(pending ? "Analysis pending" : "No matching decisions", systemImage: pending ? "cpu" : "shield",
                description: Text(pending ? "Manage the analysis queue in Games." :
                        "Choose another category or period to explore the moves checked so far.")) {
                if !missing.isEmpty {
                    Button("Queue analysis for \(Desk.count(missing.count, "game"))") {
                        library.queuePlayerMoves(for: missing)
                    }.help("Check your remaining moves in these games")
                }
            }
        } else {
            List(decisions(data)) { row in
                Button { selected = row } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.title).font(.headline)
                            Text("\(row.item.date)  ·  vs. \(row.item.opponent)  ·  \(row.item.timeControl)")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("Played \(row.item.game.san[row.ply])")
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.contentShape(Rectangle()).padding(.vertical, 5)
                }.buttonStyle(.plain)
            }.listStyle(.inset)
        }
    }
}
