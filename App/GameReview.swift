import SwiftUI
import TrainerCore

// The Games page can replace its report with an unscored retry or
// Compare without opening a workspace or starting a practice session.
struct ReportPracticeKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue() || value
    }
}

struct GameReview: View {
    let item: LibraryGame
    let library: Library
    let back: () -> Void
    @State private var ply: Int
    @State private var initialMove: Move?
    @State private var inspecting = false
    private let backTitle: String
    private let fromEvidence: Bool

    init(item: LibraryGame, library: Library, startPly: Int = 0, initialMove: Move? = nil,
         backTitle: String? = nil, back: @escaping () -> Void) {
        self.item = item
        self.library = library
        self.back = back
        fromEvidence = startPly > 0 && backTitle != "Today" && backTitle != "Practice"
        self.backTitle = backTitle ?? (fromEvidence ? "Evidence" : "Games")
        _ply = State(initialValue: startPly)
        _initialMove = State(initialValue: initialMove)
    }
    @State private var checking = false
    @State private var work: Task<Void, Never>?
    @State private var error: String?
    @State private var line: [String]?
    @State private var step = 1
    @Environment(LocalEngine.self) private var engine

    private var game: Game { item.game }
    private var job: GameAnalysis? { library.analyses[item.id] }
    private var alternatives: [Int] {
        guard library.showsOpeningNames, let job else { return [] }
        return game.moves.indices.filter { index in
            guard !job.disputed(index), let result = job.reportMove(at: index)?.assessment else { return false }
            return result.hasReviewLines && result.best != game.moves[index].uci
        }
    }

    // The inspector follows the selected move. At the initial position keep
    // the player's first decision available if they are on move.
    private var selectedIndex: Int? { ply > 0 ? ply - 1 : decisionIndex }
    private var decisionIndex: Int? { branching ? nil : item.reviewedDecision(at: ply) }

    // Keep the ordinary replay cheap until the first search or deviation.
    // On a variation, ply remains the last position in the recorded game.
    @State private var tree: AnalysisBoard?
    @State private var invalidLine = false
    @State private var analyzing = false
    @State private var autoStartEngine = true
    @State private var showSettings = false
    @State private var linesHidden = false
    @State private var reading: AnalysisReading?
    private var branching: Bool { tree?.gameFork != nil }
    private var nextMove: Move? {
        if !branching && game.moves.indices.contains(ply) { return game.moves[ply] }
        guard library.showsOpeningNames, let tree, branching || tree.ply == ply else { return nil }
        return tree.continuations.first
    }
    @State private var reportMode = false
    @State private var blind = [Int]()
    @State private var prepared: GamePractice?
    @State private var practiceRetry = 0
    @State private var practicing = false
    @Environment(\.isEnabled) private var enabled

    private struct PracticeRequest: Equatable {
        let gameID: String
        let practice: Int
        let games: Int
        let analysis: Int
        let retry: Int
    }

    private var practiceRequest: PracticeRequest? {
        guard !library.practice.hasSavedSession, library.gamesByID[item.id] != nil,
              let version = library.analysisVersion(for: item.id) else { return nil }
        return PracticeRequest(gameID: item.id, practice: library.practiceChangeNumber, games: library.gamesChangeNumber,
                               analysis: version, retry: practiceRetry)
    }

    private var plan: GamePractice? {
        guard enabled, library.showsOpeningNames, !library.labBlocksOtherPractice, !checking, !branching,
              !library.reportingGames.contains(item.id), practiceRequest != nil,
              let prepared, prepared.matches(item) else { return nil }
        return prepared
    }

    private func preparePractice() async {
        guard let request = practiceRequest else { prepared = nil; return }
        while !Task.isCancelled {
            let result = await GamePractice.prepare(item, practice: library.practice,
                                                    games: library.games, analyses: library.analyses)
            guard !Task.isCancelled, practiceRequest == request else { return }
            prepared = result
            guard let next = result?.nextChange, next < .distantFuture else { return }
            do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) }
            catch { return }
        }
    }

    private func practice(_ plan: GamePractice?, punish episode: MistakeEpisode? = nil) {
        guard let plan, library.beginGamePractice(plan, punish: episode) else {
            practiceRetry += 1
            return
        }
        practicing = true
    }

    @State private var whyNot: WhyNotQuestion?

    var body: some View {
        if let index = blind.first, let decision = Decision(.game(item.id, index), library: library.gamesByID),
           let result = decision.reportRetry(in: job) {
            BlindReportRetry(decision: decision, solution: result,
                             reveal: { library.revealedSolution(.game(item.id, index)) },
                             next: blind.count > 1 ? { blind.removeFirst() } : nil,
                             close: { blind.removeAll() })
                .id("\(item.id)-\(index)-\(result.best)")
                .onAppear { library.sawDecision(.game(item.id, index)) }
                .preference(key: ReportPracticeKey.self, value: true)
        } else {
            reviewWorkspace
                .onAppear {
                    guard let move = initialMove else { return }
                    initialMove = nil
                    play(move, from: game.positions[ply], preview: nil)
                }
                .whyNot($whyNot)
                .task(id: practiceRequest) { await preparePractice() }
                .workspaceDestination(isPresented: $practicing) {
                    ReviewPracticeSession(library: library)
                }
                .preference(key: ReportPracticeKey.self, value: whyNot != nil || practicing)
                .onChange(of: decisionIndex, initial: true) { _, index in
                    if let index { library.sawDecision(.game(item.id, index)) }
                }
        }
    }

    private func boardScore(focused: Bool) -> WhiteEvaluation? {
        guard library.showsOpeningNames, line == nil else { return nil }
        if analyzing, !reportMode, !focused, let tree {
            guard let reading, reading.search == AnalysisSearch(tree, engine: engine) else { return nil }
            return reading.score
        }
        guard !branching, ply > 0, let job, !job.disputed(ply - 1) else { return nil }
        return job.reportMove(at: ply - 1)?.assessment.replayScore(mover: game.positions[ply - 1].turn)
    }

    private var reviewWorkspace: some View {
        FocusBoard(available: line == nil, clock: branching ? nil : AnyView(ReplayClocks(game: game, ply: ply))) { focused in
            review(focused: focused)
        }
    }

    private func review(focused: Bool) -> some View {
        let preview = selectedIndex.flatMap { index in
            line.map { Replay(position: game.positions[index], line: $0, step: step, limit: $0.count) }
        }
        let frame: ReplayFrame
        let previous: Position?
        if let preview, let index = selectedIndex {
            frame = ReplayFrame(position: preview.position, ply: index + preview.current, lastMove: preview.highlight)
            previous = preview.previous ?? (index > 0 ? game.positions[index - 1] : nil)
        } else if branching, let tree {
            frame = ReplayFrame(position: tree.position, ply: tree.ply, lastMove: tree.lastMove)
            previous = tree.history.boards.dropLast().last
        } else {
            frame = ReplayFrame(game: game, ply: ply)
            previous = ply > 0 ? game.positions[ply - 1] : nil
        }
        let graded = preview == nil && !branching && library.showsOpeningNames
        return VStack(alignment: .leading, spacing: 10) {
            reviewHeader
                .frame(height: focused ? 0 : nil)
                .opacity(focused ? 0 : 1)
                .allowsHitTesting(!focused)
                .accessibilityHidden(focused)
            HStack(spacing: focused ? 0 : 18) {
                VStack {
                    ChessBoard(position: frame.position, side: item.side, highlight: frame.lastMove, replayPly: frame.ply,
                               quality: graded ? game.quality(at: ply - 1, analysis: job) : nil, inspectPieces: true,
                               play: { play($0, from: frame.position, preview: preview) })
                        .evaluationBar(boardScore(focused: focused), side: item.side)
                    Group {
                        if let preview { preview.controls($step) }
                        else { controls(focused: focused) }
                    }.frame(height: 32)
                }.frame(maxWidth: .infinity)
                inspector(preview: preview, focused: focused).collapseInspector(focused)
            }
            .threatReview(frame.position, previous: previous, access: focused ? .hidden : .review)
        }
        .padding(14).background(Desk.base)
        // The move list, report and Decisions all preview lines on this board.
        // Keep Escape available even if the originating inspector row disappears.
        .background {
            if !showSettings && (branching || line != nil) {
                Button("Return to game") { go(ply) }.keyboardShortcut(.cancelAction).hidden()
            }
        }
        .workspaceDestination(isPresented: $inspecting) {
            if let index = decisionIndex { AnyView(MaterialDetail(library: library, item: item, ply: index)) }
        }
        .alert("Couldn’t replay this position", isPresented: $invalidLine) {
            Button("OK", role: .cancel) {}
        }
        .onPreferenceChange(AnalysisReading.Key.self) { reading = $0 }
        .onChange(of: branching || (analyzing && !reportMode && !focused) ? frame.position : nil) { _, position in
            if let position { library.sawAnalysisBoard(position, gameID: item.id) }
        }
        .onDisappear { cancel() }
        .onChange(of: engine.url) { cancel() }
        .onChange(of: library.showsOpeningNames) { _, visible in
            if !visible {
                analyzing = false
                showSettings = false
                go(ply)
            }
        }
    }

    private func controls(focused: Bool) -> some View {
        MoveNavigation(label: "\(ply) / \(game.moves.count)", ply: ply, count: game.moves.count,
                       tree: tree, canAdvance: nextMove != nil, go: go, back: stepBack, forward: stepForward)
        .padding(.trailing, focused ? 0 : 32)
        .frame(maxWidth: 420)
        .overlay(alignment: .trailing) {
            if !branching && !focused { SparringLink(item: item, ply: ply) }
        }
    }

    private var reviewHeader: some View {
        let report = GameReport(item: item, analysis: job)
        let ready = report.hasReview
        return VStack(spacing: 10) {
            HStack {
                WorkspaceBackButton(backTitle, escape: !showSettings && !branching && line == nil) { back() }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.system(size: 15, weight: .semibold)).help(item.title)
                    let side = item.side.rawValue.capitalized
                    ViewThatFits(in: .horizontal) {
                        Text("\(side)  ·  \(item.timeControl)  ·  \(item.result)").fixedSize()
                        Text("\(side)  ·  \(item.result)")
                    }
                    .font(.callout).foregroundStyle(Desk.muted)
                    .help(item.timeControl)
                }
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if line == nil && !branching {
                    Divider().frame(height: 18)
                    StudyLink(library: library, item: item, ply: ply).labelStyle(.iconOnly)
                        .help("Open this position in Studies")
                    ReferenceLink(side: item.side, gameID: item.id) {
                        try AnalysisBoard(game: game, ply: ply)
                    }.labelStyle(.iconOnly).help("Find this position in reference games")
                } else if library.showsOpeningNames, let tree, let fork = tree.gameFork {
                    StudyLink(library: library, item: item, ply: fork, side: item.side, label: "Save line to Studies",
                              prepare: { try library.reviewStudy(item, variation: tree) })
                        .fixedSize()
                }
                Divider().frame(height: 18)
                GameAnalysisActions(primary: !ready && !reportMode, item: item, library: library)
                let count = library.showsOpeningNames ? report.turningPoints.count : 0
                let title = count > 0 ? "Game report (\(count))" : "Game report"
                Button(reportMode ? "Move list" : title, systemImage: reportMode ? "list.bullet" : "chart.xyaxis.line") {
                    go(ply)
                    reportMode.toggle()
                }.buttonStyle(DeskButton(primary: ready && !reportMode))
                .help(reportMode ? "Return to the recorded moves" : "Review key moments for both sides, time use and decisions")
                .accessibilityValue(reportMode || count == 0 ? "" : Desk.count(count, "key moment") + " for both sides")
                .accessibilityLabel(reportMode ? "Move list" : "Game report")
            }
            // A fresh game should not pay for a second row of empty controls.
            let choices = alternatives
            if job?.state == .queued || job?.state == .paused || !choices.isEmpty || plan?.decisions.isEmpty == false {
                HStack(spacing: 12) {
                    if let job, job.state != .idle {
                        Text(job.progress(in: item)).font(.callout).foregroundStyle(Desk.muted)
                        ProgressView(value: Double(job.analysisTotal(in: item) - job.pendingAnalysis(in: item).count),
                                     total: Double(max(1, job.analysisTotal(in: item))))
                            .frame(maxWidth: 160).accessibilityHidden(true)
                    }
                    Spacer(minLength: 0)
                    if let plan, !plan.decisions.isEmpty {
                        Button("Practice this game (\(plan.decisions.count))", systemImage: "play.fill") {
                            practice(plan)
                        }
                        .buttonStyle(QuietButton())
                        .help("Practice up to three of your eligible decisions. Your answers count toward practice.")
                        .accessibilityHint("A scored set of your eligible decisions")
                    }
                    if let first = choices.first {
                        Button("Next alternative (\(choices.count))") {
                            go((choices.first { $0 + 1 > ply } ?? first) + 1)
                        }.buttonStyle(.plain).foregroundStyle(Desk.muted).lineLimit(1)
                    }
                }
            }
            if library.analysisProblem != nil || job?.state == .queued {
                AnalysisBar(library: library)
            }
        }
    }

    @ViewBuilder private func inspector(preview: Replay?, focused: Bool) -> some View {
        if reportMode {
            GameReportView(library: library, item: item, ply: ply, go: go, line: $line, step: $step,
                           blind: $blind, whyNot: $whyNot, plan: plan, punish: { [plan] in practice(plan, punish: $0) })
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if !library.showsOpeningNames {
                    HiddenOpening(library: library)
                } else {
                    if !focused {
                        LiveAnalysis(tree: tree, showSettings: $showSettings, linesHidden: $linesHidden,
                                     toggle: Binding(get: { analyzing }, set: { toggle($0, preview: preview) }),
                                     select: chooseCandidate)
                        Divider()
                    }
                    if branching, let tree {
                        HStack {
                            Text(tree.turnStatus).font(.headline)
                            Spacer()
                            CopyFEN(position: tree.position).labelStyle(.iconOnly).buttonStyle(.plain)
                        }
                    } else if let name = game.openingName {
                        Text(name).font(.headline).lineLimit(3)
                    }
                }
                if !branching {
                    if !analyzing, let finish = item.sparringFinish { Text(finish) }
                    HStack {
                        if !analyzing { Text(item.date).foregroundStyle(.secondary) }
                        if library.showsOpeningNames, line == nil, !game.moves.isEmpty {
                            Spacer(minLength: 0)
                            Text(game.phases.at(ply).rawValue)
                                .font(.callout.weight(.medium)).foregroundStyle(Desk.muted)
                                .help("Estimated phase of the recorded game")
                        }
                    }
                }
                if library.showsOpeningNames, line == nil, !focused, game.positions.first == Position() {
                    GamePreparation(library: library, item: item, ply: ply,
                                    variation: branching ? tree?.history.moves.dropFirst(ply).first : nil, go: go)
                }
                if !branching, library.showsOpeningNames, line == nil, game.positions[ply].smallEnding {
                    EndgameLabel(item: item, ply: ply).id(ply)
                }
                HStack {
                    Text(branching ? "Temporary variation" : line != nil ? "Stockfish line" : "Recorded moves")
                        .font(.callout.weight(.semibold)).foregroundStyle(Desk.muted)
                    Spacer()
                    if branching || line != nil {
                        Button("Back to game") { go(ply) }.buttonStyle(QuietButton())
                            .help("Return to the recorded position  Esc")
                    }
                }
                moveList.frame(minHeight: 84)
                if branching, let tree {
                    VariationReplies(tree: tree) { move in self.tree?.play(move) }
                    if library.showsOpeningNames {
                        ScheduleReviewLine(library: library, item: item, tree: tree).id(tree.currentID)
                    }
                }
                if library.showsOpeningNames {
                    if !branching && !analyzing, let index = selectedIndex {
                        moveDetails(at: index)
                    } else {
                        ThreatControls()
                    }
                }
            }
            .deskPanel(14).frame(width: 312)
        }
    }

    private func moveDetails(at index: Int) -> some View {
        MoveDetails(index: index) {
            VStack(alignment: .leading, spacing: 12) {
                if game.positions[index].turn == item.side {
                    ReviewMenu(library: library, exercise: .game(item.id, index))
                }
                if line == nil, decisionIndex == ply, game.positions[ply].labEnding {
                    LabSaveButton(library: library, item: item, ply: ply).id(ply)
                }
                if !checking, let review = job?.reportMove(at: index) {
                    savedReview(review, at: index)
                } else {
                    GameCommentary(item: item, library: library, index: ply - 1)
                    if checking {
                        Button("Cancel analysis") { cancel() }
                    } else if engine.url != nil {
                        Button("Check \(game.san[index])", action: evaluate)
                    } else {
                        AnalysisSettingsLink { Text("Connect Stockfish to check moves") }
                    }
                    ThreatControls()
                }
                if let error { Text(error).font(.caption) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func savedReview(_ review: ReviewedMove, at index: Int) -> some View {
        let result = review.assessment
        let mover = game.positions[index].turn
        let label = index == ply ? "Next" : (mover == item.side ? "You" : "Opponent")
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(label) · \(game.san[index])").font(.headline)
                Spacer()
                if engine.url != nil {
                    Button("Recheck", systemImage: "arrow.clockwise", action: evaluate)
                        .labelStyle(.iconOnly).help("Recheck with the current engine")
                }
            }
            if let quality = game.quality(at: index, analysis: job) {
                HStack {
                    QualityMark(quality: quality).accessibilityHidden(true)
                    Text(game.missedChance(at: index, analysis: job)?.rawValue ?? quality.rawValue).font(.callout.weight(.medium))
                }
            } else if job?.disputed(index) != true {
                Text(game.missedChance(at: index, analysis: job)?.rawValue ?? result.verdict).font(.callout.weight(.medium))
            }
            if ply != index || line != nil {
                GameCommentary(item: item, library: library, index: index)
            }
            if let episode = job?.episode(at: index) {
                ReviewEpisode(library: library, episode: episode, plan: plan, punish: { [plan] in practice(plan, punish: $0) })
            }
            ThreatControls()
            if !fromEvidence, let review = result.material, !review.targets.isEmpty {
                Button("Review attacked piece") { inspecting = true }
            }
            if job?.disputed(index) == false, result.hasReviewLines {
                ReviewLines(library: library, item: item, index: index, review: review, line: $line, step: $step)
                if line?.first == result.best, let decision = Decision(.game(item.id, index), library: [item]) {
                    ReportWhyNotButton(decision: decision, solution: result) { whyNot = $0 }
                }
            }
        }
    }

    private var moveList: some View {
        let clocks = game.replayClocks
        let showAnalysis = library.showsOpeningNames
        let version = showAnalysis ? library.analysisVersion(for: item.id) : nil
        let analysis = showAnalysis ? job : nil
        return MoveList(root: game.positions[0], count: game.moves.count, ply: ply, tree: showAnalysis ? tree : nil,
                        select: selectVariation) { index in
            GameMoveCell(item: item, index: index, clock: clocks[index], selected: !branching && ply == index + 1,
                         showAnalysis: showAnalysis, version: version, job: analysis, go: go)
                .equatable()
        }
        .overlay {
            if game.moves.isEmpty && item.isSparring && tree == nil {
                Text("Time ran out before the first move.").foregroundStyle(Desk.muted)
            }
        }
    }

    private func stepBack() {
        if branching, let tree { self.tree?.goBack(to: tree.ply - 1) }
        else { go(ply - 1) }
    }

    private func stepForward() {
        guard let move = nextMove else { return }
        if !branching && ply < game.moves.count { go(ply + 1) }
        else { tree?.play(move) }
    }

    private func selectVariation(_ path: [AnalysisBoard.Step]) {
        guard var next = tree else { return }
        next.select(path)
        show(next)
    }

    private func chooseCandidate(_ moves: [String]) {
        guard var next = tree else { return }
        do {
            try next.openVariation(moves)
            if let index = decisionIndex, index == ply { library.revealedSolution(.game(item.id, index)) }
            show(next)
        } catch { invalidLine = true }
    }

    private func toggle(_ enabled: Bool, preview: Replay?) {
        // Practice and automatic draws can stop a search without changing this choice.
        autoStartEngine = enabled
        if !enabled { analyzing = false; return }
        do {
            show(try analysisTree(preview: preview))
            analyzing = true
        } catch { invalidLine = true }
    }

    private func play(_ move: Move, from position: Position, preview: Replay?) {
        if let preview {
            if move == preview.nextMove { step = preview.current + 1; return }
        } else if move == nextMove {
            stepForward()
            return
        }
        guard library.showsOpeningNames else { return }
        do {
            var next = try analysisTree(preview: preview)
            guard next.position == position, next.play(move) else { throw LabError.invalid }
            if !branching && autoStartEngine { analyzing = true }
            show(next)
        } catch { invalidLine = true }
    }

    private func analysisTree(preview: Replay?) throws -> AnalysisBoard {
        var next = try tree ?? AnalysisBoard(reviewing: game, ply: ply)
        if let preview, let index = selectedIndex {
            try next.seekGame(to: index, continuation: preview.visibleMoves)
            guard next.position == preview.position else { throw LabError.invalid }
        } else if !branching && next.ply != ply {
            throw LabError.invalid
        }
        return next
    }

    private func show(_ next: AnalysisBoard) {
        cancel()
        error = nil
        line = nil
        reportMode = false
        tree = next
        ply = next.gameFork ?? next.ply
    }

    private func cancel() {
        work?.cancel()
        work = nil
        checking = false
    }

    private func go(_ target: Int) {
        cancel()
        line = nil
        error = nil
        ply = min(max(0, target), game.moves.count)
        // Imported scores can contain moves after an automatic draw. Keep
        // those available in replay without searching past the legal ending.
        if let last = tree?.mainLine.count {
            if ply > last { analyzing = false }
            try? tree?.seekGame(to: min(ply, last))
        }
    }

    private func evaluate() {
        guard let index = selectedIndex else { return }
        checking = true
        line = nil
        error = nil
        work = Task {
            do {
                try await library.checkMove(index, in: item, using: engine)
            } catch is CancellationError {
                // Navigation or changed analysis superseded this check.
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { checking = false }
        }
    }
}

// Measure the explanation locally. As commentary arrives it can resize the
// scroll area without rebuilding the board or the move list.
private struct MoveDetails<Content: View>: View {
    let index: Int
    @ViewBuilder let content: Content
    @State private var height: CGFloat?

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: height)
        .layoutPriority(1)
        .id(index)
    }
}

/// Only mounted in normal completed-game review. Blind retries replace this view.
private struct EndgameLabel: View {
    let item: LibraryGame
    let ply: Int
    @State private var outcome: EndgameOutcome?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let outcome {
                Label("Syzygy · " + outcome.description(turn: item.game.positions[ply].turn, side: item.side),
                      systemImage: "checkmark.seal.fill")
                    .font(.callout.weight(.medium)).foregroundStyle(Desk.muted)
                    .help("Offline tablebase result with best play from this position.")
            }
        }
        .task {
            while !Task.isCancelled {
                let checked = await EndgameTables.shared.probe(item.game, at: ply)
                guard !Task.isCancelled else { return }
                outcome = checked
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }
}

/// Observe the live set in the workspace. Pause and Done both return to the
/// reviewed game and move. Resume uses the ordinary saved-session route.
private struct ReviewPracticeSession: View {
    let library: Library
    @Environment(\.closeWorkspace) private var close

    var body: some View {
        if let session = library.practice.active {
            SessionView(library: library, session: session, close: close)
        } else {
            Color.clear.onAppear { close() }
        }
    }
}

struct ReviewEpisode: View {
    let library: Library
    let episode: MistakeEpisode
    let plan: GamePractice?
    let punish: (MistakeEpisode) -> Void

    var body: some View {
        if !library.practice.pairDisputed(episode.prevent) {
            if episode.effect == .missed {
                Label("Your opponent missed the reply.", systemImage: "eye.slash")
                    .font(.callout.weight(.medium)).foregroundStyle(Desk.accent)
            }
            if plan?.punishments.contains(episode.ply) == true {
                Button("Punish my mistakes", systemImage: "arrow.uturn.forward") { punish(episode) }
                    .buttonStyle(DeskButton(wide: true))
                    .accessibilityHint("Find your opponent’s reply for a practice score")
                    .help("Find the reply from your opponent’s side. Your answer counts toward practice.")
                Text("Play the opponent’s reply · Scored").font(.callout).foregroundStyle(Desk.muted)
            }
        }
        EpisodeButton(library: library, episode: episode)
    }
}
