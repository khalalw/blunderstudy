import SwiftUI
import TrainerCore

enum PracticeMark {
    case correct, miss

    var label: String { self == .correct ? "Correct move" : "Miss" }
    static let feedbackDelay: Duration = .milliseconds(600)

    @MainActor func badge(diameter: CGFloat) -> some View {
        // Draw the glyph so VoiceOver reads the square, not the system "Close" icon.
        Path { path in
            if self == .correct {
                path.move(to: CGPoint(x: 0.26, y: 0.51))
                path.addLine(to: CGPoint(x: 0.43, y: 0.68))
                path.addLine(to: CGPoint(x: 0.74, y: 0.32))
            } else {
                path.move(to: CGPoint(x: 0.32, y: 0.32))
                path.addLine(to: CGPoint(x: 0.68, y: 0.68))
                path.move(to: CGPoint(x: 0.32, y: 0.68))
                path.addLine(to: CGPoint(x: 0.68, y: 0.32))
            }
        }
            .applying(CGAffineTransform(scaleX: diameter, y: diameter))
            .stroke(style: StrokeStyle(lineWidth: diameter * 0.11, lineCap: .round, lineJoin: .round))
            .moveBadge(color: self == .correct ? Desk.mint : MoveQuality.blunder.badgeStyle.color,
                       diameter: diameter, onBoard: true)
    }
}

// Observe the transition to a grade above the prompt, confidence and answer
// views. Reopening a saved answer or the original attempt isn't a new move.
struct PersonalVerdict: Equatable {
    let answer: UUID
    let retry: ImmediateRetry?
    let mark: PracticeMark?

    init?(_ practice: Practice) {
        guard let attempt = practice.answer, practice.confidencePrompt == nil else { return nil }
        answer = attempt.id
        retry = practice.active?.retry
        if let retry {
            switch retry.outcome {
            case .matched, .alternative: mark = .correct
            case .missed: mark = .miss
            case .unclear, nil: mark = nil
            }
        } else if attempt.hint == nil, attempt.assessment?.stable == true, let grade = attempt.score {
            mark = grade == .sound ? .correct : .miss
        } else {
            mark = nil
        }
    }

    func newMark(after old: Self?) -> PracticeMark? {
        if old?.answer == answer, old?.retry != nil, retry == nil { return nil }
        return mark
    }
}

struct PracticeFlash: Identifiable {
    let id = UUID()
    let mark: PracticeMark
}

/// Keep navigation in place while stepping through the moves already shown.
/// Each practice mode supplies only the actions available for this attempt.
struct RetryPrompt<Actions: View>: View {
    let turn: BoardPerspective
    let status: String
    let rewind: PuzzleRewind
    let count: Int
    var moves: [String] = []
    let hinted: Bool
    let hint: () -> Void
    let reveal: () -> Void
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                if rewind.locked {
                    PuzzleHistoryHeading(rewind: rewind, count: count)
                    Text("Return to your turn to play.").foregroundStyle(Desk.muted)
                } else {
                    TurnHeading(turn: turn).accessibilityAddTraits(.isHeader)
                    Text(status).foregroundStyle(Desk.muted)
                }
                if !moves.isEmpty {
                    Text(moves.joined(separator: "   ")).font(.body.monospaced().bold())
                        .opacity(rewind.locked ? 0.55 : 1).padding(.top, 4)
                }
            }

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    HintButton(scored: false, action: hint).disabled(hinted)
                    Button("Show solution", systemImage: "eye", action: reveal)
                        .help("Show solution (V)")
                }
                .buttonStyle(DeskButton(wide: true, inset: 6))
                .disabled(rewind.locked)
                if count > 0 { PuzzleMoveControls(rewind: rewind, count: count) }
            }
            if hinted {
                Text("Move the highlighted piece.").foregroundStyle(Desk.accent)
                    .opacity(rewind.locked ? 0 : 1)
            }
            VStack(alignment: .leading, spacing: 2) {
                actions()
            }
            .labelStyle(ActionLabel())
            .buttonStyle(PuzzleControlStyle())
            .disabled(rewind.locked)
        }
    }

    private struct ActionLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 9) {
                configuration.icon.frame(width: 18).foregroundStyle(Desk.muted)
                configuration.title
            }
            .padding(.horizontal, 8)
        }
    }
}

extension View {
    func practiceFlash(_ flash: PracticeFlash?, retry: @escaping @MainActor () async throws -> Void) -> some View {
        modifier(FlashFeedback(flash: flash, retry: retry))
    }
}

extension EnvironmentValues {
    @Entry var practiceMark: PracticeMark?
}

private struct FlashFeedback: ViewModifier {
    let flash: PracticeFlash?
    let retry: @MainActor () async throws -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var completed: UUID?

    func body(content: Content) -> some View {
        content
            .environment(\.practiceMark, flash?.mark)
            .task(id: enabled ? flash?.id : nil) {
                guard enabled, let flash, flash.id != completed else { return }
                AccessibilityNotification.Announcement(flash.mark.label).post()
                // The final check belongs to the submitted position. Stepping
                // away and back restores the badge without another announcement.
                if flash.mark == .correct {
                    completed = flash.id
                    return
                }
                // A covered board cancels the delay. Finish it only after the
                // player has returned and the same feedback is still current.
                do {
                    try await Task.sleep(for: PracticeMark.feedbackDelay)
                    try Task.checkCancellation()
                    try await retry()
                    completed = flash.id
                } catch { return }
            }
    }
}
