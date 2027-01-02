import SwiftUI
import TrainerCore

struct ReferencePuzzles: View {
    let sources: [ReferenceSource]
    let source: ReferenceSource?
    let rows: [ReferenceSummary]
    let fromGame: Bool
    var startFocused = false
    var store = ReferencePuzzleStore.shared
    let close: () -> Void
    @Environment(LocalEngine.self) private var engine
    @Environment(PuzzleRefill.self) private var refill
    @Environment(\.analysisHold) private var hold
    @Environment(Library.self) private var library
    @State private var deck: ReferenceDeck?
    @State private var recall = PuzzleRecall()
    @State private var round = [ReferencePuzzle]()
    @State private var unfamiliar = Set<String>()
    @State private var progress: ReferenceBatch?
    @State private var work: Task<Void, Never>?
    @State private var scanPriority: ReferenceScanPriority?
    @State private var scanningOnWorker = false
    @State private var notice: String?
    @State private var scoped = false
    @State private var completed = 0
    @State private var history: ReferenceExposure?
    @State private var reasons = [String: String]()
    @State private var requested = false
    private var busy: Bool { library.practice.daily != nil || library.practice.active?.current != nil || library.labBlocksOtherPractice }
    private var canUseWorker: Bool { engine.remotePuzzles && !library.temporary }

    var body: some View {
        Group {
            if let puzzle = round.first {
                let selectedGame = fromGame && puzzle.origins.contains { $0.digest == source?.id && $0.row == rows.first?.id }
                ReferenceTurn(seed: puzzle, sources: sources, remaining: round.count,
                              directed: scoped || selectedGame || !unfamiliar.contains(puzzle.id),
                              reason: reasons[puzzle.id], leave: {
                    round.removeAll()
                }, next: { previous in
                    if let previous { recall.previous = previous }
                    completed += 1
                    round.removeFirst()
                }, store: store).id(puzzle.id)
                    .onDisappear { refill.inventoryChanged() }
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Text("Reference puzzles").font(.displayTitle)
                        Spacer()
                        Button("Done", action: close).keyboardShortcut(.cancelAction)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 15) {
                            if let notice { Text(notice).foregroundStyle(Desk.accent) }
                            if let deck {
                                if deck.unreadable > 0 {
                                    Text("Skipped \(deck.unreadable) unreadable records. Saved data is unchanged.")
                                }
                                practice(deck)
                                if work != nil || progress != nil { status }
                                if !rows.isEmpty || sources.isEmpty { generator }
                            } else if notice == nil {
                                ProgressView("Loading saved puzzles…")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(24).frame(maxWidth: 1040)
                .task {
                    await reload()
                    if startFocused && !requested && deck != nil && !Task.isCancelled {
                        requested = true
                        match()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Desk.base)
        .analysisHost("Back to puzzles")
        .puzzleRecallHost(recall)
        .onChange(of: library.gameAnalysisActive) {
            guard library.gameAnalysisActive else { return }
            if let scanPriority { scanPriority.interrupt() }
            else { work?.cancel() }
        }
        .onChange(of: hold) { if hold != nil { scanPriority?.interrupt() } }
        .onChange(of: engine.backgroundSession) { work?.cancel() }
        .onChange(of: source) { work?.cancel() }
        .onChange(of: rows.map(\.id)) { work?.cancel() }
        .onChange(of: canUseWorker) {
            if scanningOnWorker && !canUseWorker { work?.cancel() }
        }
        .onDisappear { work?.cancel() }
    }

    private func practice(_ deck: ReferenceDeck) -> some View {
        let ids = Set(rows.map(\.id))
        let ready = library.availableReferencePuzzles(deck.ready()).filter { puzzle in
            !scoped || puzzle.origins.contains { $0.digest == source?.id && ids.contains($0.row) }
        }
        let due = ready.filter { $0.due != nil }.count
        let grades = deck.blindGrades
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Saved on this Mac").font(.title3.bold())
                Spacer()
                if !rows.isEmpty {
                    SegmentedChoice(title: "Selection", selection: $scoped,
                                    options: [("All collections", false), (fromGame ? "This game" : "This page", true)])
                        .frame(width: 260).disabled(work != nil)
                }
            }
            Text("\(ready.count - due) new  ·  \(due) due now  ·  \(deck.puzzles.count) saved across all collections")
            if !grades.isEmpty {
                Text("First blind attempts across all collections · \(grades.filter { $0 == .sound }.count) solved / \(grades.count) graded")
            }
            Text("Hints count as misses. Retries are unscored. Reviews here have their own schedule.")
                .foregroundStyle(Desk.muted)
            HStack {
                Button("Practice up to 5", systemImage: "play.fill") {
                    start(deck.practiceRound(ready))
                }
                .buttonStyle(DeskButton(primary: true)).disabled(ready.isEmpty || work != nil || busy)
                if !scoped {
                    Button("Match my misses", systemImage: "scope", action: match)
                        .buttonStyle(DeskButton()).disabled(work != nil || busy)
                        .help("Find up to three unfamiliar examples from your recurring mistakes.")
                }
                if busy {
                    Text("End the active session to practice here.")
                } else if completed > 0 { Text("\(completed) completed this round") }
            }
            if !scoped {
                Text(library.gameAnalysisActive ? "Match my misses searches saved puzzles while game analysis runs." :
                    "Find up to three new examples of decisions you’ve missed across several games. Searches saved puzzles first, then a small batch with Stockfish if needed.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
        }.deskPanel()
    }

    private var status: some View {
        let waiting = scanPriority != nil && library.gameAnalysisActive
        return HStack(spacing: 12) {
            if let work {
                if hold == nil && !waiting { ProgressView().controlSize(.small) }
                Button("Pause") { work.cancel() }
            }
            if work != nil, let hold {
                Text(hold.rawValue)
            } else if waiting {
                Text("Scan will resume after game analysis.")
            } else if let progress {
                Text("\(progress.games) games  ·  \(progress.examined) checked  ·  \(progress.added) new  ·  \(progress.linked) linked  ·  \(progress.skipped) unavailable")
                    .monospacedDigit()
            } else { Text("Checking positions…") }
        }.font(.callout)
    }

    private var generator: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Find new puzzles").font(.title3.bold())
            if let source, !rows.isEmpty {
                Text(fromGame ? "Scan this completed game for both sides." :
                    "Scan both sides of \(Desk.count(rows.count, "game")) on this results page.")
                Text("Stockfish checks up to 12 candidates per batch and saves up to 5 with one verified move. Each completed check is saved automatically.")
                    .foregroundStyle(Desk.muted)
                if engine.url == nil {
                    AnalysisSettingsLink { Text("Connect Stockfish to generate puzzles") }
                } else {
                    HStack {
                        Button("Scan \(fromGame ? "game" : "page")", systemImage: "magnifyingglass") { scan(source) }
                        if canUseWorker {
                            Button("Scan on worker", systemImage: "server.rack") { scan(source, publicScan: true) }
                        }
                    }.buttonStyle(DeskButton()).disabled(work != nil || library.gameAnalysisActive)
                    if scanPriority == nil && (library.gameAnalysisActive || canUseWorker) {
                        Text(library.gameAnalysisActive ? "Scans are available after game analysis." :
                            "Use the worker only for public games. It receives positions and recent moves for this scan.")
                            .font(.callout).foregroundStyle(Desk.muted)
                    }
                }
            } else {
                Text("Open a completed game or filter the game list in a linked collection. Saved puzzles work offline.")
                    .foregroundStyle(Desk.muted)
            }
        }.deskPanel()
    }

    private func reload() async {
        do {
            history = try await store.exposure(games: library.games, practice: library.practice)
            deck = try await store.load()
        }
        catch { if !Task.isCancelled { notice = error.localizedDescription } }
    }

    private func start(_ puzzles: [ReferencePuzzle], reasons: [String: String] = [:]) {
        let puzzles = library.availableReferencePuzzles(puzzles)
        guard !busy, !puzzles.isEmpty else { return }
        recall = PuzzleRecall()
        completed = 0
        self.reasons = reasons
        unfamiliar = Set(puzzles.filter { deck?.isFresh($0, excluding: history) == true }.map(\.id))
        round = puzzles
        deck = nil
        notice = nil
        progress = nil
    }

    private func match() {
        guard !busy && !scoped else { return }
        run {
            let selected = try await store.personalized(games: library.games, analyses: library.analyses,
                practice: library.practice, sources: sources, engine: engine,
                canScan: { [library] in !library.gameAnalysisActive }) { progress = $0 }
            try Task.checkCancellation()
            if !selected.puzzles.isEmpty && !busy { start(selected.puzzles, reasons: selected.reasons) }
            else { notice = selected.message }
        }
    }

    private func scan(_ source: ReferenceSource, publicScan: Bool = false) {
        guard work == nil, !library.gameAnalysisActive, let session = engine.backgroundSession else { return }
        let priority = ReferenceScanPriority { [library, engine] in
            library.gameAnalysisActive || engine.workerHold != nil
        }
        scanPriority = priority
        run(publicScan: publicScan) {
            let result = try await store.generate(source: source, rows: rows, engine: engine, publicScan: publicScan,
                priority: priority, canScan: { [library, engine] in
                    engine.backgroundSession == session && (!publicScan || (engine.remotePuzzles && !library.temporary))
                }) { progress = $0 }
            try Task.checkCancellation()
            progress = result
            notice = result.more ? "Batch complete. Scan again to continue." : "Scan complete. Choose another page for more positions."
        }
    }

    private func run(publicScan: Bool = false, _ operation: @escaping @MainActor () async throws -> Void) {
        guard work == nil else { return }
        scanningOnWorker = publicScan
        progress = nil
        notice = nil
        work = Task {
            if publicScan { await refill.pauseForManualWork() }
            defer {
                work = nil
                scanPriority = nil
                scanningOnWorker = false
                if publicScan { refill.resumeAfterManualWork() } else { refill.inventoryChanged() }
            }
            do {
                try Task.checkCancellation()
                try await operation()
            }
            catch is CancellationError {
                if scanPriority == nil && library.gameAnalysisActive {
                    notice = "Paused for game analysis. Scan again to continue from saved checks."
                } else if publicScan, let message = engine.workerNotice {
                    notice = "\(message) Scan again to continue from saved checks."
                } else {
                    notice = Task.isCancelled ? "Paused. Completed checks are saved." : "Analysis changed. Scan again to continue."
                }
            }
            catch { notice = error.localizedDescription }
            if round.isEmpty { await Task { await reload() }.value }
        }
    }
}

struct ReferenceTurn: View {
    let seed: ReferencePuzzle
    let sources: [ReferenceSource]
    let remaining: Int
    let directed: Bool
    let reason: String?
    let leave: () -> Void
    let next: (PreviousPuzzle?) -> Void
    var invitation: ExampleInvitation? = nil
    var singleInvitation = false
    var cancelWait: (() -> Void)? = nil
    var nextNotice: String? = nil
    var daily: DailyReference? = nil
    var turnID: UUID? = nil
    var answered: (() -> Void)? = nil
    var checking: ((Bool) -> Void)? = nil
    var retrying: ((Bool) -> Void)? = nil
    var solutionShown: (() -> Void)? = nil
    var store = ReferencePuzzleStore.shared
    @State private var rewind = PuzzleRewind()
    @State private var attemptID = UUID()
    @Environment(\.trainingBoard) private var trainingBoard
    @Environment(Library.self) private var library
    @Environment(\.blindMix) private var blindMix
    @Environment(\.linkedAnalysis) private var destination
    @Environment(LocalEngine.self) private var engine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("replaySpeed") private var speed = ReplaySpeed.normal
    @State private var intro = PuzzleLeadIn()
    @State private var ply = 0
    @State private var replying = false
    @State private var flash: PracticeFlash?
    @State private var inspecting: PracticeMiss?
    @State private var retryReply: PracticeMiss?
    @State private var solvedLine: [String]?
    @State private var saved: ReferencePuzzle?
    @State private var blind: Bool?
    @State private var notice: String?
    @State private var work: Task<Void, Never>?
    @State private var retry = false
    @State private var hinted = false
    @State private var review = false
    @State private var expanded = false
    @State private var submitted: Move?
    @State private var attempt: Move?
    @State private var checked: Assessment?
    @State private var step = 0
    @State private var played = false
    @State private var savedIdea: (turn: LessonTurn, text: String)?
    @State private var playback: UUID?
    @State private var whyNot: WhyNotQuestion?
    @State private var original: ReferenceGame?
    @State private var originalPly = 0
    @State private var confirming = false
    private var puzzle: ReferencePuzzle { saved ?? seed }
    private var board: Position { puzzle.board }
    private var previous: Position? { puzzle.line.boards.dropLast().last }
    private var solution: [String]? { invitation?.example.solution }
    private var focused: Bool { invitation != nil && daily == nil && !blindMix }
    private var completedSet: Bool { invitation == nil && remaining == 1 && review }
    private var advanceTitle: String {
        if daily != nil { return "Next" }
        if singleInvitation { return "Done" }
        if invitation != nil { return "Next puzzle" }
        return remaining == 1 ? (review ? "Done" : "Skip retry") : "Next position"
    }

    private func requestFinish() {
        if completedSet { leave() }
        else { confirming = true }
    }

    private var opening: Bool {
        previous != nil && daily?.cursor.displayed != true && daily?.cursor.pending == nil && ply == 0 && !review && !retry
    }
    private var leading: Bool { intro.active && blind != nil && opening }
    private var locked: Bool { work != nil || replying || leading || rewind.locked }
    private var visibleOutcome: UUID? {
        guard blind != nil, !locked, original == nil, cancelWait == nil, review || retry || flash?.mark == .miss else { return nil }
        return invitation?.id
    }
    private var solved: Bool { solvedLine != nil || (checked?.stable == true && checked?.grade == .sound) }
    private var canExplore: Bool {
        review && solved && !locked && playback == nil && cancelWait == nil && original == nil &&
            destination != nil && destination?.wrappedValue == nil && (try? analysis(at: replay).canPlay) == true
    }
    private var history: PuzzleHistory {
        // The published solution also contains replies the player hasn't seen.
        let shown = max(0, ply - (replying ? 1 : 0))
        return PuzzleHistory(root: board, previous: previous, setup: puzzle.line.moves.last,
                             moves: Array((solution ?? []).prefix(shown)))
    }
    private var replay: Replay {
        Replay(position: board, line: reviewLine, step: step, limit: 255, comparisonFrom: solution == nil ? 0 : nil)
    }

    private var threatAccess: ThreatAccess {
        // The explicit analysis link can revisit the miss after takeback.
        // The practice board itself still requires review before showing threats.
        guard review || (retry && attempt != nil), !locked, original == nil, cancelWait == nil else { return .hidden }
        if let turnID, library.practice.daily?.current == .reference(turnID) { return .feedback }
        return .review
    }

    private func displayedFrame(_ history: PuzzleHistory, before: Bool, feedback: Replay?) -> ReplayFrame {
        if let frame = feedback {
            return ReplayFrame(position: frame.position, ply: frame.current, lastMove: frame.highlight)
        }
        if let submitted {
            let current = history.frame()
            return ReplayFrame(position: current.position.playing(submitted), ply: current.ply + 1, lastMove: submitted)
        }
        return history.frame(stepsBack: before ? 1 : rewind.distance)
    }

    var body: some View {
        let history = self.history
        let before = intro.showsPrevious(enabled: opening, speed: speed, reduceMotion: reduceMotion)
        let result = review ? replay : nil
        let frame = displayedFrame(history, before: before, feedback: result)
        let prior = review ? (result?.previous ?? previous) : history.frame().position
        let access = threatAccess
        let answering = blind != nil && original == nil && !review && submitted == nil && !locked && cancelWait == nil
        let action: ((Move) -> Void)? = answering ? { commit($0) } : nil
        let physical = TrainingTurn(id: "\(attemptID)-\(ply)", position: frame.position,
                                    phase: answering ? .answer : replying ? .reply :
                                        leading || rewind.locked || flash?.mark == .miss ? .leadIn :
                                        work != nil && !review ? .checking : .feedback,
                                    previous: answering ? history.prior : nil,
                                    lastMove: answering ? frame.lastMove : nil,
                                    showingHint: answering && hinted, play: action)
        let active = blind != nil && original == nil && cancelWait == nil
        let checkingMove = submitted != nil && work != nil && solution == nil
        let retryPrompt = retry && !review && !checkingMove && !replying && blind != nil
        let reviewing = active && result != nil
        TrainingLayout(inspectorWidth: TrainingInspector.practice, practice: true,
                       physical: active ? physical : nil, feedback: reviewing) {
            if let original {
                GameReplayBoard(reference: original, side: board.turn, ply: originalPly) {
                    originalPly = min(original.moves.count, originalPly + 1)
                }
                .onChange(of: originalPly, initial: true) { _, index in
                    Task { _ = try? await store.expose(original.positions[index]) }
                }
            } else if blind != nil {
                playingBoard(frame: frame, before: before, answerMove: action)
                    .disabled(cancelWait != nil)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } inspector: {
            VStack(alignment: .leading, spacing: reviewing ? PracticeResult.spacing : 14) {
                if let cancelWait {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Preparing the next puzzle…").font(.headline)
                    }
                    Text("Checking up to 15 candidates with your current filters.").foregroundStyle(Desk.muted)
                    HStack(spacing: 8) {
                        Button("Cancel", action: cancelWait).keyboardShortcut(.cancelAction)
                        FinishSessionButton(finish: requestFinish)
                    }.buttonStyle(DeskButton(wide: true))
                } else if let original {
                    sourceControls(original)
                } else {
                    if !review, invitation == nil && daily == nil { Text("\(remaining) remaining").foregroundStyle(Desk.muted) }
                    if leading {
                        Text("Opponent’s move").font(focused ? .displayTitle : .title3.bold())
                    } else if retryPrompt {
                        retryControls(count: history.count)
                    } else if rewind.locked {
                        PuzzleHistoryHeading(rewind: rewind, count: history.count,
                                             font: focused ? .displayTitle : .title3.bold())
                        if !focused && ply > 0 { hintActions }
                    } else if let result {
                        feedback(result)
                    } else if checkingMove {
                        MoveCheckProgress()
                    } else if blindMix && ply == 0 && !retry {
                        MixPrompt(turn: board.turn, hint: { commit(nil) }, skip: { next(nil) })
                            .disabled(locked || blind == nil)
                    } else {
                        entry
                        if !focused && !retry { hintActions }
                    }
                    if !retry, !review, !checkingMove, !replying, !leading, work == nil || submitted != nil, blind != nil {
                        if history.count > 0 {
                            PuzzleMoveControls(rewind: rewind, count: history.count)
                        }
                        if focused {
                            Divider()
                            hintActions
                        }
                        PreviousPuzzleButton(position: board, current: history.frame().position)
                    }
                    if let notice { Text(notice).foregroundStyle(Desk.accent) }
                    // Hints and source-game lookups run without the move-check row.
                    if work != nil, submitted == nil || review { ProgressView().controlSize(.small) }
                    if daily == nil, invitation != nil, !blindMix || review || retry {
                        if let nextNotice { Text(nextNotice).foregroundStyle(Desk.muted) }
                    }
                    if !review, singleInvitation {
                        WorkspaceBackButton("Back to practice", wide: true) { leave() }.disabled(locked)
                    } else if !review, focused || (invitation == nil && daily == nil) {
                        Spacer(minLength: 12)
                        Divider()
                        FinishSessionButton(finish: requestFinish)
                            .help("End session (Esc)")
                            .keyboardShortcut(.cancelAction)
                            .disabled(locked)
                    }
                }
            }
            .buttonStyle(DeskButton())
            .disabled(!review && submitted != nil && cancelWait == nil)
        } footer: {
            if active && review {
                feedbackActions
            }
        }
        .navigationTitle(original == nil ? "Practice" : "Source game")
        .onChange(of: retry && !review && submitted == nil) { _, unfinished in retrying?(unfinished) }
        .practiceKey(.escape, when: (completedSet || (review && singleInvitation)) &&
                        daily == nil && original == nil && !locked, action: leave)
        .onChange(of: visibleOutcome, initial: true) { _, id in
            guard let id, let invitation, invitation.id == id else { return }
            // Capture display time here, even if the reference store is busy.
            // A fast Next must not cancel a feedback write already earned.
            let shown = Date.now
            Task {
                do {
                    if let event = try await store.recordExampleFeedback(invitation, at: shown), event.qualifies {
                        try await library.registerExampleFeedback([event], from: store)
                    }
                } catch {
                    library.problem = "Couldn’t save when puzzle feedback appeared. Your original result is unchanged."
                }
            }
        }
        .toolbar {
            if daily == nil, original == nil, blindMix || (review && cancelWait == nil && !singleInvitation && !completedSet) {
                MixFinish(disabled: locked, finish: requestFinish)
            }
        }
        .confirmSessionEnd(isPresented: $confirming, finish: leave)
        .threatReview(frame.position, previous: prior, access: access, settled: review, offlineOnly: solution != nil)
        .whyNot($whyNot, physical: active ? physical : nil, threatAccess: access)
        .practiceReply($inspecting, physical: active ? physical : nil)
        .onChange(of: seed.id) { whyNot = nil }
        .onChange(of: attemptID) { whyNot = nil }
        .task {
            if let daily {
                guard blind == nil else { return }
                restore(daily.cursor)
                blind = invitation != nil
                if let pending = daily.cursor.pending, let move = board.parse(pending) { commit(move, resuming: true) }
                return
            }
            if invitation != nil { blind = true; return }
            do { blind = try await store.expose(board) && !directed }
            catch { notice = error.localizedDescription }
        }
        .task(id: lessonTurn) {
            guard let turn = lessonTurn else { return }
            let note = await Self.lesson(puzzle, turn)
            if !Task.isCancelled { savedIdea = note.map { (turn, $0) } }
        }
        .task(id: replying) {
            guard replying else { return }
            AccessibilityNotification.Announcement(PracticeMark.correct.label).post()
            do { try await Task.sleep(for: PracticeMark.feedbackDelay) }
            catch { return }
            replying = false
        }
        .onDisappear { work?.cancel() }
    }

    private struct LessonTurn: Equatable {
        let puzzle: String
        let attempt: UUID
        let published: [String]?
        let ply: Int
        let check: Assessment?
        let missed: Move?
        let yourLine: Bool
    }

    private var lessonTurn: LessonTurn? {
        let published = solvedLine ?? solution
        guard let ply = PracticeLesson.turn(in: published, step: step, revealed: review) else { return nil }
        // A root proof must never explain a later miss in a published line.
        let missed = retry && !solved && self.ply == ply && (published != nil || checked?.grade == .miss)
            ? attempt : nil
        if played, solvedLine == nil, missed == nil, published == nil {
            guard solved, let checked, checked.playedLine.first == attempt?.uci else { return nil }
        }
        if published == nil, attempt != nil, checked?.grade == nil { return nil }
        return LessonTurn(puzzle: puzzle.id, attempt: attemptID, published: published, ply: ply,
                          check: !played && checked?.grade == .sound ? nil : checked,
                          missed: missed, yourLine: played)
    }

    private nonisolated static func lesson(_ puzzle: ReferencePuzzle, _ turn: LessonTurn) async -> String? {
        if turn.yourLine, let missed = turn.missed {
            return PracticeLesson.revealedMiss(for: puzzle, published: turn.published, at: turn.ply,
                                               move: missed, checked: turn.check)
        }
        return PracticeLesson.idea(for: puzzle, published: turn.published, at: turn.ply, checked: turn.check,
                                   missed: turn.missed)
    }

    private func restore(_ state: ReferenceCursor) {
        ply = state.ply
        retry = state.retry
        guard state.pending == nil, state.answered else { return }
        attempt = state.move.flatMap(history.frame().position.parse)
        checked = state.checked
        if state.solved, let solution, let move = state.move {
            solvedLine = Array(solution.prefix(ply)) + [move]
        }
        if !state.missedLatest(inCombination: solution != nil) {
            review = true
            played = state.move != puzzle.best
            step = ply + 1
            if solved, let attempt {
                submitted = attempt
                flash = .restoredCheck
            }
        } else {
            // The previous display already gave feedback. Resume ready to play.
            prepareRetry(attempt)
        }
    }

    private func advance() {
        guard review || retry else { next(nil); return }
        let prefix = Array((solution ?? []).prefix(ply))
        let moves = solvedLine ?? (prefix + [attempt?.uci].compactMap { $0 })
        next(PreviousPuzzle(root: puzzle.line, played: moves,
                            solution: solvedLine ?? solution ?? puzzle.proof?.choices.first?.bestLine ?? [],
                            reference: true, puzzleLine: solution != nil))
    }

    private var reviewLine: [String] {
        if let solvedLine { return solvedLine }
        if let solution {
            if played, let attempt { return Array(solution.prefix(ply)) + [attempt.uci] }
            return solution
        }
        if played { return checked?.playedLine ?? [attempt?.uci].compactMap { $0 } }
        return puzzle.proof?.choices.first?.bestLine ?? []
    }

    private func playingBoard(frame: ReplayFrame, before: Bool, answerMove: ((Move) -> Void)?) -> some View {
        // Keep the same board and ply through grading. Remounting for review
        // interrupts a final capture and loses the drag's animation suppression.
        let hint = answerMove != nil && hinted ? (solution.flatMap { $0.indices.contains(ply) ? frame.position.parse($0[ply]) : nil } ?? puzzle.solution) : nil
        let play: ((Move) -> Void)? = answerMove != nil ? answerMove :
            canExplore ? { explore($0, from: frame.position) } : nil
        return ChessBoard(position: frame.position, side: board.turn, highlight: frame.lastMove,
                   replayPly: frame.ply,
                   hintSquare: hint?.from, inspectPieces: review, play: play)
            .environment(\.playingSolution, playback != nil)
            .transformEnvironment(\.practiceMark) { if replying { $0 = .correct } }
            .practiceFlash(frame.ply == ply + 1 && frame.lastMove == submitted && playback == nil && !rewind.locked ? flash : nil,
                           retry: takeBack)
            .task {
                guard intro.active else { return }
                if before, let previous { _ = try? await store.expose(previous) }
                await intro.start(from: previous, move: puzzle.line.moves.last, to: board,
                                  enabled: opening, speed: speed, reduceMotion: reduceMotion)
                if let turnID, daily?.cursor.displayed == false {
                    try? await store.displayDailyReference(turnID)
                }
            }
            .onChange(of: frame.position) { _, shown in
                if review || submitted != nil { Task { _ = try? await store.expose(shown) } }
            }
    }

    // A move on a solved board belongs only to the temporary analysis tree.
    private func explore(_ move: Move, from position: Position) {
        let frame = replay
        guard canExplore, frame.position == position else { return }
        do {
            try destination?.openAnalysis(try analysis(at: frame), adding: move, from: position,
                                          side: board.turn, reference: true, threatAccess: threatAccess)
        } catch { notice = "Couldn’t replay this position." }
    }

    private func analysis(at frame: Replay) throws -> AnalysisBoard {
        try AnalysisBoard(line: puzzle.line, continuation: Array(reviewLine.prefix(frame.current)))
    }

    @ViewBuilder private var entry: some View {
        if focused && !replying {
            TurnHeading(turn: board.turn).accessibilityAddTraits(.isHeader)
        } else {
            Text(replying ? "Good move" : "\(board.turn.rawValue.capitalized) to move").font(.title3.bold())
        }
    }

    @ViewBuilder private var hintActions: some View {
        if ply > 0 && !replying {
            if rewind.locked {
                Text("Return to your turn to play.").foregroundStyle(Desk.muted)
            } else {
                Label { Text("Keep going") } icon: { ResultBadge.correct.icon(diameter: 14) }
                    .foregroundStyle(Desk.mint)
            }
        }
        HintButton(scored: true) { commit(nil) }
            .disabled(locked || blind == nil || hinted)
            .buttonStyle(DeskButton(wide: true, inset: 6))
    }

    private func retryControls(count: Int) -> some View {
        RetryPrompt(turn: board.turn, status: invitation == nil ? "Retry · Score and review date unchanged" :
                        "Unscored retry · First miss kept",
                    rewind: rewind, count: count, hinted: hinted, hint: { hinted = true }, reveal: showSolution) {
            if let attempt {
                if let retryReply {
                    Button("Show reply", systemImage: "arrowshape.turn.up.left") { inspecting = retryReply }
                }
                AnalysisLink(title: "Analyze from here", side: board.turn, reference: true, style: .inherited) {
                    let shown = Array((solution ?? []).prefix(ply)) + [attempt.uci]
                    return try AnalysisBoard(line: puzzle.line, continuation: shown)
                }
            }
            Button(advanceTitle, systemImage: "arrow.right", action: advance)
                .practiceKey("s", action: advance)
                .practiceKey("n", action: advance)
                .help(advanceTitle + " (S or N)")
        }
        .practiceKey("v", when: !locked, action: showSolution)
        .disabled(work != nil)
    }

    private func prepareRetry(_ move: Move?) {
        attempt = move
        hinted = move == nil
        retryReply = move.flatMap { move in
            let cached = checked ?? (ply == 0 ? puzzle.cached(move) : nil)
            return PracticeMiss(root: puzzle.line, prefix: Array((solution ?? []).prefix(ply)),
                                move: move.uci, expected: solution?[ply] ?? puzzle.best,
                                assessment: cached, published: solution != nil)
        }
    }

    private func takeBack() {
        guard !locked, !review, flash?.mark == .miss, let submitted else { return }
        // The grade is already saved. Change the prompt only once the pieces return.
        retry = true
        prepareRetry(submitted)
        flash = nil
        self.submitted = nil
        attemptID = UUID()
    }

    private func showSolution() {
        flash = nil
        notice = nil
        played = false
        review = true
        // The published continuation can be many moves long. Stop on the
        // first move at this decision, including a late miss in a combination.
        step = ply + 1
        playback = nil
    }

    private var canRetry: Bool { retry && !solved && !puzzle.retired }

    private func tryAgain() {
        guard review, canRetry, !locked else { return }
        playback = nil
        expanded = false
        played = false
        submitted = nil
        prepareRetry(attempt)
        hinted = false
        review = false
        attemptID = UUID()
    }

    private func commit(_ move: Move?, resuming: Bool = false) {
        guard let blind, !locked, !review, submitted == nil, original == nil, cancelWait == nil else { return }
        let context = resuming ? nil : trainingBoard?.interaction
        flash = nil
        submitted = move
        notice = nil
        checking?(true)
        work = Task {
            defer { work = nil; checking?(false) }
            do {
                if let invitation, let solution {
                    let progress = try await store.playExample(invitation, at: ply, move: move, context: context)
                    if progress != .reply { answered?() }
                    switch progress {
                    case .reply:
                        attempt = nil
                        retryReply = nil
                        submitted = nil
                        hinted = false
                        replying = true
                        ply += 2
                    case .missed:
                        if move == nil {
                            retry = true
                            hinted = true
                            attemptID = UUID()
                        } else { flash = PracticeFlash(mark: .miss) }
                    case .solved:
                        guard let move else { return }
                        solvedLine = Array(solution.prefix(ply)) + [move.uci]
                        step = ply + 1
                        review = true
                        flash = PracticeFlash(mark: .correct)
                    }
                    return
                }
                let result: Assessment?
                if let move {
                    if let turnID { try await store.submitDailyReference(turnID, move: move, context: context) }
                    do { result = try await engine.checkReference(puzzle, move: move) }
                    catch {
                        try Task.checkCancellation()
                        result = nil
                        notice = "Engine check unavailable. This move stays ungraded."
                    }
                } else { result = nil }
                try Task.checkCancellation()
                let update: ReferencePuzzle
                if let invitation {
                    update = try await store.answerExample(invitation, move: move, result: result, retry: retry, context: context)
                } else {
                    update = try await store.answer(puzzle, move: move, result: result, blind: blind, retry: retry,
                                                    turnID: turnID, context: context)
                    NotificationCenter.default.post(name: .referenceReviewsChanged, object: nil)
                }
                answered?()
                saved = update
                checked = result
                if move != nil, let result, result.stable, let grade = result.grade {
                    flash = PracticeFlash(mark: grade == .sound ? .correct : .miss)
                }
                if move == nil {
                    hinted = true
                    retry = true
                    attemptID = UUID()
                } else if flash?.mark != .miss {
                    attempt = move
                    played = move?.uci != puzzle.best
                    review = true
                    step = 1
                }
            } catch {
                submitted = nil
                notice = error.localizedDescription
            }
        }
    }

    private var resultTitle: String {
        if solvedLine != nil { return retry ? "Solved on retry" : "Puzzle solved" }
        if let attempt, retry, solution != nil || checked?.grade == .miss {
            let reason: PuzzleFeedback = solution == nil
                ? .miss(checked?.puzzleFeedback)
                : .publishedMiss(at: ply, cached: puzzle.cached(attempt))
            return reason == .differentSolution ? "Off the line" : reason.title
        }
        if checked?.practiceFeedback == .stillWinning { return PuzzleFeedback.stillWinning.title }
        if solved { return attempt?.uci == puzzle.best ? "Best move" : PuzzleFeedback.goodAlternative.title }
        return retry ? "First attempt missed" : "Ungraded"
    }

    // For an imported puzzle, compare at the missed decision. The saved
    // engine proof belongs to the root and may have a different reply.
    private func comparison(playedSAN: String?) -> PracticeComparison? {
        guard let attempt, let playedSAN, solvedLine == nil else { return nil }
        let move: String
        if let solution {
            guard solution.indices.contains(ply), solution[ply] != attempt.uci,
                  let frames = board.replay(solution) else { return nil }
            move = frames[ply].san
        } else {
            guard let best = puzzle.solution, attempt != best, checked != nil else { return nil }
            move = board.san(best)
        }
        return PracticeComparison(move: move, played: playedSAN, showingBest: !played, ply: ply) {
            played = false
            step = ply + 1
            playback = nil
        } yourLine: {
            played = true
            step = ply + 1
            playback = nil
        }
    }

    // A Lichess line can advance past the decision covered by the stored root proof.
    static func question(_ puzzle: ReferencePuzzle, published: [String]?, ply: Int, revealed: Bool,
                         replayStep: Int? = nil, solved: Bool = false) -> WhyNotQuestion? {
        WhyNotQuestion.after(line: puzzle.line, solution: published ?? [puzzle.best], ply: ply,
                             revealed: revealed, replayStep: replayStep, solved: solved)
    }

    @ViewBuilder private func feedback(_ replay: Replay) -> some View {
        // In a solved combination, attempt may still be the earlier miss.
        let san = (solvedLine == nil ? attempt : submitted).map(history.frame().position.san)
        let comparison = self.comparison(playedSAN: san)
        PracticeResult(title: resultTitle, san: san)
        if let savedIdea, savedIdea.turn == lessonTurn {
            ExplanationText(savedIdea.text, at: board, lines: [reviewLine])
                .practiceExplanation()
                .id(savedIdea.text)
                .onAppear {
                    if retry, !played, solvedLine == nil || solvedLine == solution { solutionShown?() }
                }
        } else if checked?.practiceFeedback == .stillWinning, let detail = checked?.practiceDetail {
            Text(detail).practiceExplanation()
        } else if solution == nil, attempt != nil, checked?.grade == nil {
            Text(retry ? "Your retry was ungraded." : "There was no verified comparison for this move.").practiceExplanation()
        } else if solution != nil, retry, !solved {
            Text("This puzzle checks the published line. Another move may also work.").practiceExplanation()
        }
        replay.practiceControls($step, playback: $playback, comparison: comparison,
                                played: replay.current == ply + 1 ? san : nil)
        // An alternate mate can end a published combination early.
        let shown = solvedLine ?? solution
        let canSpar = solved || !played || comparison != nil
        PracticeMore(sparring: canSpar ? PracticeSparring(playback: $playback, line: puzzle.line) : nil,
                     expanded: $expanded) {
            if let question = Self.question(puzzle, published: shown, ply: ply,
                                            revealed: review && (!played || comparison != nil || solvedLine != nil),
                                            replayStep: reviewLine == shown ? step : nil, solved: solvedLine != nil) {
                WhyNotButton {
                    playback = nil
                    whyNot = question
                }
            }
            AnalysisLink(title: "Analyze from here", side: board.turn, reference: true, style: .inherited) {
                try analysis(at: replay)
            }
            .disabled(playback != nil)
        }
        .disabled(locked)
        if expanded {
            Divider()
            if canExplore {
                Text("Or play a move on the board to analyze it.").font(.callout).foregroundStyle(Desk.muted)
            }
            sourceDetails
        }
    }

    private var feedbackActions: some View {
        FeedbackActions {
            VStack(alignment: .leading, spacing: 4) {
                if retry && solved { Text("Unscored retry · first miss kept") }
                if puzzle.retired { Text("Another move works. This position has left the set.") }
                if let due = puzzle.due {
                    Text("Next review · \(due.formatted(date: .abbreviated, time: .omitted))")
                }
                if let origin = mainOrigin { sourceLink(origin) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(.callout).foregroundStyle(Desk.muted)
            PracticeActions(retry: canRetry ? { tryAgain() } : nil, nextTitle: advanceTitle, next: advance)
                .disabled(locked)
        }
    }

    private var mainOrigin: ReferenceOrigin? {
        puzzle.origins.first { origin in sources.contains { $0.id == origin.digest } } ?? puzzle.origins.first
    }

    @ViewBuilder private var sourceDetails: some View {
        if invitation == nil && daily == nil { Text("\(remaining) remaining").foregroundStyle(Desk.muted) }
        if solution != nil, reviewLine.count > 1, let frames = board.replay(reviewLine) {
            Text(frames.map(\.san).joined(separator: "  ")).font(.headline)
        }
        if solution == nil, played, checked == nil, let best = puzzle.solution {
            Text("Solution · \(board.san(best))").font(.headline)
        }
        if let reason {
            Text("Why this position").font(.headline)
            Text(reason).foregroundStyle(Desk.muted)
        }
        Text(puzzle.proof?.exact == true ? "Local tables" : puzzle.engine).font(.caption).foregroundStyle(Desk.muted)
        let main = mainOrigin
        ForEach(puzzle.origins.filter { $0 != main }, id: \.self) { origin in
            sourceLink(origin)
        }
    }

    @ViewBuilder private func sourceLink(_ origin: ReferenceOrigin) -> some View {
        if invitation?.example.fromCSV == true {
            Text(origin.label)
        } else if let source = sources.first(where: { $0.id == origin.digest }) {
            Button {
                work = Task {
                    defer { work = nil }
                    do {
                        playback = nil
                        originalPly = origin.ply
                        original = try await source.replay(origin, matching: board)
                    } catch { notice = error.localizedDescription }
                }
            } label: {
                HStack(spacing: 5) {
                    // A transposition can come from a different move number.
                    Text(origin == puzzle.origins.first ? "\(origin.label) · Move \(board.fullmoveNumber)" : origin.label)
                        .lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true)
                }
                .foregroundStyle(Desk.segmentText)
            }
            .buttonStyle(BoardControlStyle())
            .help("Open \(origin.label) · \(source.name) · game \(origin.row) · ply \(origin.ply)")
            .disabled(work != nil)
        } else {
            Text("\(origin.label) · Offline").lineLimit(1)
                .help("\(origin.label) · game \(origin.row) · ply \(origin.ply)")
        }
    }

    @ViewBuilder private func sourceControls(_ game: ReferenceGame) -> some View {
        WorkspaceBackButton("Back to solution", wide: true) { original = nil }
        Text("Source game").font(.title3.bold())
        HStack {
            Button("Previous") { originalPly = max(0, originalPly - 1) }
                .disabled(originalPly == 0).keyboardShortcut(.leftArrow, modifiers: [])
            Spacer()
            Text("\(originalPly) / \(game.moves.count)").monospacedDigit()
            Spacer()
            Button("Next") { originalPly = min(game.moves.count, originalPly + 1) }
                .disabled(originalPly == game.moves.count).keyboardShortcut(.rightArrow, modifiers: [])
        }
        AnalysisLink(title: "Analyze from here", side: board.turn, reference: true) {
            try AnalysisBoard(reviewing: game, ply: originalPly)
        }
    }
}
