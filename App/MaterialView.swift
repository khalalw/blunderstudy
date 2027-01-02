import SwiftUI
import TrainerCore

enum ProgressTab: String, CaseIterable {
    case dashboard = "Dashboard"
    case openings = "Openings"
    case skills = "Skills"
    case insights = "Insights"
    case practiceHistory = "Practice history"
    case reports = "Reports"
}

struct ProgressPage: View {
    private enum HistorySection { case decisions, endgames }

    let library: Library
    @Environment(\.workspace) private var workspace
    @State private var chosen: ProgressTab?
    @State private var landing: ProgressTab
    private let store: ReferencePuzzleStore
    var hasExampleResults: @MainActor (DateInterval?) async -> Bool
    private var section: ProgressTab { chosen ?? landing }
    @State private var history = HistorySection.decisions

    init(library: Library, initialTab: ProgressTab? = nil, store: ReferencePuzzleStore = .shared) {
        self.library = library
        self.store = store
        hasExampleResults = { period in
            let results = try? await store.savedExampleResults(in: period)
            return results?.results.isEmpty == false
        }
        _chosen = State(initialValue: initialTab)
        let attempts = library.practice.attempts
        let hasPractice = !attempts.isEmpty || !library.practice.thoughts.isEmpty
        let personal = attempts.last {
            guard case .game(let id, _) = $0.exercise, $0.score != nil else { return false }
            return library.gamesByID[id] != nil
        }
        // Decide once on arrival. A background checkpoint must never change tabs.
        let training = personal != nil
        _landing = State(initialValue: training ? .reports : hasPractice ? .practiceHistory : .dashboard)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                DeskTabs(title: "Progress", options: ProgressTab.allCases,
                         selection: Binding(get: { section }, set: { chosen = $0 }), label: \.rawValue)
                Spacer()
                if section == .practiceHistory, library.showsOpeningNames {
                    SegmentedChoice(title: "Practice history section", selection: $history,
                                    options: [("Decisions", .decisions), ("Endgames", .endgames)])
                        .fixedSize()
                }
            }.padding(.horizontal, 14).background(Desk.surface)
            Rectangle().fill(Desk.rule).frame(height: 1)
            if section != .dashboard, !library.showsOpeningNames, workspace?.isEmpty != false {
                // Filtered totals and even an example from another game can
                // identify a held board. Don't mount the report or its shortcuts.
                // A covered source must stay mounted for an in-game practice run.
                if section == .openings {
                    HStack {
                        VStack {
                            ChessBoard(position: Position(), side: .white)
                            Text("Starting position").foregroundStyle(Desk.muted)
                        }
                        PracticeHold(library: library, title: "Opening hidden",
                                     explanation: "Finish practice to explore your opening moves and results.")
                    }.padding(22)
                } else {
                    PracticeHold(library: library, title: "\(section.rawValue) hidden")
                }
            } else {
                switch section {
                case .dashboard:
                    DashboardView(library: library) { chosen = .dashboard }
                case .openings:
                    ReportsView(library: library, section: .openings)
                case .skills:
                    ReportsView(library: library, section: .skills)
                case .insights:
                    ReportsView(library: library, section: .insights)
                case .practiceHistory:
                    switch history {
                    case .decisions: HistoryView(library: library, showTrainingReview: { chosen = .reports })
                    case .endgames: LabProgress(book: library.lab)
                    }
                case .reports:
                    ReportsView(library: library, section: .reports, store: store, showDashboard: { chosen = .dashboard })
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            // Unfamiliar attempts live in a separate local store. Never read
            // it for a temporary library or override an explicit tab choice.
            guard chosen == nil, landing != .reports, library.showsOpeningNames, !library.temporary else { return }
            let period = library.games.isEmpty ? nil : ReportPeriod.week.interval(containing: .now)
            // Replacing the source would also dismiss a game or attempt
            // opened while the puzzle store was busy.
            guard await hasExampleResults(period), !Task.isCancelled, chosen == nil,
                  workspace?.isEmpty != false, history == .decisions, library.showsOpeningNames else { return }
            landing = .reports
        }
    }
}

extension MaterialReview.Outcome {
    var title: String {
        switch self {
        case .protected: "Protected"
        case .exposed: "Left exposed"
        case .uncertain: "Inconclusive"
        case .neutral: "Screened out"
        case .clear: "No new attack"
        }
    }
}

struct MaterialView: View {
    @Environment(\.closeWorkspace) private var dismiss
    @Environment(\.chessnutEnabled) private var chessnutEnabled
    let library: Library
    @State private var pool: MaterialPool?
    @State private var selected: MaterialRow?
    @State private var showOther = false
    @State private var showCoverage = false
    @State private var game: LibraryGame?

    init(library: Library, pool: MaterialPool?) {
        self.library = library
        _pool = State(initialValue: pool)
    }

    var body: some View {
        ReportSnapshot(revision: library.changeNumber, filter: pool) { [pool, games = library.games, analyses = library.analyses] in
            let groups = Dictionary(grouping: games, by: MaterialPool.init)
            let pools = groups.keys.sorted { $0.label < $1.label }
            let selected = pool.flatMap { groups[$0] != nil ? $0 : nil } ?? pools.first
            let items = selected.flatMap { groups[$0] } ?? []
            return (pools, selected, items, MaterialHistory(items: items, analyses: analyses))
        } content: { data in
            results(pools: data.0, current: data.1, games: data.2, history: data.3)
        }
    }

    private func results(pools: [MaterialPool], current: MaterialPool?, games: [LibraryGame],
                         history: MaterialHistory) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                WorkspaceBackButton("Dashboard", action: dismiss)
                Text("Protecting your pieces").font(.displayTitle)
            }
            Text("Stockfish checks attacks automatically. Uncertain positions stay out of defense training.")
                .foregroundStyle(.secondary)
            if let current {
                Picker("Games", selection: Binding(get: { current }, set: { pool = $0 })) {
                    ForEach(pools, id: \.self) { value in Text(value.label).tag(value) }
                }
                findings(history, items: games)
            } else {
                EmptyPane("No imported games", systemImage: "books.vertical",
                    description: Text("Import completed games and queue local analysis in Games. Sample sessions stay in Practice history."))
            }
        }
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .workspaceDestination(item: $game) { item in
            GameReview(item: item, library: library, backTitle: "Coverage") { game = nil }
        }
        .workspaceDestination(item: $selected) { row in
            MaterialDetail(library: library, item: row.item, ply: row.ply)
        }
    }

    @ViewBuilder
    private func findings(_ history: MaterialHistory, items: [LibraryGame]) -> some View {
        let rows = history.rows.filter { !$0.disputed && $0.review.resolved }
        let held = rows.filter { $0.review.outcome == .protected }.count
        let other = history.previewOnly + history.rows.filter { $0.disputed || !$0.review.resolved }
        let visible = showOther ? other : rows
        Text("Some attacks may go undetected.")
            .font(.callout).foregroundStyle(.secondary)
        HStack {
            Text("Screened \(history.screened)/\(history.total)  ·  \(history.neutral) screened out  ·  \(history.complete)/\(history.games) games")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button(showCoverage ? "Findings" : "Coverage") { showCoverage.toggle() }
            let missing = items.filter { library.canQueuePlayerMoves(in: $0) }
            if !missing.isEmpty {
                Button("Queue \(Desk.count(missing.count, "game"))") {
                    library.queuePlayerMoves(for: missing)
                }.help("Check your remaining moves in these games")
            }
        }
        if showCoverage {
            Text("Games in this group").font(.headline)
            Text("Each row shows how many of your moves have been checked. Open a game to review the moves or manage analysis.")
                .font(.callout).foregroundStyle(.secondary)
            List(items) { item in
                Button { game = item } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("vs. \(item.opponent)").font(.headline)
                            Text("\(item.date)  ·  \(item.source(showBoardInput: chessnutEnabled))")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        let count = item.playerPlies.count
                        if count == 0 {
                            Text("No player moves")
                        } else if let job = library.analyses[item.id] {
                            Text(job.materialProgress(in: item))
                        } else {
                            Text("0/\(count) moves screened")
                        }
                        Image(systemName: "chevron.right")
                    }
                    .contentShape(Rectangle()).padding(.vertical, 5)
                }.buttonStyle(.plain)
            }.listStyle(.inset)
        } else if history.screened == 0 && other.isEmpty {
            EmptyPane("Analysis pending", systemImage: "cpu",
                description: Text("Queue, pause or resume analysis in Games."))
        } else if rows.isEmpty && other.isEmpty {
            EmptyPane("No new attacks found", systemImage: "shield",
                description: Text("The moves checked so far have no newly attacked queens, rooks, bishops or knights."))
        } else {
            let games = Set(rows.map { $0.item.id }).count
            Text("\(held) protected  ·  \(rows.count - held) left exposed  ·  \(Desk.count(games, "game")) with estimates")
                .font(.headline)
            SegmentedChoice(title: "Show", selection: $showOther,
                            options: [
                                ("Engine estimates (\(rows.count))", false),
                                ("Other reviews (\(other.count))", true)
                            ])
            if visible.isEmpty {
                EmptyPane(showOther ? "No other reviews" : "No clear estimates yet",
                    systemImage: "magnifyingglass",
                    description: Text(showOther ? "Switch to engine estimates to explore the lines." :
                        "Open Other reviews to inspect any available examples."))
            } else {
                List(visible) { row in
                    Button { selected = row } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.title).font(.headline)
                                Text("\(row.item.date)  ·  vs. \(row.item.opponent)  ·  Played \(row.item.game.san[row.ply])")
                                    .foregroundStyle(.secondary).lineLimit(1)
                                if !row.disputed,
                                   let preview = library.analyses[row.item.id]?.results[row.ply]?.assessment.attackPreview,
                                   preview.example != nil || preview.abandonedDefense != nil {
                                    Label(preview.abandonedDefense != nil ? "Keep the defender" :
                                            (preview.tableProof == nil ? "Defense example" : "Tablebase defense"),
                                          systemImage: "shield").font(.caption)
                                }
                            }
                            Spacer()
                            Text(row.disputed ? "Disputed" : row.review.outcome == .neutral ? "Preview" : row.review.outcome.title)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle()).padding(.vertical, 5)
                    }.buttonStyle(.plain)
                }.listStyle(.inset)
            }
        }
    }
}

struct MaterialDetail: View {
    let library: Library
    let item: LibraryGame
    let ply: Int
    @State private var step = 0
    @State private var selected: Variation = .played
    @State private var fullGame = false
    @Environment(\.closeWorkspace) private var dismiss

    private enum Variation { case played, capture, defense, previewCapture, previewDefense }
    private var board: Position { item.game.positions[ply] }

    var body: some View {
        HStack(spacing: 0) {
            if let job = library.analyses[item.id], let result = job.results[ply],
               let review = result.assessment.material {
                let disputed = job.disputed(ply)
                let preview = disputed ? nil : result.assessment.attackPreview
                let comparison = preview?.abandonedDefense ?? preview?.example
                let moves = switch selected {
                case .played: result.assessment.playedLine
                case .capture: review.example?.neglect
                case .defense: review.example?.defense
                case .previewCapture: comparison?.neglect
                case .previewDefense: comparison?.defense
                }
                let replay = Replay(position: board, line: moves ?? result.assessment.playedLine, step: step)
                ChessBoard(position: replay.position, side: item.side, highlight: replay.highlight,
                           replayPly: replay.current, inspectPieces: true)
                    .aspectRatio(1, contentMode: .fit).padding(22).frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(alignment: .leading, spacing: 16) {
                    back
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(review.targetDescription(in: board)).font(.title2.bold())
                                    .accessibilityAddTraits(.isHeader)
                                Text("\(item.date)  ·  vs. \(item.opponent)").foregroundStyle(Desk.muted)
                            }
                            HStack(spacing: 0) {
                                if ply > 0 { played("Attack", item.game.san[ply - 1]) }
                                played("You played", item.game.san[ply])
                                if item.game.moves.indices.contains(ply + 1) {
                                    played("Reply", item.game.san[ply + 1])
                                }
                            }
                            .padding(.vertical, 10)
                            .background(Desk.inset, in: RoundedRectangle(cornerRadius: 7))
                            if preview?.abandonedDefense == nil {
                                if preview?.example != nil, review.example == nil, !review.resolved {
                                    Text("Attack ungraded").font(.headline)
                                    Text("Only the preview verified a defense.")
                                } else {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(review.outcome.title).font(.trainingTitle)
                                            .foregroundStyle(review.outcome == .exposed ? Desk.rose : Desk.accent)
                                        Text(review.reason)
                                    }
                                }
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                Text(review.tableProof == nil ? "Engine estimate" : "Endgame tablebase")
                                    .font(.headline).foregroundStyle(Desk.muted)
                                choice(.played, "Your move", item.game.san[ply])
                                if let example = review.example { examples(example, preview: false) }
                            }
                            if let preview {
                                Divider()
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(preview.abandonedDefense == nil ? "Threat preview" : "Keep the defender")
                                        .font(.headline).accessibilityAddTraits(.isHeader)
                                    if preview.targets != review.targets {
                                        Text(preview.targetDescription(in: board)).fontWeight(.semibold)
                                    }
                                    if let line = preview.abandonedDefense?.neglect,
                                       let lesson = AttackLesson(position: board, line: line),
                                       lesson.kind == .abandonedDefender {
                                        Text(lesson.detail)
                                    } else {
                                        Text(preview.reason)
                                    }
                                    if let comparison {
                                        Text(preview.tableProof == nil ? "Stockfish comparison" : "Endgame tablebase")
                                            .font(.callout).foregroundStyle(Desk.muted)
                                        examples(comparison, preview: true)
                                    }
                                    Text("Your grade and review schedule stay the same.")
                                        .font(.callout).foregroundStyle(Desk.muted)
                                }
                            }
                            replay.controls($step)
                            HStack {
                                ReviewMenu(library: library, exercise: .game(item.id, ply))
                                    .menuStyle(.borderlessButton).fixedSize()
                                Spacer()
                                Button("Full game") { fullGame = true }.buttonStyle(DeskButton())
                            }
                            if disputed {
                                Text("Disputed · Excluded from automatic selection and estimate counts.")
                                    .font(.callout).foregroundStyle(Desk.warning)
                            }
                            Divider()
                            DisclosureGroup("Estimate details") {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Example lines can differ from the moves played in the game.")
                                    if !review.current {
                                        Text("This earlier estimate is excluded from current defense counts.")
                                    }
                                    if preview?.current == false {
                                        Text("The threat preview uses earlier detection rules.")
                                    }
                                    Text(result.engine).font(.caption.monospaced()).textSelection(.enabled)
                                    Button(disputed ? "Remove dispute" : "Dispute this estimate") {
                                        selected = .played
                                        step = 0
                                        library.toggleDispute(gameID: item.id, ply: ply)
                                    }.buttonStyle(DeskButton())
                                }.padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
                            }.foregroundStyle(Desk.muted)
                        }.padding(.bottom, 20)
                    }.scrollBounceBehavior(.basedOnSize)
                }
                .onChange(of: Exercise.game(item.id, ply), initial: true) { _, exercise in
                    // The sidebar exposes the actual reply and example continuations.
                    library.sawDecision(exercise)
                    library.revealedSolution(exercise)
                }
                .frame(width: 288).padding(.horizontal, 22).padding(.top, 20)
                .background(Desk.surface)
                .overlay(alignment: .leading) { Rectangle().fill(Desk.rule).frame(width: 1) }
            } else {
                back.frame(width: 288)
            }
        }
        .background(Desk.base)
        .workspaceDestination(isPresented: $fullGame) {
            GameReview(item: item, library: library, startPly: ply + 1) { fullGame = false }
        }
    }

    private var back: some View {
        WorkspaceBackButton(wide: true, action: dismiss)
    }

    private func played(_ label: String, _ san: String) -> some View {
        VStack(spacing: 4) {
            Text(label).font(.callout).foregroundStyle(Desk.muted)
            Text(san).font(.headline)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }

    @ViewBuilder private func examples(_ example: MaterialExample, preview: Bool) -> some View {
        if let loss = board.replay(example.neglect), loss.count >= 2,
           let save = board.replay(example.defense)?.first {
            choice(preview ? .previewCapture : .capture, "Example capture", "\(loss[0].san)  \(loss[1].san)")
            choice(preview ? .previewDefense : .defense, "Example defense", save.san)
        }
    }

    private func choice(_ variation: Variation, _ title: String, _ moves: String) -> some View {
        let active = selected == variation
        return Button {
            selected = variation
            step = variation == .capture || variation == .previewCapture ? 2 : 1
        } label: {
            HStack {
                Text(title)
                Spacer()
                Text(moves).fontWeight(.semibold)
                Image(systemName: active ? "play.fill" : "chevron.right").font(.caption).frame(width: 12)
            }
            .padding(.horizontal, 10).frame(minHeight: 34)
            .foregroundStyle(active ? Desk.accent : Color.primary)
            .background(active ? Desk.accent.opacity(0.12) : Desk.inset, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}
