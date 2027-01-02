import SwiftUI
import TrainerCore

struct MixedLaunch: View {
    let library: Library
    let now: Date
    let start: () -> Void
    @Environment(LocalEngine.self) private var engine
    @Environment(\.analysisHold) private var hold
    @AppStorage("mixed.paused") private var paused = false
    @AppStorage("mixed.count") private var count = 5
    @AppStorage("mixed.mode") private var mode = DecisionMode.practical

    var body: some View {
        let deck = MixedDeck(games: library.games, analyses: library.analyses, practice: library.practice, now: now, mode: mode)
        let size = min(count, deck.items.count)
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("Mixed decisions", systemImage: "shuffle").font(.trainingTitle)
                Spacer()
                Text("\(deck.items.count) ready").foregroundStyle(Desk.accent).monospacedDigit()
            }
            SegmentedChoice(title: "Decision training", selection: $mode,
                            options: DecisionMode.allCases.map { ($0.rawValue, $0) })
            Text(mode == .practical ? "Play as you would in a game. Several moves may work." :
                    "Find the one clearly superior move in each position.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if library.games.isEmpty {
                Text("Import completed games and analyze your moves to get started.").foregroundStyle(.secondary)
            } else if let problem = library.mixedProblem {
                Text(problem).font(.callout)
                Button("Retry preparation") { library.retryMixed() }
            } else if engine.url == nil {
                AnalysisSettingsLink { Text("Connect Stockfish to check more positions") }
            } else if !library.temporary {
                HStack(spacing: 8) {
                    if paused {
                        Text("Preparation paused")
                    } else if library.gameAnalysisActive {
                        Text("Waiting for game analysis")
                    } else if let hold, hold != .unknown {
                        Text(hold.rawValue)
                    } else if library.nextMixed(engine: engine, now: now) != nil {
                        ProgressView().controlSize(.small)
                        Text("Checking positions locally")
                    } else if size == 0 {
                        Text("No qualifying positions yet. Analyze completed games to find new decisions.")
                    } else {
                        Text("Local checks complete")
                    }
                    Spacer()
                    Button(paused ? "Resume" : "Pause") { paused.toggle() }
                        .buttonStyle(QuietButton())
                        .accessibilityLabel(paused ? "Resume mixed preparation" : "Pause mixed preparation")
                }.font(.callout).foregroundStyle(.secondary)
            }
            if deck.checked > 0 {
                Text("\(deck.qualified) of \(deck.checked) checked positions qualified" +
                     (mode == .practical ? " · \(deck.several) with several sound moves" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if size > 0 {
                SegmentedChoice(title: "Up to", selection: $count,
                                options: [3, 5, 10].map { (String($0), $0) })
                    .labeled
                Button(size == 1 ? "Play 1 decision" : "Play \(size) decisions") {
                    let current = MixedDeck(games: library.games, analyses: library.analyses, practice: library.practice, mode: mode)
                    if library.edit({ $0.startMixed(current, count: count) }), library.practice.active?.mixed != nil {
                        start()
                    }
                }.buttonStyle(DeskButton(primary: true, wide: true)).keyboardShortcut(.defaultAction)
                    .disabled(library.practice.hasSavedSession)
            }
        }
    }
}

struct MixedFeedback: View {
    let proof: MixedProof
    let board: Position
    let show: ([String]) -> Void

    var body: some View {
        let examples = proof.examples
        Divider()
        VStack(alignment: .leading, spacing: 9) {
            Text(proof.kind.rawValue).font(.headline)
            Text(proof.exact && proof.kind == .plans ? "Several moves preserve the result. Compare them with a move that gives it up." : proof.kind.explanation).font(.callout).foregroundStyle(.secondary)
            ForEach(examples.indices, id: \.self) { index in
                let example = examples[index]
                if let steps = board.replay(Array(example.playedLine.prefix(2))), let first = steps.first {
                    let caption = example.grade == .miss ? "Falls short" :
                        (proof.exact ? "Keeps result" : proof.kind == .plans || proof.kind == .improvement ? board.activity(first.move) ?? "Sound" : "Sound")
                    Button { show(example.playedLine) } label: {
                        HStack {
                            Text(steps.map(\.san).joined(separator: "  ")).fontWeight(.semibold)
                            Spacer()
                            Text(caption).font(.caption).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").imageScale(.small)
                        }
                        .padding(9).background(Desk.inset, in: RoundedRectangle(cornerRadius: 5))
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}

struct MixedSummary: View {
    let attempts: [Attempt]
    var body: some View {
        let blind = attempts.filter { $0.mixed?.first == true && $0.hint == nil && $0.score != nil }
        let sound = blind.filter { $0.score == .sound }.count
        VStack(alignment: .leading, spacing: 8) {
            Text(attempts.count == 1 ? "1 decision reviewed" : "\(attempts.count) decisions reviewed").font(.title3.bold())
            if blind.count == 1 {
                Text(sound == 1 ? "First attempt was sound." : "First attempt was a miss.")
            } else if !blind.isEmpty {
                Text("\(sound) of \(blind.count) first attempts were sound.")
            }
            Text("Hints, repeats and ungraded moves stay outside this count. See Mixed results in Practice history.")
                .foregroundStyle(.secondary)
        }
    }
}

struct MixedResults: View {
    let library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var selection: MaterialPool?
    @AppStorage("mixed.mode") private var mode = DecisionMode.practical

    var body: some View {
        let games = Set(library.practice.attempts.filter { $0.mixed != nil }.compactMap { $0.exercise.gameID })
        let pools = Set(library.games.filter { games.contains($0.id) }.map(MaterialPool.init)).sorted { $0.label < $1.label }
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Mixed results").font(.displayTitle)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let pool = selection ?? pools.first {
                let report = MixedReport(games: library.games, analyses: library.analyses, practice: library.practice,
                                         pool: pool, mode: mode)
                SegmentedChoice(title: "Training", selection: $mode,
                                options: DecisionMode.allCases.map { ($0.rawValue, $0) })
                    .labeled
                Picker("Game pool", selection: Binding(get: { pool }, set: { selection = $0 })) {
                    ForEach(pools, id: \.self) { Text($0.label).tag($0) }
                }
                Text("\(report.screened) screened  ·  Original moves in qualifying positions").foregroundStyle(.secondary)
                Text("\(report.originalSound) sound    \(report.originalMiss) missed    \(report.recognized) recognized    \(report.flagged) flagged")
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 11) {
                    GridRow {
                        Text("Decision")
                        Text("Qualified")
                        Text("Sound / first")
                        Text("Alternatives")
                        Text("Excluded")
                    }.font(.headline)
                    Divider()
                    ForEach(report.rows, id: \.kind) { row in
                        GridRow {
                            Text(row.kind.rawValue)
                            Text("\(row.verified)")
                            Text(row.graded == 0 ? "—" : "\(row.sound) / \(row.graded)").foregroundStyle(Desk.accent)
                            Text("\(row.alternatives)")
                            Text("\(row.excluded)")
                        }
                    }
                }.monospacedDigit().deskPanel()
                Text("First attempts exclude known positions, hints, disputes and unresolved checks. Alternatives are sound moves that differ from the example. These counts describe practice only.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(26).frame(width: 660).background(Desk.base)
    }
}
