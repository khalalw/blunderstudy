import SwiftUI
import TrainerCore

struct GameFlowInsightsView: View {
    let library: Library
    let scope: ReportScope
    let side: BoardPerspective?

    @State private var tableChanges = 0

    private struct Filter: Hashable {
        let scope: ReportScope
        let side: BoardPerspective?
        let tables: Int
        let tableChanges: Int
    }

    var body: some View {
        let filter = Filter(scope: scope, side: side, tables: EndgameTables.shared.installationGeneration,
                            tableChanges: tableChanges)
        ReportSnapshot(revision: library.changeNumber, filter: filter, loading: "Following game phases…",
                       keepPreviousWhileLoading: true) {
            [games = library.games, analyses = library.analyses, practice = library.practice] in
            let scope = filter.scope
            return await GameFlowInsights(items: games, analyses: analyses, practice: practice, pool: scope.pool,
                                          days: scope.days == 0 ? nil : scope.days, side: filter.side)
        } content: { report in
            if report.rows.isEmpty {
                EmptyPane("No matching games", systemImage: "magnifyingglass",
                          description: Text("Try another color or period with completed games from the standard start."))
            } else {
                FlowBreakdown(library: library, rows: report.rows).id(scope).id(side)
            }
        }
        .task(id: filter.tables) {
            while !Task.isCancelled, await EndgameTables.shared.waitForFileChange() {
                tableChanges += 1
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

    private enum Section { case games, unconverted, slips, decisions }
    private typealias Ending = GameFlowInsights.EntryFilter
    @State private var ending = Ending.all
    @State private var missesOnly = false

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
        .workspaceDestination(item: $selected) {
            MomentReview(library: library, moment: $0, title: "Insights", beforeMove: section == .slips)
        }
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
                    if row.id != current.id {
                        ending = .all
                        missesOnly = false
                    }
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
            if section != .games || ending == .all {
                Text("Into endgame   \(row.endBetter) better · \(row.endEqual) equal · \(row.endWorse) worse · \(row.endgames - row.endEvaluated) unconfirmed · \(opening.games - row.endgames) never reached it")
            }
        }.foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
        let count = opening.better - row.winsFromBetter
        HStack {
            SegmentedChoice(title: "Inspect", selection: $section,
                            options: [("Games", .games), ("Better, no win (\(count))", .unconverted),
                                      ("Lost edges", .slips), ("Middlegame choices", .decisions)]).fixedSize()
            Spacer()
            if section == .decisions {
                InsightPracticeButton(library: library, moments: row.examples.flatMap { $0.decisions.map(\.moment) })
            }
        }
        switch section {
        case .games:
            games(row)
        case .unconverted:
            OpeningEdgeOutcomes(library: library, games: row.examples.filter { $0.unconverted != nil })
                .id(row.id)
        case .slips:
            let games = row.examples.filter { $0.slip != nil && (!missesOnly || $0.slip?.grade == .miss) }
            HStack {
                Toggle("Misses only", isOn: $missesOnly).toggleStyle(.checkbox)
                Spacer()
                InsightPracticeButton(library: library, moments: games.compactMap { $0.slip?.moment })
            }
            Text("First observed middlegame edge loss in each game, including leads gained after the opening. A small change can still be sound.")
                .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            if games.isEmpty { Text("No matching middlegame edge losses.").foregroundStyle(Desk.muted) }
            LazyVStack(spacing: 0) {
                ForEach(games) { game in
                    if let slip = game.slip {
                        EdgeLossButton(slip: slip, result: game.opening.result.rawValue) { selected = slip.moment }
                        Divider()
                    }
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

    @ViewBuilder private func games(_ row: GameFlowInsights.Row) -> some View {
        let summary = row.entries(ending)
        let visible = ending == .all ? row.examples : row.examples.filter(ending.includes)
        HStack {
            Text("Select a move to review the transition.").font(.callout).foregroundStyle(Desk.muted)
            Spacer()
            Picker("Endgame entry", selection: $ending) {
                Text("All games (\(row.opening.games))").tag(Ending.all)
                Text("Queen present (\(row.entries(.queens).count))").tag(Ending.queens)
                Text("Queenless (\(row.entries(.queenless).count))").tag(Ending.queenless)
                if row.endgames > 0 { Divider() }
                ForEach(EndgameType.allCases, id: \.self) { type in
                    let count = row.entries(.type(type)).count
                    if count > 0 || ending == .type(type) {
                        Text("\(type.rawValue) (\(count))").tag(Ending.type(type))
                    }
                }
            }.fixedSize().help("Material on the first endgame board, before any later trades or promotions")
        }
        if visible.isEmpty {
            Text("No games with this endgame entry.").foregroundStyle(Desk.muted)
        } else if summary.better > 0 || ending != .all {
            VStack(alignment: .leading, spacing: 5) {
                if ending != .all {
                    Text("At entry   \(summary.better) better · \(summary.equal) equal · \(summary.worse) worse · \(summary.unconfirmed) unconfirmed")
                        .foregroundStyle(Desk.muted)
                }
                if summary.better > 0 {
                    let rate = summary.winRate.map { " · " + $0.formatted(.percent.precision(.fractionLength(1))) } ?? ""
                    Text("Won from a better endgame   \(summary.winsFromBetter) of \(summary.better)\(rate)")
                        .fontWeight(.medium).monospacedDigit()
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
        LazyVStack(spacing: 0) {
            ForEach(visible) { example in
                HStack {
                    let item = example.opening.item
                    Text("\(item.opponent) · \(item.date)").lineLimit(1)
                    Spacer()
                    transition("Opening", example.opening.review, example.opening.balance,
                               endedEarly: example.opening.endedEarly)
                    transition("Endgame", example.endgame, example.endBalance, type: example.typeAtEntry)
                    Text(example.opening.result.rawValue).frame(width: 42, alignment: .trailing)
                }.padding(.vertical, 8)
                Divider()
            }
        }
    }

    private func transition(_ title: String, _ moment: GameMoment?, _ balance: OpeningInsights.Balance?,
                            endedEarly: Bool = false, type: EndgameType? = nil) -> some View {
        let label = endedEarly ? "Ended early" : balance?.rawValue ?? "Unconfirmed"
        return Group {
            if let moment {
                let material = type.map { $0.rawValue + " · " } ?? ""
                Button { selected = moment } label: {
                    VStack(alignment: .trailing) {
                        Text("\(title) · \(label)")
                        Text(material + moment.insightMove).font(.caption).foregroundStyle(Desk.muted)
                    }
                }.buttonStyle(.link)
                .accessibilityLabel("Review \(title) after \(moment.insightMove) against \(moment.item.opponent), \(material)\(label)")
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

private struct OpeningEdgeOutcomes: View {
    let library: Library
    let games: [GameFlowInsights.Example]
    @State private var filter = Filter.all
    @State private var missesOnly = false
    @State private var selected: GameMoment?
    @State private var beforeMove = false

    private enum Filter: String, CaseIterable {
        case all = "All", middle = "Middlegame", end = "Endgame", held = "Held", unknown = "Unknown"

        func includes(_ game: GameFlowInsights.Example) -> Bool {
            switch game.unconverted {
            case .lost(let loss): self == .all || self == (loss.phase == .middle ? .middle : .end)
            case .held: self == .all || self == .held
            case .unknown: self == .all || self == .unknown
            case nil: false
            }
        }
    }

    var body: some View {
        if games.isEmpty {
            Text("No draws or losses from a confirmed opening edge.").foregroundStyle(Desk.muted)
        } else {
            let visible = games.filter { game in
                guard filter.includes(game) else { return false }
                if case let .lost(loss) = game.unconverted { return !missesOnly || loss.grade == .miss }
                return !missesOnly
            }
            let moments = visible.compactMap { game -> GameMoment? in
                if case let .lost(loss) = game.unconverted { return loss.moment }
                return nil
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Where did the opening edge go?").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Toggle("Misses only", isOn: $missesOnly).toggleStyle(.checkbox)
                }
                HStack {
                    SegmentedChoice(title: "Opening edge", selection: $filter, options: Filter.allCases.map { choice in
                        ("\(choice.rawValue) \(games.count(where: choice.includes))", choice)
                    }).fixedSize()
                    Spacer()
                    InsightPracticeButton(library: library, moments: moments)
                }
                Text(explanation).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                if visible.isEmpty {
                    Text(missesOnly ? "No confirmed misses in this group." : "No games in this group.").foregroundStyle(Desk.muted)
                }
                LazyVStack(spacing: 0) {
                    ForEach(visible) { game in
                        if case let .lost(loss) = game.unconverted {
                            EdgeLossButton(slip: loss, result: game.opening.result.rawValue) {
                                beforeMove = true
                                selected = loss.moment
                            }
                        } else if let moment = game.opening.review {
                            openingExit(game, moment)
                        }
                        Divider()
                    }
                }
            }
            .workspaceDestination(item: $selected) {
                MomentReview(library: library, moment: $0, title: "Insights", beforeMove: beforeMove)
            }
        }
    }

    private func openingExit(_ game: GameFlowInsights.Example, _ moment: GameMoment) -> some View {
        let label = if case .held = game.unconverted { "Held" } else { "Unknown" }
        let item = moment.item
        let result = game.opening.result.rawValue
        return Button {
            beforeMove = false
            selected = moment
        } label: {
            HStack(spacing: 12) {
                EdgeMoveLabel(moment: moment, context: "Opening exit", result: result)
                Spacer()
                Text(label).fontWeight(.medium)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Desk.muted)
            }.padding(.vertical, 8).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityLabel("Review opening after \(moment.insightMove) against \(item.opponent), \(item.date), \(result), \(label)")
    }

    private var explanation: String {
        switch filter {
        case .held: "The edge held through every reviewed turn. Select a game to see its opening exit."
        case .unknown: "The reviews couldn’t establish what happened to the edge. Select a game to see its opening exit."
        default: "Draws and losses from an opening edge. For each lost edge, compare the best move with yours. Time left is from before the move."
        }
    }
}

private struct EdgeLossButton: View {
    let slip: GameFlowInsights.Slip
    let result: String
    let open: () -> Void

    var body: some View {
        let moment = slip.moment
        let grade = slip.grade == .miss ? "Miss" : slip.grade == .sound ? "Sound" : "Ungraded"
        let time = slip.time.map(ClockReading.timeLeft) ?? "No clock"
        let evaluation = slip.evaluation ?? "Better → \(slip.after.rawValue)"
        Button(action: open) {
            HStack(spacing: 12) {
                EdgeMoveLabel(moment: moment, context: slip.phase.rawValue, result: result)
                Spacer()
                Text(time).foregroundStyle(Desk.muted)
                Text(evaluation).monospacedDigit().frame(minWidth: 120, alignment: .trailing)
                Text(grade).fontWeight(.semibold).foregroundStyle(slip.grade == .miss ? Desk.rose : Desk.muted)
                    .frame(width: 70, alignment: .trailing)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Desk.muted)
            }.padding(.vertical, 8).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityLabel("Review before \(moment.insightMove) against \(moment.item.opponent), \(moment.item.date), \(result), \(slip.phase.rawValue), \(time), \(evaluation), \(grade)")
    }
}

private struct EdgeMoveLabel: View {
    let moment: GameMoment
    let context: String
    let result: String

    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 3) {
                Text(moment.insightMove).fontWeight(.semibold)
                Text(context).font(.callout).foregroundStyle(Desk.muted)
            }.frame(width: 98, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(moment.item.opponent) · \(moment.item.date)").lineLimit(1)
                Text(result).font(.callout).foregroundStyle(Desk.muted)
            }
        }
    }
}
