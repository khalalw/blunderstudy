import SwiftUI
import TrainerCore

/// Commentary follows the selected move. A graph point and a practice
/// decision each have stricter requirements than a saved observation.
struct GameCommentary: View {
    let item: LibraryGame
    let library: Library
    let index: Int
    var showCapture: (([String]) -> Void)?
    @Environment(\.threatDisplay) private var display

    @State private var commentary: Commentary?

    struct Request: Equatable, Sendable {
        let gameID: String
        let imported: Date
        let index: Int
        let version: Int?
        let refuted: Set<Move>
        let inReport: Bool
        let showsOpeningNames: Bool

        @concurrent func load(game: Game, analysis: GameAnalysis?) async -> Commentary? {
            guard showsOpeningNames, !Task.isCancelled,
                  let note = game.reviewNote(at: index, analysis: analysis, inReport: inReport, refuted: refuted)
            else { return nil }
            var fallback = note.score
            if fallback == nil, analysis?.reportMove(at: index) != nil {
                fallback = game.reviewNote(at: index, analysis: nil, inReport: false, refuted: refuted)?.text
            }
            guard !Task.isCancelled else { return nil }
            return Commentary(request: self, note: note, fallback: fallback)
        }
    }

    struct Commentary: Sendable {
        let request: Request
        let note: ReviewNote
        let fallback: String?
    }

    private var refuted: Set<Move> {
        guard item.game.moves.indices.contains(index), let display, display.position == item.game.positions[index + 1],
              case .verified(let traps, _) = display.status else { return [] }
        return Set(traps.map(\.0))
    }

    func request(refuted: Set<Move>) -> Request {
        Request(gameID: item.id, imported: item.imported, index: index, version: library.analysisVersion(for: item.id),
                refuted: refuted, inReport: showCapture != nil, showsOpeningNames: library.showsOpeningNames)
    }

    var body: some View {
        let request = request(refuted: refuted)
        let analysis = library.analyses[item.id]
        VStack(alignment: .leading, spacing: 8) {
            if let commentary, commentary.request == request {
                content(commentary, analysis: analysis)
            }
        }
        .task(id: request) { [game = item.game] in
            let result = await request.load(game: game, analysis: analysis)
            guard !Task.isCancelled else { return }
            commentary = result
        }
    }

    @ViewBuilder private func content(_ commentary: Commentary, analysis: GameAnalysis?) -> some View {
        let game = item.game
        let note = commentary.note
        let mine = game.positions[index].turn == item.side
        if showCapture == nil, !mine, analysis?.reportMove(at: index) == nil {
            Text("Opponent · \(game.san[index])").font(.headline)
        }
        if let review = analysis?.reportMove(at: index) {
            let result = review.assessment
            ExplanationText(note.text, at: game.positions[index], lines: [result.bestLine, result.playedLine],
                            fallback: commentary.fallback)
                .font(.callout)
                .help(review.reviewDetails)
            if let showCapture, let lesson = note.exchangeLesson {
                DisclosureGroup(lesson.title) {
                    VStack(alignment: .leading, spacing: 6) {
                        ExplanationText(lesson.detail, at: game.positions[index], lines: [result.playedLine]).font(.callout)
                        Text("This counts exchanges on one square. The full line also considers counterplay.")
                            .font(.caption).foregroundStyle(Desk.muted)
                        Button("See capture", systemImage: "play.fill") { showCapture(result.playedLine) }
                            .buttonStyle(QuietButton())
                    }.padding(.top, 4)
                }.id(Exercise.game(item.id, index))
            }
        } else {
            Text(note.text).font(.callout)
        }
    }
}

/// Both inspectors replay from the board before the selected move. Only the
/// first move of the Played line is guaranteed to match the game.
struct ReviewLines: View {
    let library: Library
    let item: LibraryGame
    let index: Int
    let review: ReviewedMove
    @Binding var line: [String]?
    @Binding var step: Int

    var body: some View {
        let result = review.assessment
        let mover = item.game.positions[index].turn
        let same = result.best == result.playedLine.first
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Stockfish lines")
                Spacer()
                if let change = result.replayComparison(mover: mover) {
                    Text("White’s score \(change)").monospacedDigit()
                        .accessibilityLabel("White evaluation \(change)")
                }
            }.font(Desk.caption).foregroundStyle(.secondary)
            let reply = index + 1
            if item.game.moves.indices.contains(reply), result.playedLine.count > 1,
               item.game.moves[reply].uci != result.playedLine[1] {
                Text("In the game · \(item.game.san[index]) \(item.game.san[reply])")
                    .font(.callout.weight(.medium))
            }
            row(same ? "Played · best" : "Played", moves: result.playedLine)
                .help("The move from the game followed by Stockfish’s suggested continuation")
            if !same {
                row("Best", moves: result.bestLine)
            } else if let other = result.comparison?.otherLine, !other.isEmpty {
                row("Next best", moves: other)
            }
            if let mate = result.mateOpportunity, mate != result.bestLine, mate != result.playedLine {
                row("Mate", moves: mate)
            }
        }
        .onChange(of: "\(item.id)-\(index)-\(review.checked.timeIntervalSinceReferenceDate)", initial: true) {
            if mover == item.side { library.revealedSolution(.game(item.id, index)) }
        }
    }

    @ViewBuilder private func row(_ title: String, moves: [String]) -> some View {
        let steps = item.game.positions[index].replayForDisplay(Array(moves.prefix(5)))
        if !steps.isEmpty {
            let san = steps.map(\.san).joined(separator: " ")
            Button {
                line = moves
                step = 1
            } label: {
                HStack {
                    Text(title).font(Desk.caption).frame(minWidth: 44, alignment: .leading).fixedSize()
                    Text(san).font(.callout.monospaced()).lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: "play.fill").font(.caption)
                }
                .padding(8).background(line == moves ? Desk.accent.opacity(0.13) : Desk.inset)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(san)")
            .accessibilityHint(moves == review.assessment.playedLine ?
                "Game move followed by Stockfish’s suggested replies" : "Replay this alternative from Stockfish")
            .accessibilityAddTraits(line == moves ? .isSelected : [])
        }
    }
}

struct GameReportView: View {
    let library: Library
    let item: LibraryGame
    let ply: Int
    let go: (Int) -> Void
    @Binding var line: [String]?
    @Binding var step: Int
    @Binding var blind: [Int]
    @Binding var whyNot: WhyNotQuestion?
    let plan: GamePractice?
    let punish: (MistakeEpisode) -> Void
    @Environment(LocalEngine.self) private var engine
    @Environment(\.analysisHold) private var hold
    @State private var section = 0
    @State private var moveScroll = ScrollPosition(edge: .top)
    @State private var request: UUID?
    @State private var draft = [Int: Double]()
    @State private var drafting = false
    @State private var error: String?

    private var game: Game { item.game }
    private var report: GameReport { GameReport(item: item, analysis: library.analyses[item.id]) }

    var body: some View {
        let report = report
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Game report").font(.headline)
                Spacer()
                if library.showsOpeningNames {
                    Text("\(report.measured) / \(game.moves.count) scored").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if !library.showsOpeningNames {
                HiddenOpening(library: library)
                Text("Finish practice to see engine lines and evaluations.").foregroundStyle(.secondary)
                Spacer()
            } else {
                if let name = game.openingName {
                    Text(name).font(.callout).lineLimit(3)
                }
                if section != 0 { ThreatControls() }
                SegmentedChoice(title: "Report section", selection: $section,
                                options: [("Moves", 0), ("Time use", 1), ("Decisions", 2)])
                    .disabled(request != nil)
                    .onChange(of: section) { line = nil }
                if section == 2 {
                    MomentView(library: library, item: item, ply: ply, go: go, line: $line, step: $step)
                } else if section == 1 {
                    TimeUseView(item: item, ply: ply, go: go)
                } else {
                    moves(report)
                }
            }
        }
        .deskPanel(14).frame(width: 312)
    }

    @ViewBuilder private func moves(_ report: GameReport) -> some View {
        let queued = library.analyses[item.id]?.state == .queued
        let estimates = request == nil ? library.draftScores(for: item, using: engine) : draft
        let graph = ReportPreview(report: report, boardScores: estimates)
        let mistakes = report.mistakes(in: item)
        VStack(alignment: .leading, spacing: 10) {
            if request != nil {
                HStack {
                    if let hold {
                        Text(hold.rawValue).font(.callout)
                    } else {
                        ProgressView().controlSize(.small)
                        Text(drafting ? "Drawing a draft…" : "Verifying both sides…")
                    }
                    Spacer()
                    Button("Stop") { request = nil; draft.removeAll(); drafting = false }
                }
            } else if queued && engine.url != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    let both = library.analyses[item.id]?.analyzesBothSides == true
                    Text(hold?.rawValue ?? (both ? "Analyzing both sides…" : "Analyzing your moves…")).font(.callout)
                    Spacer()
                }
            } else if !report.missing.isEmpty {
                if engine.url == nil {
                    AnalysisSettingsLink { Text("Connect Stockfish to fill gaps") }
                } else {
                    Button(report.missing.count == game.moves.count ? "Build report" : "Complete report") {
                        error = nil
                        draft.removeAll()
                        drafting = true
                        request = UUID()
                    }.buttonStyle(DeskButton(primary: mistakes.isEmpty, wide: true))
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.secondary) }
            if !mistakes.isEmpty {
                Button("Learn from mistakes (\(mistakes.count))", systemImage: "arrow.counterclockwise") {
                    line = nil
                    blind = mistakes
                }
                .buttonStyle(DeskButton(primary: plan?.decisions.isEmpty != false, wide: true))
                .disabled(request != nil)
                .accessibilityHint("Replay your mistakes without a score")
            }
            ScoreGraph(points: graph.points, provisional: graph.provisional, phases: phaseMarkers,
                       ply: ply, go: go, selectBoard: selectBoard)
            if !graph.provisional.isEmpty {
                Text("Draft · \(graph.provisional.count) unverified points. Dashed segments show estimates.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if ply > 0 {
                        let index = ply - 1
                        HStack {
                            Text(moveLabel(index)).font(.system(size: 16, weight: .semibold))
                            let job = library.analyses[item.id]
                            let mark = game.quality(at: index, analysis: job)
                            if let mark { QualityMark(quality: mark).accessibilityHidden(true) }
                            if let label = game.missedChance(at: index, analysis: job)?.rawValue ?? mark?.rawValue {
                                Text(label).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        let analysis = library.analyses[item.id]
                        let row = analysis?.disputed(index) == false ? analysis?.reportMove(at: index) : nil
                        GameCommentary(item: item, library: library, index: index) { moves in
                            line = moves
                            step = 2
                        }
                        if let job = library.analyses[item.id], job.hasEnding(at: index) {
                            EndingComparison(item: item, job: job, index: index, explaining: true)
                                .id("\(index)-\(job.generation)")
                        }
                        ThreatControls()
                        let myMistake = game.positions[index].turn == item.side && report.turningPoints.contains(index)
                        if myMistake {
                            GameAccountButton(library: library, exercise: .game(item.id, index))
                        }
                        if let episode = library.analyses[item.id]?.episode(at: index) {
                            ReviewEpisode(library: library, episode: episode, plan: plan, punish: punish)
                                .disabled(request != nil)
                        }
                        if let row, row.assessment.hasReviewLines {
                            comparison(row, index: index, decision: Decision(.game(item.id, index), library: [item]))
                        } else if graph.provisional.contains(ply) {
                            Text("Draft estimate · waiting for the full comparison.").foregroundStyle(.secondary)
                        } else {
                            Text("No agreed Stockfish score for this move.").foregroundStyle(.secondary)
                        }
                        let manual = library.practice.dueDate(.game(item.id, index)) != nil
                        if myMistake || item.automaticPractice || manual, report.canPractice(index, item: item) {
                            Button("Retry blind · Unscored") {
                                request = nil
                                line = nil
                                blind = [index]
                            }.buttonStyle(DeskButton(wide: true))
                            .accessibilityLabel("Retry blind")
                            .accessibilityHint("Unscored. Keeps your review date.")
                        }
                    } else {
                        Text("Select a move on the graph or use ← and → to replay.").foregroundStyle(.secondary)
                        ThreatControls()
                    }
                    Divider()
                    if !graph.possibleTurns.isEmpty {
                        Text("Possible turning points · Draft").font(Desk.caption).foregroundStyle(.secondary)
                        ForEach(graph.possibleTurns, id: \.self) { index in
                            Button(moveLabel(index)) { selectBoard(index + 1) }.buttonStyle(.plain)
                        }
                    }
                    Text("Key moments (\(report.turningPoints.count)) · Both sides")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                        .help("Practice draws only from your eligible decisions.")
                    if report.turningPoints.isEmpty {
                        Text("No mistakes found in the moves checked so far.").foregroundStyle(.secondary)
                    }
                    ForEach(report.turningPoints, id: \.self) { index in
                        Button { selectBoard(index + 1) } label: {
                            HStack {
                                Text(moveLabel(index)).fontWeight(.semibold)
                                Spacer()
                                let mine = game.positions[index].turn == item.side
                                Text(mine ? "You" : "Opponent").foregroundStyle(.secondary)
                                let mark = game.quality(at: index, analysis: library.analyses[item.id]) ?? .mistake
                                Text(game.missedChance(at: index, analysis: library.analyses[item.id])?.rawValue ?? mark.rawValue)
                            }
                            .padding(8).background(index + 1 == ply ? Desk.accent.opacity(0.13) : Desk.inset)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Text("Scores are Stockfish estimates from your side. Gaps indicate missing, disputed or inconsistent analysis.")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollPosition($moveScroll)
        }
        .task(id: request) {
            guard let id = request else { return }
            do {
                try await library.buildReport(for: item, using: engine, onVerifying: {
                    if request == id { drafting = false }
                }) { index, score in
                    guard request == id else { return }
                    draft[index] = score
                }
            }
            catch is CancellationError {
                if !Task.isCancelled && request == id { error = "Analysis changed. Resume to fill the remaining gaps." }
            }
            catch { if !Task.isCancelled && request == id { self.error = error.localizedDescription } }
            if request == id { request = nil; draft.removeAll(); drafting = false }
        }
    }

    private func selectBoard(_ board: Int) {
        go(board)
        moveScroll.scrollTo(edge: .top)
    }

    private func moveLabel(_ index: Int) -> String {
        let board = game.positions[index]
        return String(board.fullmoveNumber) + (board.turn == .white ? ". " : "… ") + game.san[index]
    }

    private var phaseMarkers: [PhaseMarker] {
        guard line == nil, !game.moves.isEmpty else { return [] }
        let phases = game.phases
        let changes = [phases.middlegameStart, phases.endgameStart].compactMap { $0 }.filter { $0 > 0 }
        return ([0] + changes).map { start in
            PhaseMarker(start: start, name: phases.at(start).rawValue,
                        location: start == 0 ? "starting position" : "after " + moveLabel(start - 1))
        }
    }

    @ViewBuilder private func comparison(_ row: ReviewedMove, index: Int, decision: Decision?) -> some View {
        let result = row.assessment
        ReviewLines(library: library, item: item, index: index, review: row, line: $line, step: $step)
        if line != nil { Button("Back to game") { line = nil } }
        if let decision {
            ReportWhyNotButton(decision: decision, solution: result) { whyNot = $0 }
                .disabled(request != nil)
        }
    }
}

/// Rebuild the prefix only on demand. The displayed board may be several
/// moves into a variation, but the question always starts at the decision.
struct ReportWhyNotButton: View {
    let decision: Decision
    let solution: Assessment
    var submitted: Move?
    let open: (WhyNotQuestion) -> Void
    @Environment(Library.self) private var library

    var body: some View {
        if solution.stable, solution.bestLine.first == solution.best,
           decision.position.legalMoves.count > 1 {
            WhyNotButton {
                guard let line = try? decision.replayLine(),
                      let question = WhyNotQuestion.after(line: line, solution: solution.bestLine,
                                                          ply: 0, revealed: true) else { return }
                open(question.offeringCommon(in: library, for: decision.exercise, excluding: [submitted?.uci]))
            }
        }
    }
}

private struct PhaseMarker {
    let start: Int
    let name: String
    let location: String
}

private struct ScoreGraph: View {
    let points: [Double?]
    let provisional: Set<Int>
    let phases: [PhaseMarker]
    let ply: Int
    let go: (Int) -> Void
    let selectBoard: (Int) -> Void
    private var current: PhaseMarker? { phases.last { $0.start <= ply } }

    private var value: String {
        guard points.indices.contains(ply), let score = points[ply] else { return "—" }
        return (provisional.contains(ply) ? "Draft · " : "") + String(format: "%.1f%%", score)
    }

    var body: some View {
        VStack(spacing: 2) {
            graph
            if !phases.isEmpty {
                GeometryReader { bounds in
                    phaseButtons(width: bounds.size.width)
                }.frame(height: 22)
            }
        }
    }

    // Center each label under its span. Give even a last-move transition a readable target.
    private func phaseButtons(width: CGFloat) -> some View {
        let minimum = min(80, width / CGFloat(phases.count))
        var edges: [CGFloat] = [0]
        for index in phases.indices.dropFirst() {
            let x = 5 + (width - 10) * CGFloat(phases[index].start) / CGFloat(points.count - 1)
            let limit = width - minimum * CGFloat(phases.count - index)
            edges.append(min(limit, max(edges[index - 1] + minimum, x)))
        }
        edges.append(width)
        return HStack(spacing: 0) {
            ForEach(phases.indices, id: \.self) { index in
                let phase = phases[index]
                let selected = current?.start == phase.start
                Button { selectBoard(phase.start) } label: {
                    Text(phase.name)
                        .font(.system(size: 11, weight: selected ? .bold : .medium))
                        .foregroundStyle(selected ? Desk.segmentText : Desk.muted)
                        .frame(width: edges[index + 1] - edges[index], height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(phase.name), \(phase.location)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help("Jump to the \(phase.name.lowercased()) · \(phase.location)")
            }
        }
    }

    private var graph: some View {
        VStack(spacing: 5) {
            HStack {
                Text("YOUR EXPECTED SCORE").font(Desk.caption).foregroundStyle(.secondary)
                Spacer()
                Text(value).font(.headline.monospacedDigit())
            }
            GeometryReader { bounds in
                let width = max(1, bounds.size.width)
                let last = max(1, points.count - 1)
                Canvas { context, size in
                    let edge: CGFloat = 5
                    let dx = (width - edge * 2) / CGFloat(last)
                    func x(_ i: Int) -> CGFloat { edge + CGFloat(i) * dx }
                    func y(_ score: Double) -> CGFloat { edge + (1 - score / 100) * (size.height - edge * 2) }
                    for phase in phases.dropFirst() {
                        let rule = CGRect(x: x(phase.start) - 0.5, y: 0, width: 1, height: size.height)
                        context.fill(Path(rule), with: .color(Desk.muted.opacity(0.45)))
                    }
                    var middle = Path()
                    middle.move(to: CGPoint(x: 0, y: y(50)))
                    middle.addLine(to: CGPoint(x: width, y: y(50)))
                    context.stroke(middle, with: .color(.secondary), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    for (i, score) in points.enumerated() {
                        guard let score else { continue }
                        let point = CGPoint(x: x(i), y: y(score))
                        if i > 0, let previous = points[i - 1] {
                            let draft = provisional.contains(i) || provisional.contains(i - 1)
                            var path = Path()
                            path.move(to: CGPoint(x: x(i - 1), y: y(previous)))
                            path.addLine(to: point)
                            context.stroke(path, with: .color(draft ? .secondary : Desk.accent),
                                           style: StrokeStyle(lineWidth: 1.7, dash: draft ? [4, 3] : []))
                        }
                        let r: CGFloat = i == ply ? 4 : 1.75
                        context.fill(Path(ellipseIn: CGRect(x: point.x-r, y: point.y-r, width: r*2, height: r*2)),
                                     with: .color(provisional.contains(i) ? .secondary : Desk.accent))
                    }
                    context.fill(Path(CGRect(x: x(ply)-0.5, y: 0, width: 1, height: size.height)),
                                 with: .color(.primary.opacity(0.65)))
                }
                .background(Desk.inset).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let relative = (value.location.x - 5) / max(1, width - 10)
                    go(min(last, max(0, Int((relative * CGFloat(last)).rounded()))))
                })
            }.frame(height: 76)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Your expected score")
        .accessibilityValue((current.map { $0.name + ", " } ?? "") + "Position \(ply), \(value)")
        .accessibilityAdjustableAction { direction in go(ply + (direction == .increment ? 1 : -1)) }
    }
}

/// Replaces the report, including its accessibility tree, while solving.
/// This is exploratory replay. It never writes an attempt or a reminder.
struct BlindReportRetry: View {
    @Environment(Library.self) private var library
    let decision: Decision
    let solution: Assessment
    let reveal: () -> Void
    @State private var playback: UUID?
    let next: (() -> Void)?
    let close: () -> Void
    var contrast: PatternContrast?
    @Environment(LocalEngine.self) private var engine
    @State private var submitted: Move?
    @State private var hint = false
    @State private var error: String?
    @State private var answer: Assessment?
    @State private var comparing = false
    @State private var revealed = false
    @State private var whyNot: WhyNotQuestion?
    @State private var step = 1
    @State private var request = UUID()
    private var board: Position { decision.position }

    private struct Lesson: Equatable {
        let request: UUID
        let alternative: Assessment?
    }

    @State private var note: (lesson: Lesson, text: String)?

    private var lesson: Lesson? {
        guard let submitted, !library.isDisputed(decision.exercise) else { return nil }
        if comparing { return Lesson(request: request, alternative: nil) }
        guard let answer, answer.stable, answer.playedLine.first == submitted.uci else { return nil }
        if revealed, answer.grade == .miss { return Lesson(request: request, alternative: answer) }
        guard answer.grade == .sound else { return nil }
        return Lesson(request: request, alternative: answer.playedLine == solution.bestLine ? nil : answer)
    }

    private nonisolated static func explanation(_ decision: Decision, _ solution: Assessment,
                                                _ analyses: [String: GameAnalysis], _ lesson: Lesson) async -> String? {
        PracticeLesson.reportRetry(decision: decision, solution: solution, analyses: analyses,
                                   answer: lesson.alternative)
    }

    var body: some View {
        // Before reveal, even keyboard replay must stop at the submitted move.
        let canReplay = revealed || (answer?.stable == true && answer?.grade == .sound)
        let checking = answer == nil && error == nil && (engine.url != nil || board.smallEnding)
        let played = canReplay ? answer?.playedLine : nil
        let moves = comparing ? solution.bestLine : played ?? [submitted?.uci].compactMap { $0 }
        let replay = Replay(position: board, line: moves, step: step, limit: 255, comparisonFrom: 0)
        TrainingLayout(inspectorWidth: 288) {
            ChessBoard(position: replay.position, side: board.turn,
                       highlight: submitted == nil ? decision.previousMove : replay.highlight,
                       replayPly: replay.current,
                       hintSquare: hint && submitted == nil ? board.parse(solution.best)?.from : nil,
                       inspectPieces: submitted != nil, play: submitted == nil ? { play($0) } : nil)
                .environment(\.playingSolution, playback != nil)
        } inspector: {
            VStack(alignment: .leading, spacing: 14) {
                if let move = submitted {
                    let solutionVisible = comparing || (answer?.grade == .sound && move.uci == solution.best)
                    Text("YOUR MOVE    \(board.san(move))").font(.headline)
                    if let answer {
                        Label {
                            Text(answer.practiceTitle)
                        } icon: {
                            if answer.grade == .sound {
                                ResultBadge.correct.icon(diameter: 20)
                            } else {
                                Image(systemName: answer.grade == .miss ? "arrow.counterclockwise" : "questionmark.circle")
                            }
                        }
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(answer.grade == .sound ? Desk.accent : Color.primary)
                        if !revealed, answer.grade == .miss {
                            Text(PuzzleFeedback.miss(answer.puzzleFeedback).retryQuestion ?? "What would you try instead?")
                        }
                    } else if engine.url == nil && !board.smallEnding {
                        Text("Your move is ungraded. Connect Stockfish to check it.").foregroundStyle(.secondary)
                        AnalysisSettingsLink { Text("Connect Stockfish") }
                    } else if let error {
                        Text(error)
                        Button("Retry check") { request = UUID() }
                    } else {
                        MoveCheckProgress()
                    }
                    if comparing, let best = board.parse(solution.best) {
                        Text("Solution · \(board.san(best))").font(.headline)
                    }
                    if let note, note.lesson == lesson {
                        ExplanationText(note.text, at: board, lines: [moves])
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    ThreatControls()
                    replay.controls($step, playback: $playback)
                    HStack(spacing: 8) {
                        Button("Try again") {
                            playback = nil
                            request = UUID()
                            submitted = nil
                            answer = nil
                            error = nil
                            hint = false
                            comparing = false
                            revealed = false
                            step = 1
                        }
                        Button(comparing ? "Your line" : "Show solution") {
                            comparing.toggle()
                            if comparing {
                                revealed = true
                                reveal()
                            }
                            step = 0
                            playback = UUID()
                        }
                    }.buttonStyle(DeskButton(wide: true))
                    if canReplay && !checking {
                        PracticeSparring(playback: $playback, decision: decision, library: library)
                    }
                    if solutionVisible {
                        ReportWhyNotButton(decision: decision, solution: solution, submitted: move) {
                            playback = nil
                            whyNot = $0
                        }
                        .disabled(checking)
                    }
                    if let contrast {
                        if canReplay { contrast }
                        Button(next == nil ? "Done" : "Next position", action: next ?? close)
                            .keyboardShortcut(.defaultAction).buttonStyle(DeskButton(primary: true, wide: true))
                    } else if let next {
                        Button("Next mistake", action: next).buttonStyle(DeskButton(primary: true, wide: true))
                    }
                } else {
                    TurnHeading(turn: board.turn)
                    Text("What would you play here?").foregroundStyle(.secondary)
                    if let error { Text(error) }
                    HintButton(scored: false) { hint = true }
                        .buttonStyle(DeskButton(wide: true)).disabled(hint)
                }
                if submitted != nil, revealed || !checking {
                    PracticeGameLink(library: library, gameID: decision.exercise.gameID, ply: decision.ply,
                                     playback: $playback, backTitle: "Back to puzzle")
                }
            }.buttonStyle(DeskButton())
        } header: {
            VStack(alignment: .leading, spacing: 14) {
                WorkspaceBackButton(contrast == nil ? "Back to report" : "Back to feedback", wide: true) { close() }
                Text("UNSCORED REVIEW").font(Desk.caption).foregroundStyle(Desk.muted)
            }.padding(.top, 24)
        }
        .threatReview(replay.position, previous: replay.previous ?? decision.previous,
                      access: submitted == nil ? .hidden : .review, settled: revealed || answer?.grade == .sound)
        .onChange(of: canReplay) {
            if contrast != nil, canReplay, !revealed { reveal() }
        }
        .task(id: lesson) {
            guard let lesson else { return }
            let idea = await Self.explanation(decision, solution, library.analyses, lesson)
            if !Task.isCancelled { note = idea.map { (lesson, $0) } }
        }
        .task(id: "\(request)-\(engine.url?.path ?? "")") {
            guard let move = submitted, answer == nil, engine.url != nil || board.smallEnding else { return }
            error = nil
            do {
                let saved = decision.savedReview(in: library.analyses)
                let checked = try await engine.checkReview(saved, decision: decision, move: move)
                guard !Task.isCancelled, submitted == move else { return }
                answer = checked
            } catch {
                if !Task.isCancelled && submitted == move { self.error = error.localizedDescription }
            }
        }
        .whyNot($whyNot)
    }

    private func play(_ move: Move) {
        guard submitted == nil else { return }
        error = nil
        submitted = move
        answer = decision.originalAnswer(move, in: library.analyses)
            ?? decision.savedReview(in: library.analyses)?.matchingSolution(move)
        request = UUID()
    }
}

struct EndingComparison: View {
    let item: LibraryGame
    let job: GameAnalysis
    let index: Int
    var explaining = false
    @State private var summary: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let summary {
                Label("SYZYGY", systemImage: "checkmark.seal.fill")
                    .font(Desk.caption).foregroundStyle(Desk.accent)
                Text(summary).font(.callout)
            }
        }
        .task {
            while !Task.isCancelled {
                let checked = await EndgameTables.shared.comparison(item: item, job: job, index: index, explaining: explaining)
                guard !Task.isCancelled else { return }
                summary = checked
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }
}
