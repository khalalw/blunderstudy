import SwiftUI
import TrainerCore

struct PuzzleCard: View {
    let library: Library
    let now: Date
    let start: (Int, Bool) -> Void
    @State private var deck: PersonalPuzzles?
    @Environment(LocalEngine.self) private var engine
    @Environment(\.analysisHold) private var hold
    @AppStorage("puzzles.paused") private var paused = false
    @AppStorage("personalPuzzleCount") private var count = 5
    @AppStorage("combinationsOnly") private var combinationsOnly = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Label("Personal puzzles", systemImage: "puzzlepiece.extension").font(.trainingTitle)
                Spacer()
                if let deck, deck.combinationsOnly == combinationsOnly {
                    Text("\(deck.ready) ready").font(.callout.bold()).monospacedDigit()
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .foregroundStyle(Desk.accent)
                }
            }
            Text("One clear move at each turn, including in combinations.")
                .foregroundStyle(.secondary)
            Toggle("Multi-move puzzles only", isOn: $combinationsOnly).toggleStyle(.checkbox)
            if let deck, deck.combinationsOnly == combinationsOnly {
                if deck.ready > 0 {
                    let repeats = deck.ready - deck.fresh - deck.due
                    Text("\(deck.fresh) new  ·  \(deck.due) due  ·  \(repeats) repeats")
                        .foregroundStyle(.secondary).monospacedDigit()
                    Text("One puzzle per game. Due reviews come first.")
                        .font(.callout).foregroundStyle(.secondary)
                } else if library.games.isEmpty {
                    Text("Import completed games and analyze your moves to get started.").foregroundStyle(.secondary)
                } else if combinationsOnly {
                    Text("No combinations are ready yet. Turn off the filter to include single moves.")
                } else {
                    Text("Stockfish checks your misses for other good moves. Positions with alternatives stay in game review.")
                    if !library.gameAnalysisActive {
                        Text("You can manage analysis in Games.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            } else {
                ProgressView("Checking saved games…").controlSize(.small)
            }
            if let problem = library.puzzleProblem {
                Text(problem).font(.callout)
                Button("Retry puzzle checks") { library.retryPuzzles() }
            } else if engine.url == nil {
                AnalysisSettingsLink { Text("Connect Stockfish to check solutions") }
            } else if paused || library.gameAnalysisActive || library.nextPuzzle(engine: engine, now: now) != nil {
                HStack {
                    if paused { Text("Puzzle checks paused") }
                    else if library.gameAnalysisActive { Text("Waiting for game analysis") }
                    else { Text(hold?.rawValue ?? "Checking for a single solution…") }
                    Spacer()
                    Button(paused ? "Resume" : "Pause") { paused.toggle() }
                        .buttonStyle(QuietButton())
                        .accessibilityLabel(paused ? "Resume puzzle checks" : "Pause puzzle checks")
                }.font(.callout).foregroundStyle(.secondary)
            }
            if library.needsPracticeTables {
                Text("Some positions need the local endgame tables.").font(.callout).foregroundStyle(.secondary)
            }
            if let deck, deck.combinationsOnly == combinationsOnly, deck.ready > 0 {
                HStack {
                    Picker("Set size", selection: $count) {
                        ForEach([3, 5, 10], id: \.self) { Text("Up to \($0)").tag($0) }
                    }.labelsHidden().fixedSize()
                    Button("Start puzzle set (\(min(count, deck.items.count)))") {
                        start(count, combinationsOnly)
                    }
                    .buttonStyle(DeskButton(wide: true)).disabled(library.busy != nil || library.practice.daily != nil)
                }
            }
        }
        .task(id: "\(library.changeNumber)-\(now.timeIntervalSince1970)-\(combinationsOnly)") {
            let result = await library.personalPuzzles(now: .now, combinationsOnly: combinationsOnly)
            if !Task.isCancelled { deck = result }
        }
    }
}
