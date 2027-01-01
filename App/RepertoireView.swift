import SwiftUI
import TrainerCore

struct RepertoireView: View {
    let library: Library
    let scope: ReportScope
    let side: BoardPerspective
    let explore: ([Move]) -> Void
    @Environment(\.closeWorkspace) private var dismiss
    @Environment(\.isEnabled) private var enabled
    @State private var coverage: OpeningCoverage?
    @State private var matches = [OpeningID: [OpeningChapters.Match]]()
    @State private var selected: OpeningID?
    @State private var prepared = false
    @State private var gaps = [OpeningEntry]()
    @State private var review: GameMoment?
    @State private var gapReview = false
    @State private var run = [OpeningEntry]()
    @State private var note: String?

    var body: some View {
        Group {
            if let current = run.first {
                RecallView(library: library, entry: current, remaining: run.count,
                           next: { run.removeFirst() }, end: { run = [] }).id(current.id)
            } else if let coverage {
                browser(coverage)
            } else {
                ProgressView("Finding opening positions…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topLeading) { WorkspaceBackButton { dismiss() }.padding(18) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Desk.base)
        .workspaceDestination(item: $review) { MomentReview(library: library, moment: $0, title: "Repertoire", beforeMove: true) }
        .task(id: enabled ? library.changeNumber : nil) {
            guard enabled else { return }
            let games = library.games, analyses = library.analyses, practice = library.practice
            let sources = library.gamesByID, hidden = library.hiddenLabBoards
            let task = Task.detached(priority: .userInitiated) { [scope, side] in
                let data = OpeningCoverage(games: games, analyses: analyses, practice: practice,
                                           pool: scope.pool, side: side, days: scope.days == 0 ? nil : scope.days)
                let chapters = try? OpeningChapters(entries: data.entries, studies: practice.studies, games: sources,
                                                    side: side, pool: scope.pool, hidden: hidden)
                let gaps = data.rankedGaps(hidden: hidden)
                return (data, chapters, gaps)
            }
            let updated = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            coverage = updated.0
            matches = updated.1?.matches ?? [:]
            gaps = updated.2
        }
    }

    private func browser(_ data: OpeningCoverage) -> some View {
        let hidden = library.hiddenLabBoards
        let entries = hidden.isEmpty ? data.entries : data.entries.filter { !$0.overlaps(hidden) }
        let ranked = gaps.filter { !$0.overlaps(hidden) }
        let rows = prepared ? entries.filter { $0.prepared != nil } : ranked
        let biggest = ranked.first { entry in
            entry.drill != nil && matches[entry.id]?.contains(where: { !$0.replies.isEmpty }) != true
        }
        let current = rows.first { $0.id == selected } ?? rows.first
        let count = entries.filter { $0.prepared != nil }.count
        let due = data.due().filter { !$0.overlaps(hidden) }
        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                WorkspaceBackButton { dismiss() }
                Text("Repertoire").font(.displayTitle)
                Text("as \(side.rawValue.capitalized)").foregroundStyle(.secondary)
                Spacer()
                StudyLink(library: library, side: side, repertoire: true, label: "Edit lines")
                Button("Drill due (\(due.count))") { run = due.shuffled() }
                    .buttonStyle(DeskButton(primary: true)).disabled(due.isEmpty)
            }
            HStack(spacing: 18) {
                if let current {
                    PreparationBoard(library: library, entry: current, matches: matches[current.id] ?? [], explore: explore) { move in
                        if library.edit({ $0.prepare(move, for: current) }) {
                            gapReview = false
                            note = move.map {
                                let suffix = current.drill == nil ? "Review only" : "Ready in Drill due"
                                return "Saved \(current.position.san($0)) · \(suffix)"
                            } ?? "Response removed"
                        }
                    }.id(current.id)
                } else {
                    EmptyPane(prepared ? "No saved responses" : "No gaps in this selection",
                        systemImage: "square.stack.3d.up",
                        description: Text(prepared ? "Select a gap and play your response." : "Try another side or a wider period."))
                }
                VStack(alignment: .leading, spacing: 10) {
                    SegmentedChoice(title: "Coverage", selection: $prepared,
                                    options: [("Gaps \(entries.count - count)", false), ("Prepared \(count)", true)])
                        .onChange(of: prepared) { selected = nil; note = nil; gapReview = false }
                    if !prepared, let biggest, !gapReview {
                        Button("Review my biggest gap", systemImage: "scope") {
                            selected = biggest.id
                            gapReview = true
                            note = "Play a response on the board. Save it to practice this position in Drill due."
                        }
                        .buttonStyle(DeskButton(primary: due.isEmpty, wide: true))
                        .help("Among eligible positions outside saved lines, each verified miss counts as two extra games.")
                    }
                    let problems = current?.visibleProblems(hidden: hidden) ?? []
                    if library.showsOpeningNames, problems.count >= 2, let next = problems.first {
                        Button("After the opening · misses in \(problems.count) games") { review = next }
                            .buttonStyle(.link)
                            .help("Review the first miss in your first three decisions after the opening in a game with this position.")
                    }
                    if let current, current.prepared != nil, current.drill != nil {
                        PreparationLink(library: library, target: .response(current.id), side: side, pool: scope.pool)
                    }
                    Text(note ?? (prepared ? "Review a saved response or play the next decision." :
                        "Ranked by games and verified misses. The book marks a saved line."))
                        .font(.callout).foregroundStyle(note == nil ? Color.secondary : Desk.accent)
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(rows) { row in
                                Button {
                                    selected = row.id
                                    gapReview = false
                                    note = nil
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(row.notation).lineLimit(2).truncationMode(.head).font(.body.monospaced())
                                        HStack {
                                            Text("\(row.games.count) \(row.games.count == 1 ? "game" : "games")")
                                            if row.misses > 0 {
                                                Text(Desk.count(row.misses, "miss", plural: "misses"))
                                            }
                                            if matches[row.id] != nil {
                                                Image(systemName: "book.closed.fill").foregroundStyle(Desk.accent)
                                                    .accessibilityLabel("In repertoire lines").help("In repertoire lines")
                                            }
                                            Spacer()
                                            if let move = row.prepared {
                                                Text(row.position.san(move)).bold()
                                                Text(row.drill == nil ? "Review only" :
                                                    row.ready(at: .now) ? "Due" : row.due?.formatted(date: .abbreviated, time: .omitted) ?? "")
                                            }
                                        }.font(.callout).foregroundStyle(.secondary)
                                    }.padding(10).background(row.id == current?.id ? Desk.accent.opacity(0.16) : Desk.surface)
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityAddTraits(row.id == current?.id ? .isSelected : [])
                            }
                        }
                    }
                }.frame(width: 304)
            }
        }.padding(18)
    }
}

private struct PreparationBoard: View {
    let library: Library
    let entry: OpeningEntry
    let matches: [OpeningChapters.Match]
    let explore: ([Move]) -> Void
    let save: (Move?) -> Void
    @State private var choice: Move?
    @State private var selected: OpeningChapters.Match?

    var body: some View {
        VStack(spacing: 8) {
            ChessBoard(position: choice.map { entry.position.playing($0) } ?? entry.position, side: entry.position.turn,
                       highlight: choice ?? entry.example.item.game.moves[entry.example.ply - 1],
                       replayPly: choice == nil ? 0 : 1, play: choice == nil ? { choice = $0 } : nil)
            if let match = matches.first(where: { $0 == selected }) ?? matches.first,
               let study = chapter(match), library.canBrowse(study) {
                chapterLinks(match, study: study)
            } else {
                Text(entry.drill == nil ? "Drills require an eligible completed game." :
                        "Play a reply to save for recall. Stockfish checks quality during drills.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("Explore line") { explore(entry.path) }
                StudyLink(library: library, side: entry.position.turn, label: "New chapter",
                          prepare: { try entry.makeChapter(adding: choice) })
                    .help("Keep this game's move order and reply in a linked chapter. Drill answers stay separate.")
                Spacer()
                if choice != nil {
                    Button("Undo") { choice = nil }
                } else if let current = entry.prepared {
                    Button("Remove \(entry.position.san(current))") { save(nil) }
                }
                Button(choice.map { "Save \(entry.position.san($0))" } ?? "Save response") {
                    save(choice)
                    choice = nil
                }.buttonStyle(DeskButton(primary: true)).disabled(choice == nil || choice == entry.prepared)
            }
        }.frame(maxWidth: .infinity)
    }

    private func chapter(_ match: OpeningChapters.Match) -> Study? {
        library.practice.studies.first { $0.id == match.studyID }
    }

    private func chapterLinks(_ match: OpeningChapters.Match, study: Study) -> some View {
        HStack {
            Picker("Chapter", selection: Binding(get: { match }, set: { selected = $0; choice = nil })) {
                ForEach(matches, id: \.self) { line in
                    if let source = chapter(line) {
                        Text("\(source.title) · \(line.notation)").lineLimit(1).tag(line)
                    }
                }
            }
            .labelsHidden().help("\(study.title) · \(match.notation)")
            if let first = match.replies.first {
                if match.replies.count == 1 {
                    Button("Try \(entry.position.san(first))") { choice = first }
                } else {
                    Menu("Try reply") {
                        ForEach(match.replies, id: \.self) { move in
                            Button(entry.position.san(move)) { choice = move }
                        }
                    }.fixedSize()
                }
            }
            StudyLink(library: library, seed: study, side: entry.position.turn, resumePath: match.path, label: "Open line")
        }
    }
}

private struct RecallView: View {
    let library: Library
    let entry: OpeningEntry
    let remaining: Int
    let next: () -> Void
    let end: () -> Void
    @Environment(LocalEngine.self) private var engine
    @Environment(\.trainingBoard) private var trainingBoard
    @State private var turnID = UUID()
    @State private var played: Move?
    @State private var error: String?
    @State private var quality: String?
    @State private var confirming = false

    var body: some View {
        let board = entry.drill?.position ?? entry.position
        let action: ((Move) -> Void)? = played == nil ? { submit($0) } : nil
        let visible = played.map { board.playing($0) } ?? board
        let physical = TrainingTurn(id: turnID.uuidString, position: visible,
                                    phase: played == nil ? .answer : .feedback, play: action)
        TrainingLayout(inspectorWidth: 268, physical: physical) {
            ChessBoard(position: visible, side: board.turn, highlight: played,
                       replayPly: played == nil ? 0 : 1, play: action)
        } inspector: {
            VStack(alignment: .leading, spacing: 16) {
                Text("\(remaining) remaining").foregroundStyle(.secondary)
                if let played, let saved = entry.prepared {
                    Text(played == saved ? "Line recalled" : "Different move").font(.system(size: 19, weight: .semibold))
                    Text("You played \(board.san(played)) · Saved \(board.san(saved))")
                    Text(quality ?? "Checking with Stockfish…").foregroundStyle(.secondary)
                    if saved != played { Text("The saved response returns tomorrow.").font(.callout) }
                    ThreatControls()
                    Button(remaining == 1 ? "Done" : "Next", action: next)
                        .buttonStyle(DeskButton(primary: true, wide: true)).keyboardShortcut(.defaultAction)
                } else {
                    TurnHeading(turn: board.turn)
                    Text("Play your prepared move.")
                    if let error { Text(error) }
                }
                if played == nil || remaining > 1 {
                    FinishSessionButton { confirming = true }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .threatReview(visible, previous: board, access: played == nil ? .hidden : .review)
        .practiceKey(.escape, when: played != nil && remaining == 1, action: end)
        .confirmSessionEnd(isPresented: $confirming, finish: end)
        .task(id: played) { await checkQuality() }
    }

    private func checkQuality() async {
        guard let played, let row = entry.drill else { return }
        let grade: Assessment.Grade?
        if played == row.item.game.moves[row.ply], let known = row.grade(in: library.analyses) {
            grade = known
        } else if engine.url != nil {
            do {
                let result = try await engine.evaluate(position: row.position, initial: row.item.game.positions[0].fen,
                    prefix: row.item.game.moves.prefix(row.ply).map(\.uci), move: played)
                guard !Task.isCancelled else { return }
                grade = result.stable ? result.grade : nil
            } catch { grade = nil }
        } else { grade = nil }
        switch grade {
        case .sound: quality = played == entry.prepared ? "Stockfish finds this sound." : "Sound alternative."
        case .miss: quality = "Stockfish finds a stronger move."
        case nil: quality = "Move quality unverified."
        }
    }

    private func submit(_ move: Move) {
        guard played == nil, let row = entry.drill, !library.isDisputed(row.id),
              library.games.contains(where: { $0.id == row.item.id }) else { return }
        var recorded = false
        if library.edit({ recorded = $0.recall(move, for: entry, context: trainingBoard?.interaction) }), recorded { played = move }
        else { error = "Couldn’t record this response. Reopen the drill to refresh." }
    }
}
