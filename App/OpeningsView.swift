import SwiftUI
import TrainerCore

struct ReportScope: Hashable {
    var pool: MaterialPool
    var days: Int
}

struct ReportsView: View {
    enum Section { case openings, skills, insights, reports }

    let library: Library
    let section: Section
    var store = ReferencePuzzleStore.shared
    var showDashboard: (() -> Void)?
    @State private var selection: MaterialPool?
    @State private var days = 0
    @State private var insight = InsightsView.Topic.time

    var body: some View {
        ReportSnapshot(revision: library.changeNumber, filter: section) {
            [games = library.games, index = library.gamesByID, attempts = library.practice.attempts, section] in
            let groups = Dictionary(grouping: games, by: MaterialPool.init)
            // Prefer the group the player actually trained, even when it is
            // smaller than another account. The picker always wins.
            var recent: MaterialPool?
            if section == .reports {
                for attempt in attempts.reversed() where attempt.score != nil {
                    guard case .game(let id, _) = attempt.exercise, let item = index[id] else { continue }
                    recent = MaterialPool(item)
                    break
                }
            }
            return groups.keys.sorted {
                ($0 != recent ? 1 : 0, -(groups[$0]?.count ?? 0), $0.label) <
                    ($1 != recent ? 1 : 0, -(groups[$1]?.count ?? 0), $1.label)
            }
        } content: { pools in
            reports(pools)
        }
    }

    @ViewBuilder private func reports(_ pools: [MaterialPool]) -> some View {
        if let current = selection.flatMap({ pools.contains($0) ? $0 : nil }) ?? pools.first {
            let scope = ReportScope(pool: current, days: section == .reports ? 0 : days)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    if section == .insights {
                        SegmentedChoice(title: "Insight", selection: $insight,
                                        options: [("Time", .time), ("Conversion", .conversion), ("Tactics", .tactics),
                                                  ("Opening stats", .openings), ("Compare", .compare)]).fixedSize()
                    }
                    Picker("Games", selection: Binding(get: { current }, set: { selection = $0 })) {
                        ForEach(pools, id: \.self) { Text($0.label).tag($0) }
                    }.labelsHidden()
                    Spacer()
                    if section != .reports && !(section == .insights && insight == .compare) {
                        Picker("Period", selection: $days) {
                            ForEach([7, 30, 90], id: \.self) { Text("\($0) days").tag($0) }
                            Text("All time").tag(0)
                        }.labelsHidden().fixedSize()
                    }
                }
                Group {
                    switch section {
                    case .reports:
                        PeriodReportView(library: library, pool: current, store: store, showDashboard: showDashboard)
                    case .openings:
                        OpeningsView(library: library, scope: scope)
                    case .skills:
                        ReportBody(library: library, scope: scope)
                    case .insights:
                        InsightsView(library: library, scope: scope, topic: insight)
                    }
                }.id(section == .insights ? nil : scope).id(section)
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if section == .reports && !library.temporary {
            ReportScroll {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Training review").font(.displayTitle).accessibilityAddTraits(.isHeader)
                        Spacer()
                        ReportActions(library: library)
                    }
                    ExampleResults(standalone: true, store: store)
                    Text("Add completed games to compare your own first tries, due reviews and later decisions.")
                        .foregroundStyle(Desk.muted)
                    if let showDashboard { Button("Open Dashboard", action: showDashboard).buttonStyle(QuietButton()) }
                }.padding(20)
            }
        } else if section == .skills && !library.temporary {
            ExampleResults(standalone: true, store: store).padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if section == .skills || section == .insights {
            EmptyPane("No completed games", systemImage: "clock",
                description: Text("Import or sync completed games to explore time management and game outcomes."))
        } else {
            EmptyPane("No completed games", systemImage: section == .reports ? "doc.text" : "arrow.triangle.branch",
                description: Text(section == .reports ? "Import or sync your games to see weekly and monthly reports." : "Import or sync your games to explore the openings you play.")) {
                if section == .reports { ReportActions(library: library) }
            }
        }
    }
}

extension GameMoment {
    func openingResult(in analyses: [String: GameAnalysis]) -> String {
        guard ours, let grade = grade(in: analyses) else { return item.result }
        return grade.rawValue
    }
}

struct OpeningsView: View {
    let library: Library
    let scope: ReportScope
    @State private var path = [Move]()
    @State private var side = BoardPerspective.white
    @State private var selected: GameMoment?
    @State private var message: String?
    @State private var expanded: Move?
    @State private var repertoire = false

    init(library: Library, scope: ReportScope, side: BoardPerspective = .white, path: [Move] = []) {
        self.library = library
        self.scope = scope
        _side = State(initialValue: side)
        _path = State(initialValue: path)
    }

    private struct Selection: Equatable {
        let scope: ReportScope
        let path: [Move]
        let side: BoardPerspective
    }

    var body: some View {
        let selection = Selection(scope: scope, path: path, side: side)
        // Keep the board mounted and disable the old branches until the new report arrives.
        ReportSnapshot(revision: library.changeNumber, filter: selection, keepPreviousWhileLoading: true) {
            [games = library.games, analyses = library.analyses] in
            let node = OpeningExplorer(games: games, analyses: analyses, pool: selection.scope.pool, side: selection.side,
                                       days: selection.scope.days == 0 ? nil : selection.scope.days, path: selection.path)
            return (node, selection.path)
        } content: { node, path in
            explorer(node, path: path)
        }.id(side)
    }

    private func explorer(_ node: OpeningExplorer, path: [Move]) -> some View {
        // The next move is already known. Apply it to this exact path while
        // the library finds matching games, so a drop stays on its square.
        let advancing = self.path.count == path.count + 1 && self.path.starts(with: path)
        let next = advancing ? self.path.last : nil
        let position = next.map { node.position.playing($0) } ?? node.position
        let boardPath = advancing ? self.path : path
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Your openings").font(.displayTitle)
                Spacer()
                ReferenceLink(side: side, personal: node) { [path] in
                    // Matching games can reach this opening with different draw clocks.
                    let line = try LabLine(start: Position(), moves: path)
                    guard line.board == node.position else { throw LabError.invalid }
                    return try AnalysisBoard(line: line)
                }
                Button("Repertoire", systemImage: "square.stack.3d.up") { repertoire = true }
                    .buttonStyle(DeskButton(primary: true))
                SegmentedChoice(title: "Played as", selection: Binding(
                    get: { side }, set: { side = $0; reset() }
                ), options: [("White", .white), ("Black", .black)])
                    .frame(width: 200)
            }
            HStack(spacing: 18) {
                VStack(spacing: 10) {
                    ChessBoard(position: position, side: side, highlight: boardPath.last, replayPly: boardPath.count) { move in
                        if node.branches.contains(where: { $0.move == move }) { follow(move) }
                        else { message = "No matching games with \(node.position.san(move))." }
                    }
                    HStack {
                        Button("Start", systemImage: "backward.end", action: reset).disabled(path.isEmpty)
                        Button("Back", systemImage: "chevron.left") {
                            if !self.path.isEmpty { self.path.removeLast() }
                            expanded = nil
                            message = nil
                        }.disabled(path.isEmpty).keyboardShortcut("[", modifiers: .command)
                        Spacer()
                        Text(node.reached == 1 ? "1 game here" : "\(node.reached) games here").monospacedDigit()
                    }
                    Text(message ?? (node.ended > 0 ? "\(node.ended) ended here." : "Play a move on the board or choose a reply."))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(alignment: .leading, spacing: 10) {
                    Text(node.notation.isEmpty ? "Starting position" : node.notation.enumerated().map {
                        $0.offset.isMultiple(of: 2) ? "\($0.offset / 2 + 1). \($0.element)" : $0.element
                    }.joined(separator: " ")).font(.headline).lineLimit(2).truncationMode(.head)
                    if !library.showsOpeningNames {
                        HiddenOpening(library: library)
                    } else if let name = node.openingName {
                        Text(name).lineLimit(3)
                    }
                    Text(node.position.turn == side ? "Your moves" : "Opponent replies").font(.system(size: 16, weight: .semibold))
                    Text("Your results    •    Win / Draw / Loss").font(.caption).foregroundStyle(.secondary)
                    if node.branches.isEmpty {
                        EmptyPane(node.reached == 0 ? "No matching games" : "End of line", systemImage: "arrow.triangle.branch",
                            description: Text(path.isEmpty ? "Switch sides or widen the period." : "Go back to try another move."))
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 9) {
                                ForEach(node.branches) { row in
                                    branch(row, total: node.reached - node.ended, ours: node.position.turn == side)
                                }
                            }
                        }.id(path)
                    }
                }.frame(minWidth: 278, maxWidth: 354, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .workspaceDestination(isPresented: $repertoire) {
            RepertoireView(library: library, scope: scope, side: side) { moves in
                reset()
                self.path = moves
                repertoire = false
            }
        }
        .workspaceDestination(item: $selected) { MomentReview(library: library, moment: $0, title: "Openings") }
    }

    private func reset() { path = []; expanded = nil; message = nil }
    private func follow(_ move: Move) { path.append(move); expanded = nil; message = nil }

    private func branch(_ row: OpeningBranch, total: Int, ours: Bool) -> some View {
        let n = row.games.count
        let result = [row.wins, row.draws, row.losses].map { "\(Int((100 * Double($0) / Double(n)).rounded()))%" }
        return VStack(alignment: .leading, spacing: 8) {
            Button { follow(row.move) } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(row.san).font(.system(size: 16, weight: .semibold))
                        Spacer()
                        Text("\(n) of \(total)  ·  \(Int((100 * Double(n) / Double(total)).rounded()))%").monospacedDigit()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    GeometryReader { bounds in
                        HStack(spacing: 0) {
                            ForEach(0..<3, id: \.self) { index in
                                [Desk.mint, .gray, Desk.rose][index]
                                    .frame(width: bounds.size.width * CGFloat([row.wins, row.draws, row.losses][index]) / CGFloat(n))
                            }
                        }.clipShape(Capsule())
                    }.frame(height: 7).accessibilityHidden(true)
                    Text("\(row.wins)W \(result[0])    \(row.draws)D \(result[1])    \(row.losses)L \(result[2])")
                        .font(.caption).monospacedDigit()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("Follow this move")
            if ours {
                Text("\(row.checked) checked  ·  \(row.sound) sound  ·  \(row.misses) missed")
                    .font(.caption).foregroundStyle(.secondary)
                if row.misses >= 3 && row.misses + row.sound >= 10 {
                    Label("Recurring misses", systemImage: "arrow.triangle.2.circlepath").font(.caption.bold())
                }
            }
            Button(expanded == row.move ? "Hide games" : "Show games (\(n))") {
                expanded = expanded == row.move ? nil : row.move
            }.buttonStyle(.link)
            if expanded == row.move {
                ForEach(row.games) { moment in
                    Divider()
                    HStack {
                        Button { selected = moment } label: {
                            VStack(alignment: .leading) {
                                Text("vs. \(moment.item.opponent)").lineLimit(1)
                                Text(moment.item.date + " · " + moment.openingResult(in: library.analyses))
                                    .font(.caption).foregroundStyle(.secondary)
                                if library.showsOpeningNames, let name = moment.item.game.openingName {
                                    Text(name).font(.callout).lineLimit(3)
                                }
                            }
                        }.buttonStyle(.plain).help("Open the original move")
                        Spacer()
                        if ours {
                            ReviewMenu(library: library, exercise: moment.id).labelStyle(.iconOnly).fixedSize()
                        }
                    }
                }
            }
        }
        .padding(11).background(Desk.surface, in: RoundedRectangle(cornerRadius: 6))
    }
}

struct MomentReview: View {
    let library: Library
    let moment: GameMoment
    let title: String
    var beforeMove = false
    @Environment(\.closeWorkspace) private var dismiss

    var body: some View {
        GameReview(item: moment.item, library: library, startPly: beforeMove ? moment.ply : moment.ply + 1, backTitle: title) { dismiss() }
    }
}
