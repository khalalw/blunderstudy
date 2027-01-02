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

struct PracticeResult: View {
    static let spacing: CGFloat = 20
    let title: String
    let san: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 22, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if let san {
                Text(san).font(.system(size: 18, weight: .bold).monospacedDigit()).foregroundStyle(Desk.accent)
                    .fixedSize().accessibilityLabel("Your move \(san)")
            }
        }
    }
}

extension View {
    /// Short lessons take their natural height. Give the controls their space
    /// first, then scroll only the text if it no longer fits above them.
    func practiceExplanation() -> some View {
        let text = font(.system(size: 16)).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        return ViewThatFits(in: .vertical) {
            text
            ScrollView { text.padding(.trailing, 10) }
                .scrollIndicatorsFlash(onAppear: true)
                .scrollBounceBehavior(.basedOnSize)
                // A taller minimum can push the verdict above the board when
                // a one-line lesson replaces the initial explanation.
                .frame(minHeight: 18, idealHeight: 68)
        }
        .layoutPriority(-1)
    }
}

/// Keep the submitted move visible without naming the solution or the reply.
struct PuzzleVerdict: View {
    let feedback: PuzzleFeedback
    let san: String
    var graded = true
    var allowsMate = false

    var body: some View {
        PracticeResult(title: feedback.title, san: san)
        Text(allowsMate ? "Your opponent can checkmate in one move." : feedback.explanation(graded: graded) ?? "Retries are unscored.")
            .foregroundStyle(Desk.muted).practiceExplanation()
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

    private struct Turn: Hashable {
        let id: UUID
        let ply: Int
        let solution: Bool
    }

    @State private var savedIdea: (turn: Turn, text: String)?

    var body: some View {
        if library.isDisputed(answer.exercise) ||
            (answer.mixed != nil && library.practice.mixedDisputed(answer.exercise)) {
            Text("This position was flagged for review.").practiceExplanation()
        } else if let result = answer.assessment, result.stable, answer.score != nil {
            let turn = Turn(id: answer.id, ply: ply, solution: showingSolution)
            let idea = savedIdea?.turn == turn ? savedIdea?.text : nil
            let lines = result.grade == .sound
                ? [showingSolution ? result.bestLine : result.playedLine] + [decision.recordedLine(in: library)].compactMap { $0 }
                : [result.bestLine, result.playedLine]
            ExplanationText(idea ?? fallback, at: decision.position, lines: lines)
                .practiceExplanation()
                .id(turn)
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
                            showingSolution: turn.solution, concise: true)
    }
}

@MainActor
struct PracticeReflection {
    let library: Library
    let answer: Attempt

    init?(library: Library, answer: Attempt) {
        guard library.practice.answer?.id == answer.id, answer.pair?.guided != true,
              library.practice.active?.unscored != true, library.practice.confidencePrompt == nil else { return nil }
        self.library = library
        self.answer = answer
    }

    var selected: String? { library.practice.answer?.reflection }

    func save(_ reason: PracticeReason?) {
        guard library.practice.answer?.id == answer.id, selected != reason?.rawValue,
              library.practice.active?.unscored != true, library.practice.confidencePrompt == nil else { return }
        library.edit { $0.update(answer.id) { $0.reflection = reason?.rawValue } }
    }
}

struct ReflectionChoices: View {
    let selected: String?
    let save: (PracticeReason?) -> Void
    @Environment(\.practiceKeys) private var keys
    @State private var hovered: PracticeReason?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Reflection").font(.headline)
                Spacer()
                if selected != nil {
                    Button("Clear") { save(nil) }
                        .buttonStyle(QuietButton())
                        .accessibilityLabel("Clear reflection")
                }
            }
            if let selected, PracticeReason(rawValue: selected) == nil {
                Text(selected).font(.callout).foregroundStyle(Desk.muted)
            }
            HStack(spacing: 6) {
                choice(.unseen, key: "1")
                choice(.misjudged, key: "2")
            }
            HStack(spacing: 6) {
                choice(.rushed, key: "3")
                choice(.plan, key: "4")
            }
        }
        .frame(width: TrainingInspector.practice)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reflection")
    }

    private func choice(_ value: PracticeReason, key: Character) -> some View {
        let reason = value.rawValue
        let chosen = selected == reason
        return Button { save(value) } label: {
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
        .practiceKey(KeyEquivalent(key)) { save(value) }
        .accessibilityLabel(reason)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityHint(keys ? "Press \(String(key)) to choose" : "")
    }
}
