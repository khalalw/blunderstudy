import SwiftUI
import TrainerCore

struct LabProgress: View {
    let book: LabBook
    @State private var mode = LabMode.play
    @State private var estimated = false
    @State private var pool = ""
    @State private var reviewing: LabRun?

    var body: some View {
        let history = book.history.filter {
            $0.preferences.mode == mode && $0.estimated == estimated && (pool.isEmpty || $0.seed.source.pool == pool)
        }
        let runs = history.filter { $0.selection != .retry }
        ReportScroll {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("Endgame Lab").font(.displayTitle)
                    Spacer()
                    Picker("Mode", selection: $mode) {
                        ForEach(LabMode.allCases, id: \.self) { Text($0.rawValue) }
                    }.deskSegments().labelsHidden().frame(width: 176)
                }
                HStack {
                    Picker("Source", selection: $pool) {
                        Text("All sources").tag("")
                        Text("My games").tag("personal")
                        Text("Studies").tag("study")
                        Text("References").tag("reference")
                    }.labelsHidden().fixedSize()
                    Spacer()
                    Picker("Evidence", selection: $estimated) {
                        Text("Exact").tag(false)
                        Text("Includes estimates").tag(true)
                    }.deskSegments().labelsHidden().frame(width: 250)
                }
                if history.isEmpty {
                    EmptyPane("No attempts in this view", systemImage: "flag.checkered",
                        description: Text("Start an ending in Choose practice → Endgame Lab or change the filters above."))
                } else {
                    results(runs)
                    let recalls = runs.compactMap(\.recall)
                    let related = runs.filter { $0.selection == .leadIn || $0.selection == .defense }
                    let fresh = runs.filter { $0.selection == .unfamiliar }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Practice stages").font(.headline)
                        stageRow("First move on due reviews", recalls)
                        stageRow("Earlier starts", attempts(related.filter { $0.selection == .leadIn }))
                        stageRow("Different defenses", attempts(related.filter(\.varied)))
                        stageRow("First tries on unfamiliar positions", attempts(fresh))
                        Text("Due recall measures one decision. Other stages require reaching the goal without a slip. A hint counts as a miss. Forced repeats stay out of different defenses.")
                            .foregroundStyle(Desk.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }.monospacedDigit().deskPanel(20)
                    Text("Assisted \(runs.filter(\.assisted).count)  ·  Lessons \(runs.filter(\.lessonCompleted).count)  ·  Unfinished \(runs.filter(\.incomplete).count)  ·  Uncertain \(runs.filter(\.uncertain).count)  ·  Retries \(history.count - runs.count)")
                        .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                    Text("Practice history").font(.headline)
                    LazyVStack(spacing: 0) {
                        ForEach(history.reversed()) { run in
                            Button {
                                reviewing = run
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(run.stage + " · " + run.seed.source.label).lineLimit(1)
                                        Text(run.started.formatted(date: .abbreviated, time: .shortened) +
                                             " · " + run.preferences.difficulty.rawValue)
                                            .font(.callout).foregroundStyle(Desk.muted)
                                    }
                                    Spacer()
                                    Text(run.finishTitle)
                                    Image(systemName: "chevron.right").foregroundStyle(Desk.muted)
                                }.padding(.vertical, 10).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
            }.padding(26).frame(maxWidth: 880)
        }.frame(maxWidth: .infinity)
        .workspaceDestination(item: $reviewing) { run in
            LabHistoryReplay(run: run)
        }
    }

    private func results(_ runs: [LabRun]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Completed attempts").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 12) {
                GridRow {
                    Text("Opponent")
                    Text("Converted").gridColumnAlignment(.trailing)
                    Text("Held").gridColumnAlignment(.trailing)
                    Text("Recovered").gridColumnAlignment(.trailing)
                }.font(Desk.caption).foregroundStyle(Desk.muted)
                Divider()
                ForEach(LabDifficulty.allCases, id: \.self) { strength in
                    let games = runs.filter { $0.preferences.difficulty == strength && $0.countedResult }
                    GridRow {
                        Text(strength.rawValue)
                        Text(ratio(games.filter { $0.seed.goal == .win }.map(\.reachedGoal)))
                        Text(ratio(games.filter { $0.seed.goal == .draw }.map(\.reachedGoal)))
                        Text("\(games.filter(\.recovered).count)")
                    }
                }
            }
            Text("Clear, unassisted attempts include missed objectives. Recovered games reached the goal after an earlier slip.")
                .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
        }.monospacedDigit().deskPanel(20)
    }

    private func stageRow(_ title: String, _ scores: [Bool]) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(ratio(scores)).fontWeight(.medium)
        }.accessibilityElement(children: .combine)
    }

    private func attempts(_ runs: [LabRun]) -> [Bool] {
        runs.compactMap { run in
            if run.assisted { return false }
            guard !run.uncertain, !run.incomplete else { return nil }
            return run.firstMiss == nil && (run.reachedGoal || run.lessonCompleted)
        }
    }

    private func ratio(_ scores: [Bool]) -> String {
        scores.isEmpty ? "—" : "\(scores.filter { $0 }.count) / \(scores.count)"
    }
}

private struct LabHistoryReplay: View {
    let run: LabRun
    @Environment(Library.self) private var library
    @Environment(\.closeWorkspace) private var dismiss
    @State private var reviewing: Int?

    var body: some View {
        let ply = reviewing ?? run.reviewPly
        let board = run.line.boards[ply]
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                WorkspaceBackButton { dismiss() }
                Text(run.stage + " · " + run.seed.source.label).font(.headline).lineLimit(1)
                Spacer()
            }
            ChessBoard(position: board, side: run.side,
                       highlight: ply > run.start ? run.line.moves[ply - 1] : nil, replayPly: ply, inspectPieces: true)
            HStack {
                Button("Previous move") { reviewing = ply - 1 }.keyboardShortcut(.leftArrow, modifiers: []).disabled(ply == run.start)
                Text("\(ply - run.start) / \(run.ply - run.start)").monospacedDigit()
                Button("Next move") { reviewing = ply + 1 }.keyboardShortcut(.rightArrow, modifiers: []).disabled(ply == run.ply)
            }
            if let miss = run.firstMiss, ply == miss.ply || ply == miss.ply + 1 {
                let before = run.line.boards[miss.ply]
                Text(run.consequence(miss))
                if let best = miss.best.flatMap(before.parse) {
                    Text("\(miss.exact ? "Tablebase" : "Stockfish estimate") · Try \(before.san(best))").foregroundStyle(Desk.accent)
                }
            } else {
                Text(run.seed.goal == .win ? "Convert the win" : "Hold a draw or better")
                Text(run.assisted ? "Hint used" : run.uncertain ? "Some moves ungraded" : run.preferences.mode.rawValue)
                    .foregroundStyle(Desk.muted)
            }
        }.padding(22).background(Desk.base)
        .onChange(of: ply, initial: true) { _, value in
            library.sawLabBoard(board, source: run.seed.source, screen: .history, ply: value, run: run.id)
        }
    }
}
