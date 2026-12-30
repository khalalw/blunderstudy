import SwiftUI
import TrainerCore

struct PairLaunch: View {
    let library: Library
    @Binding var training: Bool
    let now: Date
    @Environment(LocalEngine.self) private var engine
    @Environment(\.analysisHold) private var hold
    @AppStorage("episodes.paused") private var paused = false
    @State private var mode = PairMode.mixed
    @State private var delay = 2
    @State private var size = 3

    var body: some View {
        let deck = PairDeck(games: library.games, analyses: library.analyses, practice: library.practice,
                            mode: mode, now: now)
        let count = min(size, deck.items.count)
        VStack(alignment: .leading, spacing: 12) {
            Label("Punish my mistakes", systemImage: "arrow.left.arrow.right").font(.trainingTitle)
            Text("Find what your opponent could have played, or go back one move and prevent it.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Practice", selection: $mode) {
                ForEach(PairMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if mode.together {
                Text("The second board is guided. Only your first attempt counts.").font(.callout)
            } else if mode == .later {
                Stepper("Prevention after \(delay) \(delay == 1 ? "day" : "days")", value: $delay, in: 1...30)
            } else if mode == .mixed {
                Text("Either side can appear in daily practice. Related positions appear at least a day apart.").font(.callout)
            }
            if let problem = library.episodeProblem {
                Text(problem)
                Button("Retry preparation") { library.retryEpisodes() }
            } else {
                HStack {
                    if paused { Text("Preparation paused") }
                    else if engine.url == nil { AnalysisSettingsLink { Text("Connect Stockfish") } }
                    else if library.gameAnalysisActive { Text("Waiting for game analysis") }
                    else if library.nextEpisode(engine: engine, now: now) != nil {
                        if let hold { Text(hold.rawValue) }
                        else { ProgressView().controlSize(.small); Text("Checking both sides…") }
                    } else { Text("\(deck.verified) verified · \(deck.checked) checked") }
                    Spacer()
                    Button(paused ? "Resume" : "Pause") { paused.toggle() }
                        .accessibilityLabel(paused ? "Resume mistake checks" : "Pause mistake checks")
                }.font(.callout).foregroundStyle(.secondary)
            }
            if count > 0 {
                Spacer(minLength: 0)
                SegmentedChoice(title: "Up to", selection: $size,
                                options: [1, 3, 5].map { (String($0), $0) })
                    .labeled
                Button("Practice \(count) \(count == 1 ? "mistake" : "mistakes")") {
                    if library.edit({ $0.startPairs(mode, count: count, delay: delay,
                        games: library.games, analyses: library.analyses) }), library.practice.active != nil {
                        training = true
                    }
                }.buttonStyle(DeskButton(wide: true)).disabled(library.practice.daily != nil)
            } else {
                Text("No eligible positions for this mode. Each role needs a verified consequence and response.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct EpisodeButton: View {
    let library: Library
    let episode: MistakeEpisode
    var attempt: Attempt?
    @State private var open = false
    var body: some View {
        if attempt?.pair?.guided == false && attempt?.pair?.mode.together == true {
            Text("Comparing now reveals the guided exercise.").font(.caption)
        }
        Button("Compare both sides", systemImage: "arrow.left.arrow.right") { open = true }
            .buttonStyle(DeskButton(wide: true))
            .workspaceDestination(isPresented: $open) { EpisodeReplay(library: library, episode: episode, attempt: attempt) }
    }
}

struct EpisodeReplay: View {
    let library: Library
    let episode: MistakeEpisode
    var attempt: Attempt?
    @Environment(\.closeWorkspace) private var dismiss
    @State private var selected = 0
    @State private var step = 1
    @State private var showGame = false

    var body: some View {
        if let item = library.gamesByID[episode.gameID] {
            comparison(item)
                .onAppear {
                    library.edit { $0.sawComparison(episode) }
                    library.revealedSolution(episode.prevent)
                    library.revealedSolution(episode.punish)
                }
                .workspaceDestination(isPresented: $showGame) {
                    if let attempt, let decision = Decision(attempt.exercise, library: library.gamesByID) {
                        PracticeGameReplay(item: item, startPly: decision.ply, backTitle: "Back to comparison")
                    } else {
                        GameReview(item: item, library: library, startPly: episode.ply + 1, backTitle: "Comparison") {
                            showGame = false
                        }
                    }
                }
        } else {
            WorkspaceBackButton { dismiss() }
                .padding(22).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func lines(_ game: Game) -> [(String, [String])] {
        let played = game.moves[episode.ply].uci
        var rows = [("Punishment", [played] + episode.punishment.moves),
                    ("Prevention", episode.prevention.moves)]
        if game.moves.indices.contains(episode.ply + 1) {
            rows.append(("Game reply", [played, game.moves[episode.ply + 1].uci]))
        }
        if let attempt, !attempt.moves.isEmpty {
            rows.append(("Your attempt", (attempt.exercise.isPunishment ? [played] : []) + attempt.moves))
        }
        return rows
    }

    private func comparison(_ item: LibraryGame) -> some View {
        let game = item.game, ply = episode.ply
        let rows = lines(game)
        let current = rows[selected]
        let board = game.positions[ply]
        let flagged = library.practice.pairDisputed(episode.prevent)
        return TrainingLayout(inspectorWidth: 290) {
            LineBoard(position: board, side: attempt?.exercise.isPunishment == true ? game.positions[ply + 1].turn : board.turn,
                      line: current.1, step: $step)
        } inspector: {
            VStack(alignment: .leading, spacing: 12) {
                WorkspaceBackButton(wide: true) { dismiss() }
                Text(episode.exact ? "LOCAL TABLES" : "STOCKFISH ESTIMATE").font(Desk.caption).foregroundStyle(Desk.accent)
                Text(episode.effect.rawValue).font(.title2.bold())
                Text("You played \(game.san[ply]). \(episode.consequence)")
                Picker("Compare", selection: $selected) {
                    ForEach(rows.indices, id: \.self) { i in Text(rows[i].0).tag(i) }
                }.onChange(of: selected) { _, i in
                    step = i == 1 ? 1 : min(2, rows[i].1.count)
                }
                Text(board.replay(Array(current.1.prefix(5)))?.map(\.san).joined(separator: "  ") ?? "")
                    .font(.body.monospacedDigit())
                Text("Game result · \(item.result)").foregroundStyle(.secondary)
                if library.analyses[item.id]?.episode(at: ply)?.id != episode.id {
                    Text("Saved comparison · source analysis has changed.").font(.callout)
                }
                Button("Open game") { showGame = true }.buttonStyle(DeskButton(wide: true))
                Button(flagged ? "Restore comparison" : "Dispute comparison") {
                    library.edit { $0.togglePairDispute(episode) }
                }.buttonStyle(.plain).foregroundStyle(Desk.muted)
            }
        }
    }
}

struct EpisodeProgress: View {
    let library: Library
    let items: [LibraryGame]
    let scope: String
    @State private var selected: MistakeEpisode?
    @Environment(\.closeWorkspace) private var dismiss

    var body: some View {
        let report = EpisodeReport(items: items, analyses: library.analyses, practice: library.practice)
        let ids = Set(items.map(\.id))
        let attempts = library.practice.attempts.filter {
            $0.pair != nil && ids.contains($0.exercise.gameID ?? "") && !library.isDisputed($0.exercise) && !library.practice.pairDisputed($0.exercise)
        }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                WorkspaceBackButton { dismiss() }
                Text("Both sides of a mistake").font(.title2.bold())
                Spacer()
                Text(scope).font(.callout).foregroundStyle(.secondary)
            }
            Text("\(report.screened) of \(report.total) games fully screened · \(report.unpunished) unpunished mistakes in those games")
            HStack(spacing: 20) {
                ForEach(ReplyEffect.allCases, id: \.self) { effect in
                    VStack(alignment: .leading) {
                        Text("\(report.episodes.filter { $0.effect == effect }.count)").font(.title2.monospacedDigit())
                        Text(effect.rawValue).font(.caption)
                    }
                }
            }.deskPanel(12)
            Text("All checked games · \(report.classified) classifiable replies · \(report.withheld) withheld · \(report.disputed) disputed")
                .foregroundStyle(.secondary)
            ForEach([true, false], id: \.self) { attack in
                let rows = attempts.filter { $0.exercise.isPunishment == attack }
                let blind = rows.filter { $0.pair?.blindFirst == true && $0.score != nil }
                let result = blind.isEmpty ? "No graded blind first tries" :
                    "\(blind.filter { $0.score == .sound }.count)/\(blind.count) blind first tries · \(blind.filter { $0.hint != nil }.count) hints"
                let scored = rows.filter { $0.pair?.guided != true }
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(attack ? "Punish" : "Prevent") · \(result)")
                    Text("\(scored.filter { $0.score == nil }.count) ungraded · \(scored.filter { $0.pair?.fromDaily == false }.count) chosen drills · \(scored.filter { $0.pair?.priorView == true }.count) seen before · \(scored.filter { $0.pair?.related == true }.count) related · \(rows.count - scored.count) guided")
                        .foregroundStyle(.secondary)
                }.font(.callout)
            }
            if report.episodes.isEmpty {
                Text("No verified comparisons in this period. Open Choose practice to check availability.").foregroundStyle(.secondary)
                Spacer()
            } else {
                List(report.episodes) { episode in
                    Button { selected = episode } label: {
                        HStack {
                            Text(episode.effect.rawValue).frame(width: 132, alignment: .leading)
                            Text(episode.consequence).lineLimit(2)
                            Spacer()
                            Image(systemName: "chevron.right")
                        }.contentShape(Rectangle()).padding(.vertical, 6)
                    }.buttonStyle(.plain)
                }
            }
        }.padding(24)
            .workspaceDestination(item: $selected) { EpisodeReplay(library: library, episode: $0) }
    }
}
