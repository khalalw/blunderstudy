import SwiftUI
import TrainerCore

struct MomentView: View {
    let library: Library
    let item: LibraryGame
    let ply: Int
    let go: (Int) -> Void
    @Binding var line: [String]?
    @Binding var step: Int
    @Environment(LocalEngine.self) private var engine
    @State private var pending: [Int] = []
    @State private var problem: String?
    @State private var browsing = true
    @State private var filter = Filter.all
    private enum Filter { case all, narrow, center }

    private var game: Game { item.game }
    private func select(_ index: Int) {
        go(index + 1)
        line = [game.moves[index].uci]
        step = 0
        browsing = false
    }

    var body: some View {
        let report = MomentReport(item: item, analysis: library.analyses[item.id])
        let ordered = filter == .all ? report.plies : filter == .center ? report.centers : report.narrow
        let missing = (filter == .center ? report.centers : report.plies).filter { report.studies[$0] == nil }
        VStack(alignment: .leading, spacing: 12) {
            if !pending.isEmpty {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Comparing · \(pending.count) left")
                    Spacer()
                    Button("Stop") { pending = [] }
                }
            } else if !missing.isEmpty {
                if engine.url != nil {
                    Button("Compare remaining turns (\(missing.count))") { pending = missing }
                        .buttonStyle(DeskButton(wide: true))
                } else {
                    AnalysisSettingsLink { Text("Connect Stockfish to compare moves") }
                }
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.secondary) }
            if !browsing && report.plies.contains(ply - 1) {
                WorkspaceBackButton("All decisions", wide: true, escape: false) { browsing = true; line = nil }
                ScrollView {
                    detail(ply - 1, report: report)
                }
            } else {
                SegmentedChoice(title: "Decisions", selection: $filter,
                                options: [
                                    ("All", .all),
                                    ("Narrow \(report.narrow.count)", .narrow),
                                    ("Center \(report.centers.count)", .center)
                                ])
                Text(filter == .center ? "Compare plans while the pawns are in contact. Several moves may work." :
                    "Narrow means every other move checked was costly, even if you played well. See Key moments for swings in the game.")
                    .font(.callout).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
                if ordered.isEmpty {
                    Text(filter == .center ? "No central pawn choices here." : filter == .narrow ?
                        "No narrow choices found in \(report.studies.count) checked turns." :
                        "No discretionary turns outside tablebase coverage.").foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(ordered, id: \.self) { index in
                            let study = report.studies[index]
                            let center = report.centers.contains(index)
                            Button { select(index) } label: {
                                HStack(spacing: 9) {
                                    Text("\(index / 2 + 1)\(item.side == .white ? "." : "…")").monospacedDigit()
                                        .frame(width: 34, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(study?.finding.rawValue ?? "Compare moves")
                                            .fontWeight(.medium)
                                        if center { Text("Center tension").font(.caption).foregroundStyle(Desk.muted) }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption)
                                }
                                .padding(9).background(study?.finding == .narrow ? Desk.accent.opacity(0.10) : Desk.inset,
                                                       in: RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .task(id: pending.first) {
            guard let index = pending.first else { return }
            problem = nil
            do {
                try await library.checkMoment(.game(item.id, index), using: engine)
                try Task.checkCancellation()
                if pending.first == index { pending.removeFirst() }
            } catch {
                if !Task.isCancelled {
                    problem = error is CancellationError ? "Game updated. Try again." : error.localizedDescription
                    pending = []
                }
            }
        }
    }

    @ViewBuilder private func detail(_ index: Int, report: MomentReport) -> some View {
        let board = game.positions[index]
        VStack(alignment: .leading, spacing: 12) {
            Text("Move \(index / 2 + 1) · \(item.side.rawValue.capitalized)").font(.headline)
            if report.studies[index]?.choices.isEmpty != false, let center = CenterChoice(board) {
                Text("Take, push or wait?").font(.title3.bold())
                Text("Compare the pawn structure after each move.").foregroundStyle(.secondary)
                ForEach(center.captures + center.pushes, id: \.uci) { move in
                    Button {
                        line = [move.uci]
                        step = 1
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(board.san(move)).bold()
                            Text(center.explain(move, on: board) ?? "").font(.callout)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(QuietButton())
                }
            }
            if let study = report.studies[index] {
                MomentEvidence(board: board, study: study) { line = $0; step = 1 }
            } else if pending.isEmpty, engine.url != nil {
                Button("Compare this turn") { pending = [index] }.buttonStyle(DeskButton(primary: true, wide: true))
            }
            Divider()
            Button("Played · \(game.san[index])") { line = [game.moves[index].uci]; step = 1 }
            if let comparison = report.comparison(at: index) {
                Text(comparison).foregroundStyle(.secondary).font(.callout)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MomentEvidence: View {
    let board: Position
    let study: MomentStudy
    let show: ([String]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(study.finding.rawValue).font(.headline)
            if study.choices.isEmpty {
                Text("The searches didn’t establish a comparison.").foregroundStyle(.secondary)
            } else {
                Text(study.finding == .narrow ?
                    "Each alternative checked by \(study.engine) lost over 10 points in both searches. Other moves may exist." :
                    "Based on the moves checked by \(study.engine).").font(.caption).foregroundStyle(.secondary)
                if CenterChoice(board) != nil { Text("Compare the pawn structures").font(.callout.bold()) }
                ForEach(study.choices.indices, id: \.self) { index in
                    let choice = study.choices[index]
                    let label = choice.grade == .sound ? "Sound" : choice.grade == .miss ? "Costly" : "Unclear"
                    if let frames = board.replay(Array(choice.playedLine.prefix(4))) {
                        Button { show(choice.playedLine) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(label).font(Desk.caption)
                                    if choice.grade == .miss, let loss = choice.scores?.loss {
                                        Text("−\(loss, specifier: "%.1f") pts").font(.caption)
                                    }
                                    Spacer()
                                    Image(systemName: "play.fill").font(.caption).foregroundStyle(Desk.accent)
                                }
                                Text(frames.map(\.san).joined(separator: "  ")).font(.callout.monospaced())
                                if let move = frames.first?.move, let explanation = CenterChoice(board)?.explain(move, on: board) {
                                    Text(explanation).font(.callout).foregroundStyle(.secondary)
                                }
                            }.padding(9).background(Desk.inset, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                let depth = study.forcingDepth(on: board)
                if depth > 0 {
                    Text("Both searches start with \(depth) forcing half-move\(depth == 1 ? "" : "s").")
                        .font(.caption).foregroundStyle(Desk.muted)
                }
                Text("Points show estimated loss in expected score. Other moves can work too.")
                    .font(.caption).foregroundStyle(Desk.muted)
            }
        }
    }
}
