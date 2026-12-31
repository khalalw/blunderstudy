import SwiftUI
import TrainerCore

/// A single completed turn, independent of the active player and its grading callbacks.
struct PreviousPuzzle {
    let root: LabLine
    let played: [String]
    let solution: [String]
    let gameID: String?
    let reference: Bool
    let answerID: UUID?
    let puzzleLine: Bool
    private(set) var savedReplies = [Move]()
    private let decisions: [Position]

    init(root: LabLine, played: [String], solution: [String] = [], gameID: String? = nil,
         reference: Bool = false, answerID: UUID? = nil, puzzleLine: Bool = false) {
        self.root = root
        self.played = played
        self.solution = solution
        self.gameID = gameID
        self.reference = reference
        self.answerID = answerID
        self.puzzleLine = puzzleLine
        // Replay also highlights the move into the root position.
        var decisions = Array(root.boards.suffix(2))
        for line in [played, solution] where line.count > 1 {
            let frames = root.board.replayForDisplay(line)
            decisions += frames.dropLast().map(\.position)
        }
        self.decisions = decisions
    }

    init(highlight: DailyHighlight) {
        self.init(root: highlight.root, played: highlight.played, solution: highlight.comparison,
                  gameID: highlight.gameID, reference: highlight.reference, answerID: highlight.answerID,
                  puzzleLine: highlight.puzzleLine)
        savedReplies = highlight.savedReplies
    }

    @MainActor
    init?(study library: Library) {
        guard let session = library.practice.daily, session.studyAnswered,
              case .study(let id) = session.current, let prompt = library.studyPrompt, prompt.id == id,
              !prompt.answers.isEmpty,
              let study = library.practice.studies.first(where: { $0.id == prompt.studyID }),
              let line = try? study.legalLine(in: prompt.gameID.flatMap { library.gamesByID[$0] }, at: prompt.path),
              line.board == prompt.position else { return nil }
        self.init(root: line, played: session.studyAnswer.map { [$0] } ?? [], gameID: prompt.gameID)
        // Each accepted reply is a separate one-ply branch.
        savedReplies = prompt.answers
    }

    @MainActor
    init?(personal library: Library) {
        guard let answer = library.practice.answer,
              let decision = Decision(answer.exercise, library: library.gamesByID),
              let tree = try? AnalysisBoard(decision: decision, continuation: []) else { return nil }
        var moves = answer.moves
        if let retry = library.practice.active?.retry {
            if retry.outcome == .matched { moves = retry.run.line }
            if retry.outcome == .alternative, let move = retry.run.pending { moves = retry.run.prefix + [move] }
        }
        let verified = answer.assessment.flatMap { $0.stable ? $0.bestLine : nil }
        let solution = answer.puzzle?.run.line ?? verified ?? [answer.hint].compactMap { $0 }
        self.init(root: tree.history, played: moves, solution: solution, gameID: answer.exercise.gameID,
                  answerID: answer.id, puzzleLine: answer.puzzle != nil)
    }

    init?(ending run: LabRun) {
        guard run.finished != nil, run.waiting == nil, run.pending == nil else { return nil }
        self.init(root: run.seed.line, played: run.line.moves.dropFirst(run.start).map(\.uci),
                  gameID: run.seed.source.gameID, reference: run.seed.source.pool == "reference")
    }

    var decisionPly: Int {
        // At a later miss both lines include the earlier moves and replies.
        let matched = zip(played, solution).prefix(while: { $0 == $1 }).count
        return min(matched, max(0, solution.count - 1)) / 2 * 2
    }

    func available(during position: Position) -> Bool {
        // A retry or transposition of the same board must stay blind.
        !decisions.contains { $0.turn == position.turn && $0.pieces == position.pieces }
    }
}

/// Lives above individual turns so switching puzzle sources keeps the last review.
/// The clock used by practice stands still while this workspace is open.
@MainActor @Observable
final class PuzzleRecall {
    var previous: PreviousPuzzle?
    private(set) var opened: TimeInterval?
    private var excluded: TimeInterval = 0

    func uptime(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        (opened ?? now) - excluded
    }

    func open(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard previous != nil, opened == nil else { return }
        opened = now
    }

    func close(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let opened else { return }
        excluded += max(0, now - opened)
        self.opened = nil
    }
}

extension EnvironmentValues {
    @Entry var puzzleRecall: PuzzleRecall?
}

extension View {
    @MainActor func puzzleRecallHost(_ recall: PuzzleRecall) -> some View {
        environment(\.puzzleRecall, recall)
            .workspaceDestination(isPresented: Binding(get: { recall.opened != nil }, set: { if !$0 { recall.close() } })) {
                if let previous = recall.previous {
                    PreviousPuzzleReview(puzzle: previous)
                        .analysisHost("Back to previous puzzle")
                        .environment(\.threatsBlocked, true)
                }
            }
    }
}

struct PreviousPuzzleButton: View {
    let position: Position
    var current: Position?
    @Environment(\.puzzleRecall) private var recall

    var body: some View {
        if let recall, let previous = recall.previous, previous.available(during: position),
           current.map({ previous.available(during: $0) }) ?? true {
            Button {
                recall.open()
            } label: {
                Label("Previous puzzle", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 13, weight: .medium))
                    .frame(minHeight: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Desk.muted)
            .help("Review the last puzzle without changing your score")
        }
    }
}

struct PreviousPuzzleReview: View {
    let puzzle: PreviousPuzzle
    var highlight: DailyHighlight?
    @Environment(\.closeWorkspace) private var close
    @Environment(Library.self) private var library
    @State private var step = 0
    @State private var playback: UUID?
    @State private var solution = false
    @State private var savedReply: Move?
    @State private var whyNot: WhyNotQuestion?

    var body: some View {
        let root = puzzle.root.board
        let showingSolution = solution || puzzle.played.isEmpty
        let showIdea = puzzle.played == puzzle.solution || (highlight?.outcome == .sound ? !showingSolution : showingSolution)
        let played = puzzle.savedReplies.isEmpty ? nil : puzzle.played.first.flatMap { root.parse($0) }
        let reply = savedReply ?? played ?? puzzle.savedReplies.first
        let moves = reply.map { [$0.uci] } ?? (showingSolution ? puzzle.solution : puzzle.played)
        let replay = Replay(position: root, line: moves, step: step, limit: moves.count)
        let access: ThreatAccess = puzzle.played.isEmpty ? .hidden : .review
        TrainingLayout(inspectorWidth: TrainingInspector.practice) {
            ChessBoard(position: replay.position, side: root.turn, highlight: replay.highlight ?? puzzle.root.moves.last,
                       replayPly: replay.current, inspectPieces: true)
                .environment(\.playingSolution, playback != nil)
        } inspector: {
            VStack(alignment: .leading, spacing: 14) {
                WorkspaceBackButton(highlight == nil ? "Back to current puzzle" : "Back to summary", wide: true, action: close)
                Text(highlight?.title ?? "Previous puzzle").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if let idea = highlight?.idea, showIdea {
                    Text(idea).fixedSize(horizontal: false, vertical: true)
                }
                if let reply {
                    Text(played.map { "You played \(root.numberedSAN($0))" } ?? "Line revealed")
                    Text("Saved · " + puzzle.savedReplies.map(root.numberedSAN).joined(separator: " or "))
                        .foregroundStyle(Desk.accent)
                    let choices = (played.map { [$0] } ?? []) + puzzle.savedReplies.filter { $0 != played }
                    if choices.count > 1 {
                        Picker("Review move", selection: Binding(get: { reply }, set: { savedReply = $0 })) {
                            ForEach(choices, id: \.self) { move in
                                Text(root.san(move)).tag(move)
                            }
                        }
                        .onChange(of: savedReply) { playback = nil; step = 0 }
                    }
                } else if !puzzle.played.isEmpty && !puzzle.solution.isEmpty && puzzle.played != puzzle.solution {
                    SegmentedChoice(title: "Review line", selection: $solution,
                                    options: [("Your line", false), (highlight == nil ? "Solution" : "Compare", true)])
                    .onChange(of: solution) { playback = nil; step = 0 }
                }
                if replay.count > 0 {
                    if replay.count > 1 && replay.count <= 12 && reply == nil {
                        Text(root.replayForDisplay(moves).map(\.san).joined(separator: "  "))
                            .font(.headline).fixedSize(horizontal: false, vertical: true)
                    }
                    replay.controls($step, playback: $playback)
                }
                ThreatControls()
                if reply == nil, moves == puzzle.solution,
                   let question = WhyNotQuestion.after(line: puzzle.root, solution: moves,
                                                       ply: puzzle.decisionPly, revealed: true,
                                                       replayStep: puzzle.puzzleLine ? replay.current : nil,
                                                       solved: moves == puzzle.played) {
                    WhyNotButton {
                        playback = nil
                        if let id = puzzle.answerID, let answer = library.practice.attempts.last(where: { $0.id == id }) {
                            whyNot = question.offeringCommon(in: library, for: answer.exercise,
                                                             excluding: [answer.moves.first, puzzle.played.first])
                        } else {
                            whyNot = question
                        }
                    }
                }
                AnalysisLink(title: "Analyze from here", side: root.turn, library: library, gameID: puzzle.gameID,
                             reference: puzzle.reference, style: .inline) {
                    playback = nil
                    var tree = try AnalysisBoard(line: puzzle.root)
                    for token in moves.prefix(replay.current) {
                        guard let move = tree.position.parse(token), tree.play(move) else { throw LabError.invalid }
                    }
                    return tree
                }
                // The next blind decision can come from later in this same game.
                if puzzle.answerID != nil, !puzzle.reference, let id = puzzle.gameID,
                   id != library.practice.active?.current?.gameID {
                    PracticeGameLink(library: library, gameID: id, ply: puzzle.root.moves.count,
                                     playback: $playback, backTitle: "Back to puzzle")
                }
            }
        }
        .threatReview(replay.position, previous: replay.previous ?? puzzle.root.boards.dropLast().last, access: access)
        .whyNot($whyNot, threatAccess: access)
        .onChange(of: showingSolution, initial: true) {
            if showingSolution, !moves.isEmpty, let id = puzzle.answerID {
                library.displayedFeedback(id, solution: true)
            }
        }
        .onChange(of: replay.position) { _, board in
            if puzzle.reference { Task { _ = try? await ReferencePuzzleStore.shared.expose(board) } }
        }
    }
}
