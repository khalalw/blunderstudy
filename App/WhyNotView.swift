import SwiftUI
import TrainerCore

extension LabLine {
    func continuing(_ prefix: [String]) throws -> LabLine {
        if prefix.isEmpty { return self }
        guard let frames = board.replay(prefix) else { throw LabError.invalid }
        return try LabLine(start: boards[0], moves: moves + frames.map(\.move))
    }
}

/// Each comparison uses just the history up to that turn, including the lead-in.
struct WhyNotQuestion: Identifiable {
    struct Turn: Identifiable {
        let id = UUID()
        let ply: Int
        let line: LabLine
        let best: Move
        var label: String { "\(ply / 2 + 1). \(line.board.san(best))" }
    }

    let turns: [Turn]
    private(set) var selected: Turn
    private var firstChoice: Move?
    var id: UUID { selected.id }
    var line: LabLine { selected.line }
    var best: Move { selected.best }
    var side: BoardPerspective { line.board.turn }
    var common: Move? { selected.ply == 0 ? firstChoice : nil }

    func choosing(_ id: UUID) -> Self {
        guard let turn = turns.first(where: { $0.id == id }) else { return self }
        var copy = self
        copy.selected = turn
        return copy
    }

    @MainActor func offeringCommon(in library: Library, for exercise: Exercise, excluding moves: [String?]) -> Self {
        guard let first = turns.first, first.ply == 0 else { return self }
        var copy = self
        copy.firstChoice = library.commonChoice(for: exercise, at: first.line, best: first.best, excluding: moves)
        return copy
    }

    static func after(line: LabLine, solution: [String], ply: Int, revealed: Bool,
                      replayStep: Int? = nil, solved: Bool = false) -> Self? {
        guard revealed, solution.indices.contains(ply), ply.isMultiple(of: 2) else { return nil }
        // Only a revealed puzzle replay supplies extra turns. On a deviation
        // or an engine report stop at the decision, not the end of its PV.
        let last = replayStep == nil ? ply : solution.count - 1
        var turns = [Turn]()
        for index in stride(from: 0, through: last, by: 2) {
            guard let root = try? line.continuing(Array(solution.prefix(index))), root.ended == nil,
                  let best = root.board.parse(solution[index]) else { return nil }
            if root.board.legalMoves.count > 1 {
                turns.append(Turn(ply: index, line: root, best: best))
            }
        }
        guard let first = turns.first else { return nil }
        // At the end of a solved combination start over. During replay use
        // the move just played or about to be played. A miss defaults to its turn.
        let target = if let replayStep, replayStep < solution.count { replayStep } else { solved ? 0 : ply }
        let selected = turns.last { $0.ply <= target } ?? first
        return Self(turns: turns, selected: selected)
    }

    var otherCaptures: [Move] {
        let board = line.board
        guard board.san(best).contains("x") else { return [] }
        return board.legalMoves.filter { $0.to == best.to && $0.from != best.from && board.san($0).contains("x") }
    }
}

struct WhyNotButton: View {
    var wide = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Compare a move…")
                .font(.body.weight(.medium))
                .fixedSize()
                .frame(maxWidth: wide ? .infinity : nil, alignment: .leading)
        }
        .buttonStyle(QuietButton(minHeight: wide ? 40 : 32))
        .accessibilityLabel("Compare a move")
        .help("Try another move with Stockfish without changing your result")
    }
}

extension View {
    func whyNot(_ selection: Binding<WhyNotQuestion?>, physical: TrainingTurn? = nil,
                threatAccess: ThreatAccess = .review) -> some View {
        workspaceCovered(selection.wrappedValue != nil)
            .overlay {
                if let question = selection.wrappedValue {
                    WhyNotView(question: question, physical: physical, threatAccess: threatAccess, select: { id in
                        guard selection.wrappedValue?.id == question.id else { return }
                        selection.wrappedValue = question.choosing(id)
                    }, close: { selection.wrappedValue = nil })
                        // Cancel the previous search, replay and lifted piece together.
                        .id(question.id)
                }
            }
    }
}

extension BoardAnnotations.Ink {
    // Reserve the player's chosen ink for hand-drawn arrows on either line.
    func comparisonReply(bestLine: Bool) -> Self {
        if bestLine { return self == .green || self == .seafoam ? .honey : .seafoam }
        return self == .red || self == .rose ? .honey : .rose
    }
}

struct WhyNotReplay {
    let replay: Replay
    let arrows: [Move]

    init(position: Position, moves: [String], step: Int) {
        let replay = Replay(position: position, line: moves, step: step, limit: moves.count)
        self.replay = replay
        if replay.current == 1, moves.count > 1, let reply = replay.position.parse(moves[1]) {
            arrows = [reply]
        } else {
            arrows = []
        }
    }
}

private struct WhyNotView: View {
    let question: WhyNotQuestion
    let physical: TrainingTurn?
    let threatAccess: ThreatAccess
    let select: @MainActor (UUID) -> Void
    @Environment(\.trainingBoard) private var board
    let close: @MainActor () -> Void
    @Environment(LocalEngine.self) private var engine
    @State private var move: Move?
    @State private var result: WhyNotComparison?
    @State private var failed = false
    @AppStorage("boardArrowColor") private var arrowColor = ""
    @State private var bestLine = false
    @State private var step = 1
    @State private var playback: UUID?

    private func showBest(_ show: Bool) {
        playback = nil
        step = 1
        bestLine = show
    }

    var body: some View {
        let root = question.line.board
        let ink = BoardAnnotations.Ink(rawValue: arrowColor) ?? .defaultArrow
        let replyInk = ink.comparisonReply(bestLine: bestLine)
        let play: ((Move) -> Void)? = move == nil && engine.url != nil ? { move = $0 } : nil
        let showing = result.map {
            WhyNotReplay(position: root, moves: bestLine ? $0.bestLine : $0.playedLine, step: step)
        }
        let visible = showing?.replay.position ?? move.map { root.playing($0) } ?? root
        let previous = showing?.replay.previous ?? (showing == nil && move != nil ? root : question.line.boards.dropLast().last)
        // Preserve the original turn and orientation across the overlay. No
        // move handler, prompt or LED target ever follows the analysis board.
        let idle = physical.map { TrainingTurn(id: $0.id, position: $0.position, phase: .feedback) }
        TrainingLayout(inspectorWidth: TrainingInspector.practice, practice: true, physical: idle) {
            if let showing {
                let replay = showing.replay
                ChessBoard(position: replay.position, side: question.side, highlight: replay.highlight,
                           replayPly: replay.current, lessonMoves: showing.arrows, lessonInk: replyInk, inspectPieces: true)
                    .environment(\.playingSolution, playback != nil)
            } else {
                ChessBoard(position: visible, side: question.side,
                           highlight: move, play: play)
            }
        } inspector: {
            VStack(alignment: .leading, spacing: 14) {
                WorkspaceBackButton("Back to feedback", wide: true, action: close)
                Text("Compare a move").font(.title2.bold())
                if question.turns.count > 1 {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Which move would you change?").font(.headline)
                        turnPicker
                    }
                }
                if idle != nil, board?.enabled == true {
                    Text("Leave the pieces in place. Try moves on screen.").font(.callout).foregroundStyle(Desk.muted)
                }
                if let result, engine.url != nil {
                    ExplanationText(result.text, at: root, lines: [result.bestLine, result.playedLine])
                        .font(.headline).fixedSize(horizontal: false, vertical: true)
                }
                ThreatControls()
                if engine.url == nil {
                    Text("Stockfish isn’t connected. Connect it to compare moves.")
                } else if let move {
                    if move == question.best {
                        Text("That’s the solution. Try another move.")
                    } else if let showing {
                        CompareMoves(move: root.san(question.best), showingBest: bestLine) {
                            showBest(true)
                        } yourLine: { showBest(false) }
                        HStack(spacing: 6) {
                            Circle().fill(Color(nsColor: replyInk.color)).frame(width: 9, height: 9)
                                .accessibilityHidden(true)
                            Text(bestLine ? "Solution · \(root.san(question.best))" : "Your line · \(root.san(move))")
                                .font(.callout).foregroundStyle(Desk.muted)
                        }
                        showing.replay.controls($step, playback: $playback)
                    } else if failed {
                        Text("Stockfish couldn’t verify this comparison.")
                    } else {
                        MoveCheckProgress()
                    }
                    Button("Try another move", action: reset).buttonStyle(DeskButton(wide: true))
                } else {
                    Text("Play a different move. Stockfish will compare it with \(root.san(question.best)). Your result stays the same.")
                        .fixedSize(horizontal: false, vertical: true)
                    if let common = question.common {
                        Button("A common choice · \(root.san(common))") { move = common }
                            .buttonStyle(DeskButton(wide: true))
                    }
                    ForEach(question.otherCaptures.filter { $0 != question.common }, id: \.self) { capture in
                        Button("Try \(root.san(capture))") { move = capture }
                            .buttonStyle(DeskButton(wide: true))
                    }
                }
            }
        }
        .threatReview(visible, previous: previous, access: threatAccess)
        .environment(\.chessnutEnabled, false) // Hide the input picker in this screen-only overlay.
        .task(id: move) {
            guard let move, move != question.best else { return }
            do {
                let answer = try await engine.whyNot(question.line, move: move, best: question.best)
                guard !Task.isCancelled, move == self.move else { return }
                result = answer
            } catch {
                guard !Task.isCancelled, move == self.move else { return }
                failed = true
            }
        }
        .onChange(of: engine.interactiveSession) { reset() }
    }

    private var turnPicker: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                ForEach(question.turns) { turn in
                    let active = turn.id == question.id
                    Button(turn.label) { select(turn.id) }
                        .buttonStyle(DeskButton(primary: active, inset: 10))
                        .accessibilityAddTraits(active ? .isSelected : [])
                }
            }.fixedSize()
            Picker("Puzzle move", selection: Binding(get: { question.id }, set: { select($0) })) {
                ForEach(question.turns) { turn in Text(turn.label).tag(turn.id) }
            }.labelsHidden()
        }
    }

    private func reset() {
        showBest(false)
        move = nil
        result = nil
        failed = false
    }
}
