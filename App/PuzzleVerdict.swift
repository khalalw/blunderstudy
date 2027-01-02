import SwiftUI
import TrainerCore

extension PuzzleFeedback {
    /// Only the first decision has an independent comparison. The published
    /// line grades the puzzle even when there's no evidence about the move.
    static func publishedMiss(at ply: Int, cached: Assessment?) -> Self {
        guard ply == 0, let cached, cached.stable, cached.grade == .miss else { return .differentSolution }
        let result = miss(cached.puzzleFeedback)
        return result == .strongerMove ? .differentSolution : result
    }

    static func miss(_ evidence: Self?) -> Self {
        guard let evidence else { return .strongerMove }
        switch evidence {
        case .allowsMate, .losingReply, .winToDraw, .winToLoss, .drawToLoss: return evidence
        default: return .strongerMove
        }
    }

    var title: String {
        switch self {
        case .allowsMate, .losingReply, .winToDraw, .winToLoss, .drawToLoss, .strongerMove, .differentSolution:
            "Miss"
        case .stillWinning: "Still winning"
        case .goodAlternative: "Good alternative"
        }
    }

    var retryQuestion: String? {
        switch self {
        case .allowsMate, .losingReply, .winToLoss, .drawToLoss: "What’s your opponent’s best reply?"
        case .strongerMove, .differentSolution, .winToDraw: "What would you try instead?"
        case .stillWinning, .goodAlternative: nil
        }
    }

    func explanation(graded: Bool) -> String? {
        switch self {
        case .allowsMate: "Your opponent has a forced mate."
        case .losingReply: "Stockfish gives your opponent a winning position after this move."
        case .winToDraw: "The tablebase shows a win becomes a draw."
        case .winToLoss: "The tablebase shows a win becomes a loss."
        case .drawToLoss: "The tablebase shows a draw becomes a loss."
        case .strongerMove, .goodAlternative: nil
        case .stillWinning:
            graded ? "Stockfish still sees a win after your move." :
                "Stockfish still sees a win. The puzzle comparison was inconclusive, so this move is ungraded."
        case .differentSolution: "Your move differs from the published line."
        }
    }
}

extension Assessment {
    var practiceFeedback: PuzzleFeedback? {
        if stable, grade == .miss { return .miss(puzzleFeedback) }
        if puzzleFeedback == .stillWinning { return .stillWinning }
        if stable, grade == .sound, best != playedLine.first { return .goodAlternative }
        return nil
    }

    var practiceTitle: String { practiceFeedback?.title ?? verdict }
    var practiceDetail: String { practiceFeedback?.explanation(graded: grade != nil) ?? detail }
}

/// Keep the submitted move visible without naming the solution or the reply.
struct PuzzleVerdict: View {
    let feedback: PuzzleFeedback
    let san: String
    var graded = true
    var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(revealed && feedback == .differentSolution ? "Off the line" : feedback.title)
                    .font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Text(san).font(.title3.monospacedDigit().bold()).foregroundStyle(Desk.accent)
                    .fixedSize().accessibilityLabel("Your move \(san)")
            }
            if !revealed, let detail = feedback.retryQuestion ?? feedback.explanation(graded: graded) {
                Text(detail).foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            } else if revealed && feedback == .differentSolution {
                Text("This puzzle checks the published line. Another move may also work.")
                    .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Mount only after reveal. Identify a lesson by the answer and the branch
/// currently on screen so an old task cannot flash a different turn's idea.
struct PracticeIdea: View {
    let library: Library
    let decision: Decision
    let answer: Attempt
    let fallback: String
    let ply: Int
    let showingSolution: Bool

    private struct Turn: Equatable {
        let id: UUID
        let ply: Int
        let solution: Bool
    }

    @State private var savedIdea: (turn: Turn, text: String)?

    var body: some View {
        if library.isDisputed(answer.exercise) ||
            (answer.mixed != nil && library.practice.mixedDisputed(answer.exercise)) {
            Text("This position was flagged for review.")
        } else if let result = answer.assessment, result.stable, answer.score != nil {
            let turn = Turn(id: answer.id, ply: ply, solution: showingSolution)
            let idea = savedIdea?.turn == turn ? savedIdea?.text : nil
            let lines = result.grade == .sound
                ? [showingSolution ? result.bestLine : result.playedLine]
                : [result.bestLine, result.playedLine]
            ExplanationText(idea ?? fallback, at: decision.position, lines: lines)
                .fixedSize(horizontal: false, vertical: true)
                .task(id: turn) {
                    let note = await Self.lesson(answer, decision, library.analyses, turn)
                    guard !Task.isCancelled else { return }
                    savedIdea = note.map { (turn, $0) }
                }
        }
    }

    private nonisolated static func lesson(_ answer: Attempt, _ decision: Decision,
                                           _ analyses: [String: GameAnalysis], _ turn: Turn) async -> String? {
        PracticeLesson.idea(for: answer, decision: decision, analyses: analyses, at: turn.ply,
                            showingSolution: turn.solution)
    }
}

struct PracticeReflection: View {
    let library: Library
    let answer: Attempt
    @Environment(\.practiceKeys) private var keys
    @State private var hovered: PracticeReason?
    @State private var expanded = false

    var body: some View {
        if let current = library.practice.answer, current.id == answer.id,
           library.practice.active?.unscored != true, library.practice.confidencePrompt == nil {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Button("What happened?", systemImage: expanded ? "chevron.down" : "chevron.right") {
                        expanded.toggle()
                    }.buttonStyle(.plain).font(.headline)
                        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    Spacer()
                    if current.reflection == nil {
                        Text("Optional · 1–4").font(.callout).foregroundStyle(Desk.muted)
                    } else {
                        Button("Clear") { save(nil) }
                            .buttonStyle(QuietButton())
                            .accessibilityLabel("Clear reflection")
                    }
                }
                if let previous = current.reflection, !expanded || PracticeReason(rawValue: previous) == nil {
                    Text(previous).font(.callout).foregroundStyle(Desk.muted)
                }
                if expanded {
                    HStack(spacing: 6) {
                        choice(.unseen, key: "1", selected: current.reflection)
                        choice(.misjudged, key: "2", selected: current.reflection)
                    }
                    HStack(spacing: 6) {
                        choice(.rushed, key: "3", selected: current.reflection)
                        choice(.plan, key: "4", selected: current.reflection)
                    }
                }
            }
            .practiceKey("1") { choose(.unseen) }
            .practiceKey("2") { choose(.misjudged) }
            .practiceKey("3") { choose(.rushed) }
            .practiceKey("4") { choose(.plan) }
            .onChange(of: answer.id) { expanded = false }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Reflection")
        }
    }

    private func choice(_ value: PracticeReason, key: Character, selected: String?) -> some View {
        let reason = value.rawValue
        let chosen = selected == reason
        return Button { save(reason) } label: {
            HStack(spacing: 8) {
                // Keep the key visible even when a held piece suspends shortcuts.
                Group {
                    if chosen { Image(systemName: "checkmark") }
                    else { Text(String(key)).monospacedDigit() }
                }
                .font(Desk.caption)
                .foregroundStyle(chosen ? Desk.actionLabel : Desk.muted)
                .frame(width: 20, height: 20)
                .background(chosen ? Desk.actionFill : Desk.inset, in: RoundedRectangle(cornerRadius: 5))
                Text(reason).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(chosen || hovered == value ? Desk.accent : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = value }
            else if hovered == value { hovered = nil }
        }
        .accessibilityLabel(reason)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityHint(keys ? "Press \(String(key)) to choose" : "")
    }

    private func choose(_ reason: PracticeReason) {
        expanded = true
        save(reason.rawValue)
    }

    private func save(_ reason: String?) {
        guard let current = library.practice.answer, current.id == answer.id,
              current.reflection != reason, library.practice.confidencePrompt == nil else { return }
        library.edit { $0.update(answer.id) { $0.reflection = reason } }
    }
}
